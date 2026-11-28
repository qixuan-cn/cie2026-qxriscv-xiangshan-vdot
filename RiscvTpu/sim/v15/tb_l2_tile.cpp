//=============================================================================
// tb_l2_tile.cpp -- DMA + L2 SMEM + 真实 tile 端到端
//
// 覆盖主机↔L2 的 DMA 通路与 tile 访问 L2 的数据通路：
//   1) DMA 主机→L2，GEMM 以 L2 中的权重完成 2x2x64 计算（结果 64.0）
//   2) COPY 在 L2 内搬移 64 B
//   3) DMA L2→主机，逐字回读校验
//   4) DMA 主机地址越界报错
// 运行：scripts/v15_l2_tile_test.sh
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
static const uint32_t W_DRAM    = 0x4000;   // GEMM 权重（DMA 预装载到 L2）
static const uint32_t SCL_DRAM  = 0x8000;
static const uint32_t CP_SRC    = 0x4000;
static const uint32_t CP_DST    = 0x6000;
static const uint32_t TMT_C     = 0x0100;

// DMA CSR（与 tpu_v15_pkg 对齐）
static const uint32_t CS_DMA_CTRL = 0x120;
static const uint32_t CS_DMA_SRC  = 0x124;
static const uint32_t CS_DMA_DST  = 0x128;
static const uint32_t CS_DMA_LEN  = 0x12C;
static const uint32_t CS_ERROR    = 0x044;
static const uint32_t CS_IRQ_CFG  = 0x200;
static const uint32_t CS_IRQ_STATUS = 0x208;
static const uint32_t CS_IRQ_VEC  = 0x20C;

// DMA_CTRL 位：读 bit0 busy / bit1 done / bit2 err；写 bit3 start / bit4 dir / [6:5] qid
static const uint32_t D_START = (1u << 3);
static const uint32_t D_DIR   = (1u << 4);

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void reset_dut() {
  dut->rst_n        = 0;
  dut->cfg_we       = 0;
  dut->cfg_re       = 0;
  dut->cfg_addr     = 0;
  dut->cfg_wdata    = 0;
  dut->bb_we        = 0;
  dut->bb_re        = 0;
  dut->bb_addr      = 0;
  dut->bb_wdata     = 0;
  dut->bb_wstrb     = 0;
  dut->act_h_we     = 0;
  dut->act_h_idx    = 0;
  dut->act_h_off    = 0;
  dut->act_h_data   = 0;
  dut->tm_h_we      = 0;
  dut->tm_h_addr    = 0;
  dut->tm_h_data    = 0;
  dut->dram_we      = 0;
  dut->dram_re      = 0;
  dut->dram_addr    = 0;
  dut->dram_wdata   = 0;
  dut->dram_wstrb   = 0;
  dut->hb_we        = 0;
  dut->hb_line      = 0;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = 0;
  for (int i = 0; i < 8; i++) tick();
  dut->rst_n = 1;
  tick();
}

// ---------------------------------------------------------------- 主机 AXI 后门
static void hb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->hb_we   = 1;
  dut->hb_line = line & 0x3FF;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = w[i];
  tick();
  dut->hb_we = 0;
  tick();
}

static void hb_read_line(uint32_t line, uint32_t w[16]) {
  dut->hb_we   = 0;
  dut->hb_line = line & 0x3FF;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)dut->hb_rdata[i];
}

// ---------------------------------------------------------------- L2 后门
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

static void act_write(uint32_t idx, uint32_t off, uint64_t data) {
  dut->act_h_we   = 1;
  dut->act_h_idx  = idx & 0x7FF;
  dut->act_h_off  = off & 0xF;
  dut->act_h_data = data;
  tick();
  dut->act_h_we = 0;
  tick();
}

static uint32_t tm_read(uint32_t addr) {
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  return (uint32_t)dut->tm_h_rdata;
}

// ---------------------------------------------------------------- CSR 访问
static void csr_write(uint32_t addr, uint32_t val) {
  dut->cfg_re    = 0;
  dut->cfg_we    = 1;
  dut->cfg_addr  = addr & 0xFFF;
  dut->cfg_wdata = val;
  tick();
  dut->cfg_we = 0;
  tick();
}

static uint32_t csr_read(uint32_t addr) {
  uint32_t v;
  dut->cfg_we   = 0;
  dut->cfg_re   = 1;
  dut->cfg_addr = addr & 0xFFF;
  dut->eval();
  v = (uint32_t)dut->cfg_rdata;
  dut->cfg_re = 0;
  dut->eval();
  return v;
}

// ---------------------------------------------------------------- DMA 驱动（经 CSR）
// 返回 1 完成、-1 错误、0 超时
static int run_dma(int dir, uint32_t host, uint32_t qid,
                   uint32_t l2line, uint32_t len) {
  csr_write(CS_DMA_SRC, host);
  csr_write(CS_DMA_DST, l2line);
  csr_write(CS_DMA_LEN, len);
  csr_write(CS_DMA_CTRL,
            D_START | ((dir & 1) ? D_DIR : 0u) | (((uint32_t)qid & 3u) << 5));
  for (int i = 0; i < 20000; i++) {
    uint32_t st = csr_read(CS_DMA_CTRL);
    if (st & (1u << 2)) return -1;   // err
    if (st & (1u << 1)) return 1;    // done
    tick();
  }
  return 0;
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

// OP_DMA 描述符：w0=op|dir<<8，w1=host_addr，w2=L2 字节地址，w3=len_bytes
static void build_dma_desc(tpu_desc_v2_t *d, uint32_t dir, uint32_t host,
                           uint32_t l2_bytes, uint32_t len) {
  tpu_desc_v2_zero(d);
  d->w[0] = TPU_OP_DMA | ((dir & 1u) << TPU_DMA_DESC_DIR_SHIFT);
  d->w[1] = host;
  d->w[2] = l2_bytes;
  d->w[3] = len;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_tile_sim_top;

  reset_dut();

  // ---------------------------------------------------------------- 主机数据 + DMA 预装载
  std::printf("[l2tile] DMA host->L2 (weights)\n");
  uint32_t w[16];
  for (int col = 0; col < 2; col++) {
    for (int i = 0; i < 16; i++) w[i] = 0x01010101u;
    hb_write_line((uint32_t)col, w);
  }
  check_int("dma h2l", run_dma(0, 0, 0, W_DRAM >> 6, 128), 1);
  for (int i = 0; i < 16; i++) w[i] = 0;
  dram_write(SCL_DRAM, 0x3F800000u);
  dram_write(SCL_DRAM + 8, 0x3F800000u);

  tpu_backend_t be;
  tpu_sim_backend_init(&be, dut);

  tpu_dev_t dev;
  int rc;
  rc = tpu_open(&dev, &be);
  check_int("tpu_open", rc, TPU_OK);
  rc = tpu_queue_setup(&dev, 0, SQ_HOST, QDEPTH, CQ_HOST, QDEPTH);
  check_int("queue_setup", rc, TPU_OK);
  tpu_irq_enable(&dev, 1);
  tpu_irq_mask(&dev, 0);
  tpu_enable(&dev, 1);

  tpu_cq_entry_t cq;
  tpu_desc_v2_t desc;

  // ---------------------------------------------------------------- GEMM 用 L2 权重
  std::printf("[l2tile] GEMM 2x2x64 from L2 weights (expect 64.0)\n");
  for (uint32_t row = 0; row < 2; row++) {
    uint32_t idx = row * 32;
    for (uint32_t off = 0; off < 8; off++)
      act_write(idx, off, 0x0101010101010101ULL);
    act_write(idx, 8, 0x000000003F800000ULL);
  }
  build_desc(&desc, TPU_OP_GEMM, 2, 2, 64, W_DRAM, 0, TMT_C, 64, 0, 8);
  desc.w[10] = SCL_DRAM;
  desc.w[15] = 8;
  be.mem_write(be.ctx, DESC_HOST, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST, 64, 0x11A0, 1);
  check_int("submit gemm", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait gemm", rc, 1);
  check_u32("gemm status", tpu_cq_status(&cq), TPU_E_NONE);
  for (uint32_t j = 0; j < 2; j++)
    for (uint32_t c = 0; c < 2; c++)
      check_u32("TMEM gemm", tm_read(TMT_C + j * 2 + c), 0x42800000u);

  // 中断向量化：完成后 q0 挂起，向量选中 0（有效位 bit3）
  check_u32("irq status q0", csr_read(CS_IRQ_STATUS) & 0x1u, 0x1u);
  check_u32("irq vec q0", csr_read(CS_IRQ_VEC) & 0xFu, 0x8u);

  // ---------------------------------------------------------------- L2 内 COPY
  std::printf("[l2tile] COPY 64B in L2\n");
  build_desc(&desc, TPU_OP_COPY, 1, 1, 1, CP_SRC, 0, CP_DST, 64, 64, 64);
  be.mem_write(be.ctx, DESC_HOST + 0x100, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x100, 64, 0x11B0, 2);
  check_int("submit copy", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait copy", rc, 1);
  check_u32("copy status", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("copy dst[0]", dram_read(CP_DST), 0x01010101u);

  // ---------------------------------------------------------------- DMA 回主机
  std::printf("[l2tile] DMA L2->host (copy result)\n");
  check_int("dma l2h", run_dma(1, 0x8000, 0, CP_DST >> 6, 64), 1);
  hb_read_line(0x200, w);
  int mismatch = 0;
  for (int i = 0; i < 16; i++)
    if (w[i] != 0x01010101u) mismatch++;
  check_int("host mismatches", mismatch, 0);

  // ---------------------------------------------------------------- DMA 越界
  std::printf("[l2tile] DMA out-of-range host address\n");
  check_int("dma oob err", run_dma(0, 0x20000, 0, 0, 64), -1);
  check_u32("dma oob code", csr_read(CS_ERROR), 0x08);   // AXI SLVERR
  csr_write(CS_ERROR, 0x1);                              // 清错：错误向量应撤销
  check_u32("irq status err clr0", csr_read(CS_IRQ_STATUS) & 0x10u, 0x0u);
  csr_write(CS_IRQ_CFG, 0x5);                            // 使能中断 + 错误向量

  // ---------------------------------------------------------------- OP_DMA 描述符：主机→L2
  std::printf("[l2tile] OP_DMA desc host->L2\n");
  const uint32_t H2L_HOST = 0x0000C000u, H2L_L2 = 0x00009000u;
  for (int i = 0; i < 16; i++) w[i] = 0xA5A50000u | (uint32_t)i;
  hb_write_line(H2L_HOST >> 6, w);
  build_dma_desc(&desc, 0, H2L_HOST, H2L_L2, 64);
  be.mem_write(be.ctx, DESC_HOST + 0x200, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x200, 64, 0x11C0, 1);
  check_int("submit dma h2l", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait dma h2l", rc, 1);
  check_u32("dma h2l status", tpu_cq_status(&cq), TPU_E_NONE);
  mismatch = 0;
  for (int i = 0; i < 16; i++)
    if (dram_read(H2L_L2 + (uint32_t)i * 4) != (0xA5A50000u | (uint32_t)i)) mismatch++;
  check_int("dma h2l words", mismatch, 0);

  // ---------------------------------------------------------------- OP_DMA 描述符：L2→主机
  std::printf("[l2tile] OP_DMA desc L2->host\n");
  const uint32_t L2H_HOST = 0x0000D000u, L2H_L2 = 0x00009400u;
  for (int i = 0; i < 16; i++)
    dram_write(L2H_L2 + (uint32_t)i * 4, 0xC0DE0000u | (uint32_t)i);
  build_dma_desc(&desc, 1, L2H_HOST, L2H_L2, 64);
  be.mem_write(be.ctx, DESC_HOST + 0x280, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x280, 64, 0x11C1, 1);
  check_int("submit dma l2h", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait dma l2h", rc, 1);
  check_u32("dma l2h status", tpu_cq_status(&cq), TPU_E_NONE);
  hb_read_line(L2H_HOST >> 6, w);
  mismatch = 0;
  for (int i = 0; i < 16; i++)
    if (w[i] != (0xC0DE0000u | (uint32_t)i)) mismatch++;
  check_int("dma l2h words", mismatch, 0);

  // ---------------------------------------------------------------- OP_DMA 描述符：错误路径
  std::printf("[l2tile] OP_DMA desc error paths\n");
  build_dma_desc(&desc, 0, 0x0000C020u, 0x00009000u, 64);   // 主机地址非 64 B 对齐
  be.mem_write(be.ctx, DESC_HOST + 0x300, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x300, 64, 0x11C2, 1);
  check_int("submit dma misalign", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait dma misalign", rc, 1);
  check_u32("dma misalign status", tpu_cq_status(&cq), TPU_E_ADDR_ALIGN);

  build_dma_desc(&desc, 0, 0x00020000u, 0x00009000u, 64);   // AXI 越界 → SLVERR
  be.mem_write(be.ctx, DESC_HOST + 0x380, desc.w, 64);
  rc = tpu_submit_ptr(&dev, DESC_HOST + 0x380, 64, 0x11C3, 1);
  check_int("submit dma axi err", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 12000);
  check_int("wait dma axi err", rc, 1);
  check_u32("dma axi err status", tpu_cq_status(&cq), TPU_E_AXI_SLVERR);

  // 错误向量：AXI 错误后 bit4 挂起、向量选中 4；清错后回落到 q0
  check_u32("irq status err", csr_read(CS_IRQ_STATUS) & 0x10u, 0x10u);
  check_u32("irq vec err", csr_read(CS_IRQ_VEC) & 0xFu, 0xCu);   // 有效 + 向量 4
  csr_write(CS_ERROR, 0x1);
  check_u32("irq status err clr", csr_read(CS_IRQ_STATUS) & 0x10u, 0x0u);
  check_u32("irq vec fallback", csr_read(CS_IRQ_VEC) & 0xFu, 0x8u);   // 有效 + 向量 0

  check_u32("ecc 1bit", dut->ecc_1bit_cnt, 0);
  check_u32("ecc 2bit", dut->ecc_2bit_cnt, 0);

  tpu_enable(&dev, 0);
  tpu_close(&dev);

  std::printf("[l2tile] %s (%d failures)\n",
              failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
