//=============================================================================
// tb_drv.cpp -- V1.5 驱动骨架端到端测试（驱动 API + Verilator 后端）
//
// 与前一个 tb_v15（直接拨 CSR/后门）不同，本用例只通过 drv/tpu_lib.c 的
// API 操作设备，验证驱动路径本身：
//   1) open 读身份（ID/VERSION/CAPS/DMA_CAP → 队列数/地址位宽）
//   2) queue_setup + enable + 中断使能
//   3) GEMM 描述符提交 → 完成（cookie/status/seq/qid）
//   4) 中断置位 → ack 清零
//   5) 非法 op 错误路径（status=E_DESC_OP、ERROR 可读可清）
//   6) SQ/CQ 头尾指针回绕（深度 16，连发 20 条）
// 运行：scripts/drv_test.sh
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

// 后门地址约定（见 tb_v15.cpp / tpu_host_mem）
static const uint32_t SQ_HOST  = 0x00001000;
static const uint32_t CQ_HOST  = 0x00002000;
static const uint32_t DESC_HOST = 0x00003000;
static const uint32_t BAD_DESC_HOST = 0x00003800;
static const uint32_t QDEPTH = 16;

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void reset_dut() {
  dut->rst_n     = 0;
  dut->cfg_we    = 0;
  dut->cfg_re    = 0;
  dut->cfg_addr  = 0;
  dut->cfg_wdata = 0;
  dut->bb_we     = 0;
  dut->bb_re     = 0;
  dut->bb_addr   = 0;
  dut->bb_wdata  = 0;
  dut->bb_wstrb  = 0;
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

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_tile_sim_top;

  reset_dut();

  tpu_backend_t be;
  tpu_sim_backend_init(&be, dut);

  tpu_dev_t dev;
  int rc;

  // ---------------------------------------------------------------- 打开
  std::printf("[drv] open / identity\n");
  rc = tpu_open(&dev, &be);
  check_int("tpu_open", rc, TPU_OK);
  check_u32("ID",        dev.info.id,         TPU_ID_RVTP);
  check_u32("VERSION",   dev.info.version,    TPU_VERSION_V15);
  check_u32("CAPS",      dev.info.caps,       TPU_CAPS_V15);
  check_u32("DMA_CAP",   dev.info.dma_cap,    TPU_DMA_CAP_V15);
  check_u32("nqueues",   dev.info.nqueues,    TPU_NQUEUES);
  check_u32("addr_width",dev.info.addr_width, 48);
  check_u32("DESC_V2",   dev.info.desc_v2,    TPU_DESC_V2_V15);

  // ---------------------------------------------------------------- 队列
  std::printf("[drv] queue setup / enable\n");
  rc = tpu_queue_setup(&dev, 0, SQ_HOST, QDEPTH, CQ_HOST, QDEPTH);
  check_int("queue_setup", rc, TPU_OK);
  tpu_irq_enable(&dev, 1);
  tpu_irq_mask(&dev, 0);
  rc = tpu_enable(&dev, 1);
  check_int("enable", rc, TPU_OK);

  // ---------------------------------------------------------------- GEMM
  std::printf("[drv] GEMM submit/wait\n");
  tpu_desc_v2_t desc;
  // B 为 ACT 块号（需 < ACT_NBLK）、C 为 TMEM 字地址（需 < TMEM_WORDS）
  tpu_desc_v2_gemm(&desc, 4, 4, 64,
                   0x00004000, 0x00000000, 0x00000100,
                   64, 64, 64, 0x1);
  be.mem_write(be.ctx, DESC_HOST, desc.w, sizeof(desc.w));

  rc = tpu_submit_ptr(&dev, DESC_HOST, TPU_DESC_MAX_BYTES, 0xCAFE, 1);
  check_int("submit", rc, TPU_OK);

  tpu_cq_entry_t cq;
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 4000);
  check_int("wait", rc, 1);
  check_u32("cq.cookie", tpu_cq_cookie(&cq), 0xCAFE);
  check_u32("cq.status", tpu_cq_status(&cq), TPU_E_NONE);
  check_u32("cq.seq",    tpu_cq_seq(&cq),    1);
  check_u32("cq.qid",    tpu_cq_qid(&cq),    0);

  check_u32("irq line", dut->irq, 1);
  tpu_irq_ack(&dev);
  check_u32("irq after ack", dut->irq, 0);

  tpu_telemetry_t tel;
  tpu_telemetry(&dev, &tel);
  check_u32("ICOUNT", tel.icount, 1);
  check_u32("ERROR",  tel.error,  TPU_E_NONE);

  // ---------------------------------------------------------------- 错误路径
  std::printf("[drv] error path (bad op)\n");
  tpu_desc_v2_zero(&desc);
  desc.w[0] = 0x77;
  desc.w[1] = 4;
  desc.w[2] = 4;
  desc.w[3] = 64;
  desc.w[16] = 0x1;
  be.mem_write(be.ctx, BAD_DESC_HOST, desc.w, sizeof(desc.w));

  rc = tpu_submit_ptr(&dev, BAD_DESC_HOST, TPU_DESC_MAX_BYTES, 0xBEEF, 2);
  check_int("submit bad", rc, TPU_OK);
  std::memset(&cq, 0, sizeof(cq));
  rc = tpu_wait(&dev, &cq, 4000);
  check_int("wait bad", rc, 1);
  check_u32("cq.status bad", tpu_cq_status(&cq), TPU_E_DESC_OP);
  check_u32("cq.cookie bad", tpu_cq_cookie(&cq), 0xBEEF);
  check_u32("ERROR",         tpu_get_error(&dev), TPU_E_DESC_OP);

  tpu_clear_error(&dev);
  check_u32("ERROR cleared", tpu_get_error(&dev), TPU_E_NONE);

  // ---------------------------------------------------------------- 回绕
  std::printf("[drv] queue wrap-around (20 cmds, depth %u)\n", QDEPTH);
  // B 为 ACT 块号（需 < ACT_NBLK）、C 为 TMEM 字地址（需 < TMEM_WORDS）
  tpu_desc_v2_gemm(&desc, 4, 4, 64,
                   0x00004000, 0x00000000, 0x00000100,
                   64, 64, 64, 0x1);
  be.mem_write(be.ctx, DESC_HOST, desc.w, sizeof(desc.w));

  int bad = 0;
  for (uint32_t i = 0; i < 20; i++) {
    uint32_t cookie = 0x1000 + i;
    rc = tpu_submit_ptr(&dev, DESC_HOST, TPU_DESC_MAX_BYTES, cookie, 3 + i);
    if (rc != TPU_OK) { bad++; continue; }
    std::memset(&cq, 0, sizeof(cq));
    rc = tpu_wait(&dev, &cq, 4000);
    if (rc != 1 || tpu_cq_status(&cq) != TPU_E_NONE ||
        tpu_cq_cookie(&cq) != cookie || tpu_cq_seq(&cq) != (3 + i)) {
      bad++;
    }
  }
  check_int("wrap errors", bad, 0);
  tpu_telemetry(&dev, &tel);
  check_u32("ICOUNT total", tel.icount, 22);
  check_u32("SQ tail reg",  be.rd32(be.ctx, TPU_SQ_REG(0, TPU_Q_TAIL)), 22 % QDEPTH);
  check_u32("CQ head reg",  be.rd32(be.ctx, TPU_CQ_REG(0, TPU_Q_HEAD)), 22 % QDEPTH);

  tpu_enable(&dev, 0);
  tpu_close(&dev);

  std::printf("[drv] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
