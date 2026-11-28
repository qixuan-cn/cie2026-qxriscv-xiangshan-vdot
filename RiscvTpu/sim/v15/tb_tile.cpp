//=============================================================================
// tb_tile.cpp -- V1.5 → V1 真实 tile 路径端到端测试
//
// 通过驱动库（tpu_lib）提交 V1.5 队列命令，描述符经 tpu_tile_adapter 注入
// 真实 tpu_top 执行；V1 的 DRAM 侧由仿真外壳接 L2 窗口（不涉及 DMA）。
//
// 覆盖：
//   1) COPY DRAM→DRAM：64 B 数据搬移，逐字节比对
//   2) GEMM 越界（B 地址超出 ACT_NBLK）：V1 报 E_DESC_RANGE，驱动读到 0x02
//   3) NOP：正常完成、无副作用
//   4) 多队列并发 / IRQ 屏蔽
//   5) 公平轮转：q0 积压时 q1-q3 不被饿死
//   6) 队列头尾/ICOUNT 计数
// 运行：scripts/v15_tile_test.sh
//=============================================================================
#include "Vtpu_v15_tile_sim_top.h"
#include "verilated.h"

#include "tpu_lib.h"
#include "tpu_sim_backend.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v15_tile_sim_top *dut;
static int failures = 0;

static const uint32_t SQ_HOST   = 0x4000;
static const uint32_t CQ_HOST   = 0x5000;
static const uint32_t DESC_HOST = 0x6000;
static const uint32_t QDEPTH    = 16;
static const uint32_t SRC_DRAM  = 0x1000;
static const uint32_t DST_DRAM  = 0x2000;
static const uint32_t SCL_DRAM  = 0x8000;
static const uint32_t TMT_C     = 0x0100;

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void reset_dut() {
  dut->rst_n      = 0;
  dut->cfg_we     = 0;
  dut->cfg_re     = 0;
  dut->cfg_addr   = 0;
  dut->cfg_wdata  = 0;
  dut->bb_we      = 0;
  dut->bb_re      = 0;
  dut->bb_addr    = 0;
  dut->bb_wdata   = 0;
  dut->bb_wstrb   = 0;
  dut->act_h_we   = 0;
  dut->act_h_idx  = 0;
  dut->act_h_off  = 0;
  dut->act_h_data = 0;
  dut->tm_h_we    = 0;
  dut->tm_h_addr  = 0;
  dut->tm_h_data  = 0;
  dut->dram_we    = 0;
  dut->dram_re    = 0;
  dut->dram_addr  = 0;
  dut->dram_wdata = 0;
  dut->dram_wstrb = 0;
  for (int i = 0; i < 8; i++) tick();
  dut->rst_n = 1;
  tick();
}

static void dram_write(uint32_t addr, uint32_t data, uint8_t strb = 0xF) {
  dut->dram_we    = 1;
  dut->dram_re    = 0;
  dut->dram_addr  = addr;
  dut->dram_wdata = data;
  dut->dram_wstrb = strb & 0xF;
  tick();
  dut->dram_we = 0;
  tick();
}

static uint32_t dram_read(uint32_t addr) {
  uint32_t v;
  dut->dram_we   = 0;
  dut->dram_re   = 1;
  dut->dram_addr = addr;
  dut->eval();
  v = (uint32_t)dut->dram_rdata;
  dut->dram_re = 0;
  dut->eval();
  return v;
}

// ACT 后门：idx = row*ACT_BLOCKS + block；off 0..7 为 64 B 数据，off 8 为
// 8 B scale 记录（Sa fp32 + 4×da）。
static void act_write(uint32_t idx, uint32_t off, uint64_t data) {
  dut->act_h_we   = 1;
  dut->act_h_idx  = idx & 0x7FF;
  dut->act_h_off  = off & 0xF;
  dut->act_h_data = data;
  tick();
  dut->act_h_we = 0;
  tick();
}

// TMEM 后门读（组合）
static uint32_t tm_read(uint32_t addr) {
  uint32_t v;
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  v = (uint32_t)dut->tm_h_rdata;
  return v;
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-26s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-26s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got == exp) {
    std::printf("  PASS %-26s = %d\n", name, got);
  } else {
    std::printf("  FAIL %-26s got=%d exp=%d\n", name, got, exp);
    failures++;
  }
}

// 构造 64 B 描述符（V1 兼容格式），n/k 仅用于通过 cmd_proc 形状检查
static void build_desc(tpu_desc_v2_t *d, uint32_t op, uint32_t m, uint32_t n,
                       uint32_t k, uint32_t a, uint32_t b, uint32_t c,
                       uint32_t lda, uint32_t ldb, uint32_t ldc) {
  tpu_desc_v2_zero(d);
  d->w[0] = op;
  d->w[1] = m;
  d->w[2] = n;
  d->w[3] = k;
  d->w[4] = a;
  d->w[5] = b;
  d->w[6] = c;
  d->w[7] = lda;
  d->w[8] = ldb;
  d->w[9] = ldc;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_tile_sim_top;

  reset_dut();

  // ---------------------------------------------------------------- 预装载源数据
  std::printf("[tile] preload DRAM source\n");
  for (uint32_t i = 0; i < 16; i++) {
    uint32_t w = (0x10u + 4 * i) | ((0x11u + 4 * i) << 8) |
                 ((0x12u + 4 * i) << 16) | ((0x13u + 4 * i) << 24);
    dram_write(SRC_DRAM + 4 * i, w);
  }

  tpu_backend_t be;
  tpu_sim_backend_init(&be, dut);

  tpu_dev_t dev;
  int rc;

  std::printf("[tile] open / identity\n");
  rc = tpu_open(&dev, &be);
  check_int("tpu_open", rc, TPU_OK);
  check_u32("ID",      dev.info.id,      TPU_ID_RVTP);
  check_u32("VERSION", dev.info.version, TPU_VERSION_V15);

  // 先配置 q1..q3，最后配置 q0（使 dev->qid=0，后续单队列用例走 q0）。
  // 队列缓冲布局：SQ = 0x10000 + q*0x1000，CQ = 0x20000 + q*0x1000。
  for (int q = 3; q >= 1; q--) {
    rc = tpu_queue_setup(&dev, (uint32_t)q,
                         0x10000u + (uint32_t)q * 0x1000u, QDEPTH,
                         0x20000u + (uint32_t)q * 0x1000u, QDEPTH);
    check_int("queue_setup", rc, TPU_OK);
  }
  rc = tpu_queue_setup(&dev, 0, SQ_HOST, QDEPTH, CQ_HOST, QDEPTH);
  check_int("queue_setup", rc, TPU_OK);
  tpu_irq_enable(&dev, 1);
  tpu_irq_mask(&dev, 0);
  tpu_enable(&dev, 1);

  tpu_cq_entry_t cq;

  // ---------------------------------------------------------------- COPY
  std::printf("[tile] COPY 64B DRAM->DRAM\n");
  tpu_desc_v2_t desc;
  build_desc(&desc, TPU_OP_COPY, 1, 1, 1, SRC_DRAM, 0, DST_DRAM, 64, 64, 64);
  be.mem_write(be.ctx, DESC_HOST, desc.w, 64);

  rc = tpu_submit_ptr(&dev, DESC_HOST, 64, 0xC0FFEE, 1);
  check_int("submit copy", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 8000);
  check_int("wait copy", rc, 1);
  check_u32("cq.status", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("cq.cookie", tpu_cq_cookie(&cq), 0xC0FFEE);
  check_u32("cq.seq",    tpu_cq_seq(&cq),    1);

  int mismatch = 0;
  for (uint32_t i = 0; i < 16; i++) {
    uint32_t exp = (0x10u + 4 * i) | ((0x11u + 4 * i) << 8) |
                   ((0x12u + 4 * i) << 16) | ((0x13u + 4 * i) << 24);
    if (dram_read(DST_DRAM + 4 * i) != exp) mismatch++;
  }
  check_int("copy mismatches", mismatch, 0);

  // ---------------------------------------------------------------- V1 错误
  std::printf("[tile] GEMM B-range error (E_DESC_RANGE)\n");
  build_desc(&desc, TPU_OP_GEMM, 1, 1, 1, 0, 2100, 0, 0, 0, 0);
  be.mem_write(be.ctx, DESC_HOST + 0x100, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x100, 64, 0xBAD0, 2);
  check_int("submit bad", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 8000);
  check_int("wait bad", rc, 1);
  check_u32("cq.status bad", tpu_cq_status(&cq), TPU_E_DESC_RANGE);
  check_u32("cq.cookie bad", tpu_cq_cookie(&cq), 0xBAD0);
  check_u32("ERROR",         tpu_get_error(&dev), TPU_E_DESC_RANGE);
  tpu_clear_error(&dev);
  check_u32("ERROR cleared", tpu_get_error(&dev), TPU_E_NONE);

  // ---------------------------------------------------------------- NOP
  std::printf("[tile] NOP\n");
  build_desc(&desc, TPU_OP_NOP, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  be.mem_write(be.ctx, DESC_HOST + 0x200, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x200, 64, 0x5A5A, 3);
  check_int("submit nop", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 8000);
  check_int("wait nop", rc, 1);
  check_u32("cq.status nop", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("cq.cookie nop", tpu_cq_cookie(&cq), 0x5A5A);

  // ---------------------------------------------------------------- GEMM 真实数据通路
  // 2x2x64 int8：A/B 全 1，Sa=Sw=1.0，da=dw=0 → 每个输出 = 64.0 (0x42800000)
  std::printf("[tile] GEMM 2x2x64 (all-ones, expect 64.0)\n");
  for (uint32_t row = 0; row < 2; row++) {
    uint32_t idx = row * 32;                    // ACT_BLOCKS=32，block 0
    for (uint32_t off = 0; off < 8; off++)
      act_write(idx, off, 0x0101010101010101ULL);
    act_write(idx, 8, 0x000000003F800000ULL);   // Sa=1.0, da=0
  }
  for (uint32_t col = 0; col < 2; col++) {
    for (uint32_t w = 0; w < 16; w++)
      dram_write(SRC_DRAM + col * 64 + 4 * w, 0x01010101);   // 权重全 1
    dram_write(SCL_DRAM + col * 8, 0x3F800000);              // Sw=1.0, dw=0
  }
  build_desc(&desc, TPU_OP_GEMM, 2, 2, 64, SRC_DRAM, 0, TMT_C, 64, 0, 8);
  desc.w[10] = SCL_DRAM;   // scale 行基址
  desc.w[15] = 8;          // srs
  be.mem_write(be.ctx, DESC_HOST + 0x300, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x300, 64, 0x6E33, 4);
  check_int("submit gemm", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait gemm", rc, 1);
  check_u32("cq.status gemm", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("cq.cookie gemm", tpu_cq_cookie(&cq), 0x6E33);
  for (uint32_t j = 0; j < 2; j++)
    for (uint32_t c = 0; c < 2; c++)
      check_u32("TMEM gemm", tm_read(TMT_C + j * 2 + c), 0x42800000u);

  tpu_telemetry_t tel;

  // ---------------------------------------------------------------- 多队列并发
  std::printf("[tile] multi-queue: 4 COPY in flight\n");
  for (uint32_t q = 0; q < 4; q++) {
    rc = tpu_submit_ptr_q(&dev, q, DESC_HOST, 64, 0x700u + q, 10u + q);
    check_int("submit mq", rc, TPU_OK);
  }
  for (uint32_t q = 0; q < 4; q++) {
    std::memset(&cq, 0, sizeof(cq));
    rc = tpu_wait_q(&dev, q, &cq, 12000);
    check_int("wait mq", rc, 1);
    check_u32("mq status", tpu_cq_status(&cq), TPU_E_NONE);
    check_u32("mq cookie", tpu_cq_cookie(&cq), 0x700u + q);
    check_u32("mq qid",    tpu_cq_qid(&cq), q);
  }
  check_u32("irq mq", dut->irq, 1);
  tpu_irq_ack(&dev);
  check_u32("irq mq ack", dut->irq, 0);
  tpu_telemetry(&dev, &tel);
  check_u32("ICOUNT mq", tel.icount, 8);

  // ---------------------------------------------------------------- IRQ 屏蔽
  std::printf("[tile] IRQ mask: masked queue stays silent\n");
  tpu_irq_mask(&dev, 0xF);
  rc = tpu_submit_ptr_q(&dev, 1, DESC_HOST + 0x200, 64, 0x801, 20);
  check_int("submit masked", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait_q(&dev, 1, &cq, 12000);
  check_int("wait masked", rc, 1);
  check_u32("status masked", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("irq masked", dut->irq, 0);
  check_u32("STATUS irq bit", tpu_get_status(&dev) & TPU_STATUS_IRQ, 0);

  tpu_irq_mask(&dev, 0x0);
  rc = tpu_submit_ptr_q(&dev, 2, DESC_HOST + 0x200, 64, 0x802, 21);
  check_int("submit unmasked", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait_q(&dev, 2, &cq, 12000);
  check_int("wait unmasked", rc, 1);
  check_u32("irq unmasked", dut->irq, 1);
  tpu_irq_ack(&dev);
  check_u32("irq final ack", dut->irq, 0);

  // ---------------------------------------------------------------- 计数
  tpu_telemetry(&dev, &tel);
  check_u32("ICOUNT", tel.icount, 10);
  {
    static const uint32_t exp_tail[4] = {5u, 2u, 2u, 1u};
    for (uint32_t q = 0; q < 4; q++) {
      check_u32("SQ tail", be.rd32(be.ctx, TPU_SQ_REG(q, TPU_Q_TAIL)), exp_tail[q]);
      check_u32("CQ head", be.rd32(be.ctx, TPU_CQ_REG(q, TPU_Q_HEAD)), exp_tail[q]);
    }
  }

  // ---------------------------------------------------------------- 公平轮转
  // 先关 CTRL 让 4 条队列都积压，再一次性放开，得到确定性的仲裁序列。
  // 固定优先级会先把 q0 的 8 条全部跑完；轮转则应在 q1 完成时 q0 只跑了 1 条。
  std::printf("[tile] round-robin: q0 backlog must not starve q1-q3\n");
  const int Q0_CMDS = 8;
  // CQ_TAIL 是硬件生产索引，反映队列完成数；CQ_HEAD 由软件轮询推进。
  uint32_t q0_base = be.rd32(be.ctx, TPU_CQ_REG(0, TPU_Q_TAIL));
  be.wr32(be.ctx, TPU_CSR_CTRL, 0);
  for (int i = 0; i < Q0_CMDS; i++) {
    rc = tpu_submit_ptr_q(&dev, 0, DESC_HOST + 0x200, 64, 0x900u + (uint32_t)i,
                          30u + (uint32_t)i);
    check_int("submit rr q0", rc, TPU_OK);
  }
  for (uint32_t q = 1; q < 4; q++) {
    rc = tpu_submit_ptr_q(&dev, q, DESC_HOST + 0x200, 64, 0x910u + q, 40u + q);
    check_int("submit rr", rc, TPU_OK);
  }
  be.wr32(be.ctx, TPU_CSR_CTRL, 1);

  // 等 q1 完成：此时 q0 的增量完成数应远小于 8（固定优先级会等于 8）。
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait_q(&dev, 1, &cq, 20000);
  check_int("wait rr q1", rc, 1);
  check_u32("rr q1 cookie", tpu_cq_cookie(&cq), 0x911);
  {
    uint32_t q0_done = be.rd32(be.ctx, TPU_CQ_REG(0, TPU_Q_TAIL)) - q0_base;
    check_int("rr q0 not drained", q0_done < (uint32_t)Q0_CMDS, 1);
    check_int("rr q0 served", q0_done, 1);
  }
  for (uint32_t q = 2; q < 4; q++) {
    std::memset(&cq, 0, sizeof(cq));
    rc = tpu_wait_q(&dev, q, &cq, 20000);
    check_int("wait rr", rc, 1);
    check_u32("rr cookie", tpu_cq_cookie(&cq), 0x910u + q);
  }
  // 收尾 q0 的剩余命令
  for (int i = 0; i < Q0_CMDS; i++) {
    std::memset(&cq, 0, sizeof(cq));
    rc = tpu_wait_q(&dev, 0, &cq, 20000);
    check_int("wait rr q0", rc, 1);
    check_u32("rr q0 status", tpu_cq_status(&cq), TPU_E_NONE);
  }
  tpu_telemetry(&dev, &tel);
  check_u32("ICOUNT rr", tel.icount, 10u + (uint32_t)Q0_CMDS + 3u);

  tpu_enable(&dev, 0);
  tpu_close(&dev);

  std::printf("[tile] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
