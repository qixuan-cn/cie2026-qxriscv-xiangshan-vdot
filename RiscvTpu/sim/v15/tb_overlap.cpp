//=============================================================================
// tb_overlap.cpp -- A27 描述符级并发预取 / DMA-计算重叠验证
//
// 在 tpu_v15_overlap_sim_top（tpu_v15_tile_top 以 PREFETCH=1 例化）上：
//   q0 中提交两条同队列描述符：
//     1) 长时间运行的长 GEMM（64x64x64，int8）；
//     2) 同队列紧随其后的 OP_DMA（主机→L2，512 B）。
// 期望：GEMM 执行期间预取第 2 条 DMA 并与之重叠，最终
//   ICOUNT=2、SQ_HEAD=2、两条 CQ 按序成功、OVERLAP_CYC>0、DMA 数据正确。
//
// 运行： scripts/v15_overlap_test.sh
//=============================================================================
#include "Vtpu_v15_overlap_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v15_overlap_sim_top *dut;
static int g_fail = 0;

static const uint32_t SQ_HOST   = 0x00004000;   // q0 SQ
static const uint32_t CQ_HOST   = 0x00005000;   // q0 CQ
static const uint32_t DESC0     = 0x00006000;   // GEMM 描述符
static const uint32_t DESC1     = 0x00006100;   // DMA 描述符
static const uint32_t QDEPTH    = 16;
static const uint32_t GEMM_A    = 0x00001000;   // GEMM 权重（L2，与 DMA 目标不重叠）
static const uint32_t DMA_HOST  = 0x00001000;   // DMA 主机源（AXI 行 64）
static const uint32_t DMA_L2    = 0x00040000;   // DMA L2 目标
static const uint32_t DMA_LINES = 8;            // 512 B
static const uint32_t CS_OVERLAP_CYC = 0x02C;   // A27 只读重叠计数

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->cfg_we = 0; dut->cfg_re = 0; dut->cfg_addr = 0; dut->cfg_wdata = 0;
  dut->bb_we = 0; dut->bb_addr = 0; dut->bb_wdata = 0; dut->bb_wstrb = 0;
  dut->bb_re = 0;
  dut->act_h_we = 0; dut->act_h_idx = 0; dut->act_h_off = 0; dut->act_h_data = 0;
  dut->tm_h_we = 0; dut->tm_h_addr = 0; dut->tm_h_data = 0;
  dut->dram_we = 0; dut->dram_re = 0; dut->dram_addr = 0;
  dut->dram_wdata = 0; dut->dram_wstrb = 0;
  dut->hb_we = 0; dut->hb_line = 0;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-24s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-24s got=0x%08x exp=0x%08x\n", name, got, exp);
    g_fail++;
  }
}

// ---------------------------------------------------------------- BAR0（直连）
static uint32_t cfg_read(uint32_t addr) {
  dut->cfg_we = 0; dut->cfg_re = 1; dut->cfg_addr = addr & 0xFFFu;
  dut->eval();
  uint32_t v = dut->cfg_rdata;
  dut->cfg_re = 0;
  return v;
}

static void cfg_write(uint32_t addr, uint32_t data) {
  dut->cfg_re = 0; dut->cfg_addr = addr & 0xFFFu;
  dut->cfg_wdata = data; dut->cfg_we = 1;
  tick();
  dut->cfg_we = 0;
  tick();
}

// ---------------------------------------------------------------- 队列后门
static void bb_write32(uint32_t addr, uint32_t val) {
  dut->bb_addr = addr & 0xFFFFFu; dut->bb_wdata = val; dut->bb_wstrb = 0xF; dut->bb_we = 1;
  tick();
  dut->bb_we = 0;
  tick();
}

static uint32_t bb_read32(uint32_t addr) {
  dut->bb_addr = addr & 0xFFFFFu; dut->bb_re = 1;
  dut->eval();
  uint32_t v = dut->bb_rdata;
  tick();
  dut->bb_re = 0;
  tick();
  return v;
}

static void put_desc(uint32_t addr, const tpu_desc_v2_t *d) {
  for (int i = 0; i < 16; i++) bb_write32(addr + (uint32_t)i * 4, d->w[i]);
}

static void put_sq_ptr(uint32_t idx, uint32_t desc_addr, uint32_t size,
                       uint32_t cookie, uint32_t seq, uint32_t qid) {
  tpu_sq_entry_t e;
  tpu_sq_init_ptr(&e, desc_addr, size, cookie, seq, qid);
  uint32_t base = SQ_HOST + idx * TPU_SQ_ENTRY_BYTES;
  const uint32_t *p = reinterpret_cast<const uint32_t *>(&e);
  for (int i = 0; i < 8; i++) bb_write32(base + (uint32_t)i * 4, p[i]);
}

// ---------------------------------------------------------------- L2 / 主机后门
static void hb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->hb_we = 1; dut->hb_line = line & 0x3FFu;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = w[i];
  tick();
  dut->hb_we = 0;
  tick();
}

static uint32_t dram_read(uint32_t addr) {
  dut->dram_we = 0; dut->dram_re = 1; dut->dram_addr = addr;
  dut->eval();
  uint32_t v = dut->dram_rdata;
  dut->dram_re = 0;
  dut->eval();
  return v;
}

static uint32_t cq_cookie(uint32_t idx) { return bb_read32(CQ_HOST + idx * TPU_CQ_ENTRY_BYTES + 0); }
static uint32_t cq_status(uint32_t idx) { return bb_read32(CQ_HOST + idx * TPU_CQ_ENTRY_BYTES + 4) & 0xFFu; }
static uint32_t cq_seq(uint32_t idx) {
  return (bb_read32(CQ_HOST + idx * TPU_CQ_ENTRY_BYTES + 8) >> 8) & 0xFFFFFFu;
}
static uint32_t cq_qid(uint32_t idx) { return bb_read32(CQ_HOST + idx * TPU_CQ_ENTRY_BYTES + 12) & 0x3u; }

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_overlap_sim_top;
  reset_dut();

  std::printf("[overlap] setup q0 + descriptors\n");

  // 1) 队列配置
  cfg_write(TPU_SQ_REG(0, TPU_Q_BASE), SQ_HOST);
  cfg_write(TPU_SQ_REG(0, TPU_Q_SIZE), QDEPTH);
  cfg_write(TPU_CQ_REG(0, TPU_Q_BASE), CQ_HOST);
  cfg_write(TPU_CQ_REG(0, TPU_Q_SIZE), QDEPTH);

  // 2) 两条描述符：长 GEMM，然后同队列 OP_DMA(H2L, 512 B)
  tpu_desc_v2_t d;
  // 长 GEMM：m=64,n=8,k=2048(int8)。注意 V1 MXU 的列计数仅 4 bit（n<=15），
  // 故用较大的 k 拉长计算时间（约 7k 周期），足以覆盖 512 B DMA。
  tpu_desc_v2_gemm_shape(&d, 64, 8, 2048, GEMM_A, 0, 0x100, TPU_PREC_INT8, 0, 1);
  put_desc(DESC0, &d);
  tpu_desc_v2_dma(&d, 0, DMA_HOST, DMA_L2, DMA_LINES * 64u);
  put_desc(DESC1, &d);

  // 3) 主机侧 DMA 源数据
  uint32_t src[DMA_LINES][16];
  for (uint32_t l = 0; l < DMA_LINES; l++) {
    for (int i = 0; i < 16; i++)
      src[l][i] = 0xA2700000u + (l << 8) + (uint32_t)i;
    hb_write_line((DMA_HOST >> 6) + l, src[l]);
  }

  // 4) SQ 条目：两条同时入队（tail=2），让预取能看到下一条
  put_sq_ptr(0, DESC0, 64, 0xA001u, 1u, 0);
  put_sq_ptr(1, DESC1, 64, 0xA002u, 2u, 0);

  // 5) 启动：先写 doorbell，再使能
  cfg_write(TPU_SQ_REG(0, TPU_Q_TAIL), 2);
  cfg_write(TPU_CSR_CTRL, TPU_CTRL_ENABLE);

  // 6) 等待两条完成
  uint32_t tail = 0;
  for (int i = 0; i < 400000; i++) {
    tick();
    if ((i & 7) == 0) {
      tail = cfg_read(TPU_CQ_REG(0, TPU_Q_TAIL));
      if (tail >= 2) break;
    }
  }
  std::printf("[overlap] cq_tail=%u\n", tail);
  check_u32("cq tail", tail, 2u);

  // 7) CQ 两条：顺序 = GEMM 在前、DMA 在后
  check_u32("cq0 cookie (GEMM)", cq_cookie(0), 0xA001u);
  check_u32("cq0 status", cq_status(0), TPU_E_NONE);
  check_u32("cq0 seq", cq_seq(0), 1u);
  check_u32("cq0 qid", cq_qid(0), 0u);
  check_u32("cq1 cookie (DMA)", cq_cookie(1), 0xA002u);
  check_u32("cq1 status", cq_status(1), TPU_E_NONE);
  check_u32("cq1 seq", cq_seq(1), 2u);
  check_u32("cq1 qid", cq_qid(1), 0u);

  // 8) 计数与 SQ_HEAD
  check_u32("CS_ICOUNT", cfg_read(TPU_CSR_ICOUNT), 2u);
  check_u32("SQ_HEAD", cfg_read(TPU_SQ_REG(0, TPU_Q_HEAD)), 2u);

  uint32_t ov = cfg_read(CS_OVERLAP_CYC);
  std::printf("[overlap] CS_OVERLAP_CYC=%u\n", ov);
  if (ov > 0) {
    std::printf("  PASS %-24s = %u (>0)\n", "overlap cycles", ov);
  } else {
    std::printf("  FAIL %-24s = 0 (预期 >0)\n", "overlap cycles");
    g_fail++;
  }

  // 9) DMA 搬移后的 L2 数据
  {
    int bad = 0;
    for (uint32_t l = 0; l < DMA_LINES; l++)
      for (int i = 0; i < 16; i++)
        if (dram_read(DMA_L2 + l * 64u + (uint32_t)i * 4) != src[l][i]) bad++;
    check_u32("dma l2 data bad words", (uint32_t)bad, 0u);
  }

  std::printf("[overlap] %s (%d failures)\n", g_fail == 0 ? "PASS" : "FAIL", g_fail);
  std::printf("DONE\n");
  dut->final();
  delete dut;
  return g_fail == 0 ? 0 : 1;
}
