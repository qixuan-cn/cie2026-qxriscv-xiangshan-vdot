//=============================================================================
// tb_desc.cpp -- 描述符生成器 + runtime 提交 API 端到端测试
//
// 覆盖：
//   1) 字布局：GEMM(含 flags/prec/sbuf/tile_mask) / GEMM 形状生成 / COPY /
//      QUANT / NOP / DMA 生成器与 RTL 字段约定一致；
//   2) 形状生成器：按 prec 的 64 元素 block 紧凑行步长与 TMEM 输出行步长；
//   3) runtime：tpu_submit_desc 写描述符并提交，经真实 tile 执行 COPY；
//   4) OP_DMA 生成器：主机→L2、L2→主机双向搬运逐字校验；
//   5) 参数校验：非法 size / 非 64 B 对齐描述符地址返回 TPU_ERR_PARAM；
//   6) 非法 prec=3 描述符由 RTL 报 E_DESC_FLAGS。
// 运行：scripts/v15_desc_test.sh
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

static const uint32_t SQ_HOST   = 0x00001000;
static const uint32_t CQ_HOST   = 0x00002000;
static const uint32_t DESC_HOST = 0x00003000;
static const uint32_t DESC_BAD  = 0x00003100;
static const uint32_t CP_SRC    = 0x00004000;   // L2 字节地址
static const uint32_t CP_DST    = 0x00006000;
static const uint32_t DMA_L2    = 0x00008000;
static const uint32_t DMA_L2_B  = 0x00008400;
static const uint32_t QDEPTH    = 16;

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
  dut->hb_we      = 0;
  dut->hb_line    = 0;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = 0;
  for (int i = 0; i < 8; i++) tick();
  dut->rst_n = 1;
  tick();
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

// ---------------------------------------------------------------- 后门
static void dram_write(uint32_t addr, uint32_t data) {
  dut->dram_we    = 1;
  dut->dram_re    = 0;
  dut->dram_addr  = addr;
  dut->dram_wdata = data;
  dut->dram_wstrb = 0xF;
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

static void hb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->hb_we   = 1;
  dut->hb_line = line & 0x3FFu;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = w[i];
  tick();
  dut->hb_we = 0;
  tick();
}

static void hb_read_line(uint32_t line, uint32_t w[16]) {
  dut->hb_we   = 0;
  dut->hb_line = line & 0x3FFu;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)dut->hb_rdata[i];
}

// 提交并等待一条完成，返回状态码；失败时返回 0xFFFFFFFF。
static uint32_t run_desc(tpu_dev_t *dev, uint64_t desc_host,
                         const tpu_desc_v2_t *d, uint32_t size,
                         uint32_t cookie, uint32_t seq) {
  tpu_cq_entry_t cq;
  int rc;
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_submit_desc(dev, desc_host, d, size, cookie, seq);
  if (rc != TPU_OK) {
    std::printf("  FAIL submit cookie=0x%x rc=%d\n", cookie, rc);
    failures++;
    return 0xFFFFFFFFu;
  }
  rc = tpu_wait(dev, &cq, 8000);
  if (rc != 1) {
    std::printf("  FAIL wait cookie=0x%x rc=%d\n", cookie, rc);
    failures++;
    return 0xFFFFFFFFu;
  }
  if (tpu_cq_cookie(&cq) != cookie) {
    std::printf("  FAIL cookie got=0x%x exp=0x%x\n",
                tpu_cq_cookie(&cq), cookie);
    failures++;
  }
  return tpu_cq_status(&cq);
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_tile_sim_top;
  reset_dut();

  tpu_backend_t be;
  tpu_sim_backend_init(&be, dut);

  tpu_dev_t dev;
  check_int("tpu_open", tpu_open(&dev, &be), TPU_OK);

  // ---------------------------------------------------------------- 1) 字布局
  std::printf("[desc] word layout\n");
  tpu_desc_v2_t d;
  tpu_desc_v2_gemm_ex(&d, 4, 8, 64, 0x4000, 3, 0x100, 64, 64, 32,
                      TPU_FLAG_ACC | TPU_FLAG_RELU, TPU_PREC_INT4, 2, 0x5);
  check_u32("gemm_ex w0", d.w[0],
            TPU_OP_GEMM | ((TPU_FLAG_ACC | TPU_FLAG_RELU) << 8) |
            (2u << 16) | (TPU_PREC_INT4 << 20));
  check_u32("gemm_ex m",  d.w[1], 4u);
  check_u32("gemm_ex n",  d.w[2], 8u);
  check_u32("gemm_ex k",  d.w[3], 64u);
  check_u32("gemm_ex A",  d.w[4], 0x4000u);
  check_u32("gemm_ex B",  d.w[5], 3u);
  check_u32("gemm_ex C",  d.w[6], 0x100u);
  check_u32("gemm_ex ldc", d.w[9], 32u);
  check_u32("gemm_ex tile", d.w[16], 0x5u);

  tpu_desc_v2_gemm_shape(&d, 4, 8, 64, 0x4000, 0, 0x100,
                         TPU_PREC_INT8, TPU_FLAG_RELU, 0x1);
  check_u32("shape lda(int8,k=64)", d.w[7], 64u);
  check_u32("shape ldc(n=8)",       d.w[9], 32u);
  tpu_desc_v2_gemm_shape(&d, 4, 8, 128, 0x4000, 0, 0x100,
                         TPU_PREC_INT4, 0, 0x1);
  check_u32("shape lda(int4,k=128)", d.w[7], 64u);
  tpu_desc_v2_gemm_shape(&d, 4, 8, 128, 0x4000, 0, 0x100,
                         TPU_PREC_TERN, 0, 0x1);
  check_u32("shape lda(tern,k=128)", d.w[7], 32u);

  tpu_desc_v2_copy(&d, 1, 0x4000, 0x6000, 64, 64, 64, 1);
  check_u32("copy w0(tmem)", d.w[0], TPU_OP_COPY | (1u << 16));
  check_u32("copy src", d.w[4], 0x4000u);
  check_u32("copy dst", d.w[6], 0x6000u);

  tpu_desc_v2_quant(&d, 8, 0x4000, 2, 0x10, 64, TPU_PREC_INT8);
  check_u32("quant w0", d.w[0], TPU_OP_QUANT);
  check_u32("quant m",  d.w[1], 8u);
  check_u32("quant lda", d.w[7], 64u);

  tpu_desc_v2_nop(&d);
  check_u32("nop w0", d.w[0], TPU_OP_NOP);

  tpu_desc_v2_dma(&d, 1, 0x200, 0x8000, 64);
  check_u32("dma w0", d.w[0], TPU_OP_DMA | (1u << TPU_DMA_DESC_DIR_SHIFT));
  check_u32("dma host", d.w[1], 0x200u);
  check_u32("dma l2",   d.w[2], 0x8000u);
  check_u32("dma len",  d.w[3], 64u);

  // ---------------------------------------------------------------- 队列
  std::printf("[desc] queue setup / enable\n");
  check_int("queue_setup",
            tpu_queue_setup(&dev, 0, SQ_HOST, QDEPTH, CQ_HOST, QDEPTH), TPU_OK);
  tpu_irq_enable(&dev, 1);
  check_int("enable", tpu_enable(&dev, 1), TPU_OK);

  // ---------------------------------------------------------------- 2) 参数校验
  std::printf("[desc] param checks\n");
  tpu_desc_v2_nop(&d);
  check_int("bad size",
            tpu_submit_desc(&dev, DESC_HOST, &d, 32, 0x1, 1), TPU_ERR_PARAM);
  check_int("bad align",
            tpu_submit_desc(&dev, DESC_HOST + 8, &d, 64, 0x2, 2),
            TPU_ERR_PARAM);

  // ---------------------------------------------------------------- 3) COPY
  std::printf("[desc] COPY via tpu_submit_desc\n");
  for (uint32_t i = 0; i < 16; i++) {
    uint32_t w = (0x30u + i) | ((0x40u + i) << 8) |
                 ((0x50u + i) << 16) | ((0x60u + i) << 24);
    dram_write(CP_SRC + 4 * i, w);
  }
  tpu_desc_v2_copy(&d, 1, CP_SRC, CP_DST, 64, 64, 64, 0);
  check_u32("copy status", run_desc(&dev, DESC_HOST, &d, 64, 0xD001, 1),
            TPU_E_NONE);
  {
    int bad = 0;
    for (uint32_t i = 0; i < 16; i++) {
      if (dram_read(CP_DST + 4 * i) != dram_read(CP_SRC + 4 * i)) bad++;
    }
    check_int("copy data", bad, 0);
  }

  // ---------------------------------------------------------------- 4) DMA 双向
  std::printf("[desc] OP_DMA via generator\n");
  uint32_t line[16];
  for (uint32_t i = 0; i < 16; i++) line[i] = 0xA0000000u + i;
  hb_write_line(4, line);                         // 主机地址 0x100
  tpu_desc_v2_dma(&d, 0, 0x100, DMA_L2, 64);
  check_u32("dma h2l status", run_desc(&dev, DESC_HOST, &d, 64, 0xD002, 2),
            TPU_E_NONE);
  {
    int bad = 0;
    for (uint32_t i = 0; i < 16; i++) {
      if (dram_read(DMA_L2 + 4 * i) != line[i]) bad++;
    }
    check_int("dma h2l data", bad, 0);
  }

  for (uint32_t i = 0; i < 16; i++) dram_write(DMA_L2_B + 4 * i, 0xB0000000u + i);
  tpu_desc_v2_dma(&d, 1, 0x200, DMA_L2_B, 64);
  check_u32("dma l2h status", run_desc(&dev, DESC_HOST, &d, 64, 0xD003, 3),
            TPU_E_NONE);
  {
    uint32_t got[16];
    int bad = 0;
    hb_read_line(8, got);                          // 主机地址 0x200
    for (uint32_t i = 0; i < 16; i++) {
      if (got[i] != 0xB0000000u + i) bad++;
    }
    check_int("dma l2h data", bad, 0);
  }

  // ---------------------------------------------------------------- 5) 非法 prec
  std::printf("[desc] illegal prec -> E_DESC_FLAGS\n");
  tpu_desc_v2_gemm_ex(&d, 1, 1, 64, 0x4000, 0, 0x100, 64, 64, 4,
                      0, 3, 0, 0x1);
  check_u32("prec3 status", run_desc(&dev, DESC_BAD, &d, 64, 0xD004, 4),
            TPU_E_DESC_FLAGS);
  check_u32("prec3 ERROR", tpu_get_error(&dev), TPU_E_DESC_FLAGS);
  tpu_clear_error(&dev);
  check_u32("ERROR cleared", tpu_get_error(&dev), TPU_E_NONE);

  tpu_enable(&dev, 0);
  tpu_close(&dev);

  std::printf("[desc] %s (%d failures)\n",
              failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
