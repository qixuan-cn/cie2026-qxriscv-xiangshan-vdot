//=============================================================================
// tpu_lib.c -- V1.5 主机驱动库实现（后端无关，C/C++ 双兼容）
//
// 只依赖 tpu_backend_t 的 5 个回调；不含任何 PCIe/OS 特定代码。
//=============================================================================
#include "tpu_lib.h"

#include <string.h>

// ---------------------------------------------------------------- 内部工具
static uint32_t rd(tpu_dev_t *d, uint32_t off) {
  return d->be.rd32(d->be.ctx, off);
}

static void wr(tpu_dev_t *d, uint32_t off, uint32_t v) {
  d->be.wr32(d->be.ctx, off, v);
}

static void step(tpu_dev_t *d) {
  if (d->be.step) d->be.step(d->be.ctx, 1);
}

static uint32_t q_next(uint32_t cur, uint32_t depth) {
  uint32_t d = (depth == 0u) ? 1u : depth;
  return (cur + 1u >= d) ? 0u : (cur + 1u);
}

static int q_valid(uint32_t qid) {
  return qid < (uint32_t)TPU_NQUEUES;
}

// ---------------------------------------------------------------- 生命周期
int tpu_open(tpu_dev_t *dev, const tpu_backend_t *be) {
  uint32_t id;

  if (!dev || !be || !be->rd32 || !be->wr32 ||
      !be->mem_write || !be->mem_read) {
    return TPU_ERR_PARAM;
  }

  memset(dev, 0, sizeof(*dev));
  dev->be = *be;

  id = rd(dev, TPU_CSR_ID);
  if (id != TPU_ID_RVTP) return TPU_ERR_NODEV;

  dev->info.id         = id;
  dev->info.version    = rd(dev, TPU_CSR_VERSION);
  dev->info.caps       = rd(dev, TPU_CSR_CAPS);
  dev->info.pcie_cap   = rd(dev, TPU_CSR_PCIE_CAP);
  dev->info.dma_cap    = rd(dev, TPU_CSR_DMA_CAP);
  dev->info.desc_v2    = rd(dev, TPU_CSR_DESC_V2);
  dev->info.nqueues    = TPU_DMA_CAP_NQ(dev->info.dma_cap);
  dev->info.addr_width = TPU_DMA_CAP_AW(dev->info.dma_cap);

  if (dev->info.nqueues == 0u) dev->info.nqueues = 1u;
  if (dev->info.nqueues > (uint32_t)TPU_NQUEUES) {
    dev->info.nqueues = (uint32_t)TPU_NQUEUES;
  }

  dev->qid     = 0u;
  dev->enabled = 0u;
  return TPU_OK;
}

void tpu_close(tpu_dev_t *dev) {
  if (!dev) return;
  if (dev->enabled) {
    wr(dev, TPU_CSR_CTRL, 0u);
    dev->enabled = 0u;
  }
  memset(dev, 0, sizeof(*dev));
}

int tpu_queue_setup(tpu_dev_t *dev, uint32_t qid,
                    uint64_t sq_host, uint32_t sq_depth,
                    uint64_t cq_host, uint32_t cq_depth) {
  tpu_queue_t *q;

  if (!dev || !q_valid(qid)) return TPU_ERR_PARAM;
  if (dev->enabled) return TPU_ERR_STATE;
  if (sq_depth < 2u || cq_depth < 2u) return TPU_ERR_PARAM;
  if ((sq_host & 0x1Fu) != 0u) return TPU_ERR_PARAM;   // SQ 32 B 对齐
  if ((cq_host & 0xFu)  != 0u) return TPU_ERR_PARAM;   // CQ 16 B 对齐
  if (sq_host > 0xFFFFFFFFu || cq_host > 0xFFFFFFFFu) {
    return TPU_ERR_PARAM;   // 当前 RTL 的 BASE 寄存器为 32 bit
  }

  wr(dev, TPU_SQ_REG(qid, TPU_Q_BASE), (uint32_t)sq_host);
  wr(dev, TPU_SQ_REG(qid, TPU_Q_SIZE), sq_depth);
  wr(dev, TPU_SQ_REG(qid, TPU_Q_TAIL), 0u);   // 清 doorbell
  wr(dev, TPU_CQ_REG(qid, TPU_Q_BASE), (uint32_t)cq_host);
  wr(dev, TPU_CQ_REG(qid, TPU_Q_SIZE), cq_depth);
  wr(dev, TPU_CQ_REG(qid, TPU_Q_HEAD), 0u);

  q = &dev->q[qid];
  q->qid            = qid;
  q->sq_host        = sq_host;
  q->cq_host        = cq_host;
  q->sq_depth       = sq_depth;
  q->cq_depth       = cq_depth;
  q->sq_tail_shadow = 0u;
  q->cq_head_shadow = 0u;
  q->setup          = 1u;

  dev->qid = qid;
  return TPU_OK;
}

int tpu_enable(tpu_dev_t *dev, int en) {
  if (!dev) return TPU_ERR_PARAM;
  if (en) {
    uint32_t i, any = 0u;
    for (i = 0; i < (uint32_t)TPU_NQUEUES; i++) {
      if (dev->q[i].setup) any = 1u;
    }
    if (!any) return TPU_ERR_STATE;
  }
  wr(dev, TPU_CSR_CTRL, en ? TPU_CTRL_ENABLE : 0u);
  dev->enabled = en ? 1u : 0u;
  return TPU_OK;
}

// ---------------------------------------------------------------- 提交/完成
int tpu_submit_q(tpu_dev_t *dev, uint32_t qid, const tpu_sq_entry_t *e) {
  tpu_queue_t *q;
  uint32_t head, nxt;
  uint64_t addr;

  if (!dev || !e || !q_valid(qid)) return TPU_ERR_PARAM;
  q = &dev->q[qid];
  if (!dev->enabled || !q->setup) return TPU_ERR_STATE;
  if (e->size != TPU_DESC_MIN_BYTES && e->size != TPU_DESC_MAX_BYTES) {
    return TPU_ERR_PARAM;
  }

  head = rd(dev, TPU_SQ_REG(qid, TPU_Q_HEAD));
  nxt  = q_next(q->sq_tail_shadow, q->sq_depth);
  if (nxt == head) return TPU_ERR_QUEUE_FULL;

  addr = q->sq_host + (uint64_t)q->sq_tail_shadow * TPU_SQ_ENTRY_BYTES;
  dev->be.mem_write(dev->be.ctx, addr, e, sizeof(*e));

  q->sq_tail_shadow = nxt;
  wr(dev, TPU_SQ_REG(qid, TPU_Q_TAIL), q->sq_tail_shadow);
  return TPU_OK;
}

int tpu_submit(tpu_dev_t *dev, const tpu_sq_entry_t *e) {
  if (!dev) return TPU_ERR_PARAM;
  return tpu_submit_q(dev, dev->qid, e);
}

int tpu_submit_ptr_q(tpu_dev_t *dev, uint32_t qid, uint64_t desc_addr,
                     uint32_t size, uint32_t cookie, uint32_t seq) {
  tpu_sq_entry_t e;
  if (!dev || !q_valid(qid)) return TPU_ERR_PARAM;
  tpu_sq_init_ptr(&e, desc_addr, size, cookie, seq, qid);
  return tpu_submit_q(dev, qid, &e);
}

int tpu_submit_ptr(tpu_dev_t *dev, uint64_t desc_addr, uint32_t size,
                   uint32_t cookie, uint32_t seq) {
  if (!dev) return TPU_ERR_PARAM;
  return tpu_submit_ptr_q(dev, dev->qid, desc_addr, size, cookie, seq);
}

int tpu_submit_desc_q(tpu_dev_t *dev, uint32_t qid, uint64_t desc_host,
                      const tpu_desc_v2_t *d, uint32_t size,
                      uint32_t cookie, uint32_t seq) {
  if (!dev || !d || !q_valid(qid)) return TPU_ERR_PARAM;
  if (size != TPU_DESC_MIN_BYTES && size != TPU_DESC_MAX_BYTES) {
    return TPU_ERR_PARAM;
  }
  if ((desc_host & 0x3Fu) != 0u) return TPU_ERR_PARAM;   // 描述符 64 B 对齐

  dev->be.mem_write(dev->be.ctx, desc_host, d, size);
  return tpu_submit_ptr_q(dev, qid, desc_host, size, cookie, seq);
}

int tpu_submit_desc(tpu_dev_t *dev, uint64_t desc_host,
                    const tpu_desc_v2_t *d, uint32_t size,
                    uint32_t cookie, uint32_t seq) {
  if (!dev) return TPU_ERR_PARAM;
  return tpu_submit_desc_q(dev, dev->qid, desc_host, d, size, cookie, seq);
}

int tpu_poll_q(tpu_dev_t *dev, uint32_t qid, tpu_cq_entry_t *out) {
  tpu_queue_t *q;
  uint32_t tail, head;
  uint64_t addr;

  if (!dev || !out || !q_valid(qid)) return TPU_ERR_PARAM;
  q = &dev->q[qid];
  if (!q->setup) return TPU_ERR_STATE;

  tail = rd(dev, TPU_CQ_REG(qid, TPU_Q_TAIL));
  head = q->cq_head_shadow;
  if (head == tail) return 0;

  addr = q->cq_host + (uint64_t)head * TPU_CQ_ENTRY_BYTES;
  dev->be.mem_read(dev->be.ctx, addr, out, sizeof(*out));

  q->cq_head_shadow = q_next(head, q->cq_depth);
  wr(dev, TPU_CQ_REG(qid, TPU_Q_HEAD), q->cq_head_shadow);
  return 1;
}

int tpu_poll(tpu_dev_t *dev, tpu_cq_entry_t *out) {
  if (!dev) return TPU_ERR_PARAM;
  return tpu_poll_q(dev, dev->qid, out);
}

int tpu_wait_q(tpu_dev_t *dev, uint32_t qid, tpu_cq_entry_t *out, int max_iters) {
  int i, r;
  if (!dev || !out || !q_valid(qid)) return TPU_ERR_PARAM;
  if (max_iters <= 0) max_iters = 1;
  for (i = 0; i < max_iters; i++) {
    r = tpu_poll_q(dev, qid, out);
    if (r != 0) return r;          // 1=完成，负值=错误
    step(dev);
  }
  return TPU_ERR_TIMEOUT;
}

int tpu_wait(tpu_dev_t *dev, tpu_cq_entry_t *out, int max_iters) {
  if (!dev) return TPU_ERR_PARAM;
  return tpu_wait_q(dev, dev->qid, out, max_iters);
}

// ---------------------------------------------------------------- 中断/错误
void tpu_irq_enable(tpu_dev_t *dev, int en) {
  uint32_t v;
  if (!dev) return;
  v = rd(dev, TPU_CSR_IRQ_CFG) & ~TPU_IRQCFG_CLEAR;
  if (en) v |= TPU_IRQCFG_ENABLE;
  else    v &= ~TPU_IRQCFG_ENABLE;
  wr(dev, TPU_CSR_IRQ_CFG, v);
}

void tpu_irq_mask(tpu_dev_t *dev, uint32_t mask) {
  if (!dev) return;
  wr(dev, TPU_CSR_IRQ_MASK, mask & 0xFu);
}

void tpu_irq_ack(tpu_dev_t *dev) {
  uint32_t v;
  if (!dev) return;
  v = rd(dev, TPU_CSR_IRQ_CFG) & ~TPU_IRQCFG_CLEAR;
  wr(dev, TPU_CSR_IRQ_CFG, v | TPU_IRQCFG_CLEAR);   // 脉冲清所有队列中断
  wr(dev, TPU_CSR_IRQ_CFG, v);                     // 恢复使能位
}

uint32_t tpu_get_error(tpu_dev_t *dev) {
  if (!dev) return 0u;
  return rd(dev, TPU_CSR_ERROR) & 0xFFu;
}

void tpu_clear_error(tpu_dev_t *dev) {
  if (!dev) return;
  wr(dev, TPU_CSR_ERROR, TPU_ERR_CLEAR);
}

uint32_t tpu_get_status(tpu_dev_t *dev) {
  if (!dev) return 0u;
  return rd(dev, TPU_CSR_STATUS);
}

// ---------------------------------------------------------------- 遥测
void tpu_telemetry(tpu_dev_t *dev, tpu_telemetry_t *t) {
  uint32_t lo, hi;
  if (!dev || !t) return;
  t->status = rd(dev, TPU_CSR_STATUS);
  t->error  = rd(dev, TPU_CSR_ERROR) & 0xFFu;
  t->icount = rd(dev, TPU_CSR_ICOUNT);
  t->ecc    = rd(dev, TPU_CSR_ECC_STATUS);
  lo = rd(dev, TPU_CSR_CYCLES_LO);
  hi = rd(dev, TPU_CSR_CYCLES_HI);
  t->cycles = ((uint64_t)hi << 32) | (uint64_t)lo;
}

void tpu_clear_ecc(tpu_dev_t *dev) {
  if (!dev) return;
  wr(dev, TPU_CSR_ECC_STATUS, TPU_ECC_CLR_ALL);
}
