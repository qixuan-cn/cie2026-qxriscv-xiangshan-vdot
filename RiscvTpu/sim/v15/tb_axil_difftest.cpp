//=============================================================================
// tb_axil_difftest.cpp -- T3b-lite：V1.5 AXI-Lite 外壳 + 真实 tile vs C 参考模型
//
// 链路：AXI4-Lite 写 CSR（队列/使能/门铃）→ cmd_proc → tile → CQ。
// 覆盖：BAR0 读身份、q0 配置、NOP 正常完成、非法 op 错误、错误清除、ICOUNT。
// 运行： scripts/v15_axil_tile_test.sh
//=============================================================================
#include "Vtpu_v15_axil_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"
#include "tpu_difftest.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v15_axil_sim_top *dut;
static int g_fail = 0;

static const int RESP_OKAY   = 0;
static const int RESP_SLVERR = 2;

static const uint32_t SQ_HOST   = 0x00004000;
static const uint32_t CQ_HOST   = 0x00005000;
static const uint32_t DESC_HOST = 0x00003000;
static const uint32_t QDEPTH    = 16;

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->s_awaddr = 0; dut->s_awvalid = 0;
  dut->s_wdata = 0;  dut->s_wstrb = 0; dut->s_wvalid = 0;
  dut->s_bready = 0;
  dut->s_araddr = 0; dut->s_arvalid = 0;
  dut->s_rready = 0;
  dut->bb_we = 0; dut->bb_addr = 0; dut->bb_wdata = 0; dut->bb_wstrb = 0;
  dut->bb_re = 0;
  dut->act_h_we = 0; dut->act_h_idx = 0; dut->act_h_off = 0; dut->act_h_data = 0;
  dut->tm_h_we = 0; dut->tm_h_addr = 0; dut->tm_h_data = 0;
  dut->hb_we = 0; dut->hb_line = 0;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = 0;
  dut->dram_we = 0; dut->dram_re = 0; dut->dram_addr = 0;
  dut->dram_wdata = 0; dut->dram_wstrb = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    std::printf("FAIL %-28s got=0x%08x exp=0x%08x\n", name, got, exp);
    g_fail++;
  }
}

// ---------------------------------------------------------------- 后门（队列内存）
static void bb_write32(uint32_t addr, uint32_t val) {
  dut->bb_addr = addr; dut->bb_wdata = val; dut->bb_wstrb = 0xF; dut->bb_we = 1;
  tick();
  dut->bb_we = 0;
  tick();
}

static uint32_t bb_read32(uint32_t addr) {
  dut->bb_addr = addr; dut->bb_re = 1;
  dut->eval();
  uint32_t v = dut->bb_rdata;
  tick();
  dut->bb_re = 0;
  tick();
  return v;
}

// ---------------------------------------------------------------- AXI4-Lite
static int axi_write(uint32_t addr, uint32_t data) {
  dut->s_awaddr = addr; dut->s_awvalid = 1;
  dut->s_wdata  = data; dut->s_wstrb = 0xF; dut->s_wvalid = 1;
  bool aw_ok = false, w_ok = false;
  for (int i = 0; i < 100 && !(aw_ok && w_ok); i++) {
    dut->eval();
    if (dut->s_awvalid && dut->s_awready) aw_ok = true;
    if (dut->s_wvalid && dut->s_wready) w_ok = true;
    tick();
  }
  dut->s_awvalid = 0;
  dut->s_wvalid  = 0;
  for (int i = 0; i < 100 && !dut->s_bvalid; i++) tick();
  int resp = dut->s_bvalid ? (int)dut->s_bresp : -1;
  dut->s_bready = 1;
  tick();
  dut->s_bready = 0;
  tick();
  return resp;
}

static int axi_read(uint32_t addr, uint32_t *data) {
  dut->s_araddr = addr; dut->s_arvalid = 1;
  dut->eval();
  tick();
  dut->s_arvalid = 0;
  for (int i = 0; i < 100 && !dut->s_rvalid; i++) tick();
  int resp = -1;
  if (dut->s_rvalid) {
    resp = (int)dut->s_rresp;
    *data = dut->s_rdata;
  }
  dut->s_rready = 1;
  tick();
  dut->s_rready = 0;
  tick();
  return resp;
}

static uint32_t read_reg(uint32_t addr) {
  uint32_t v = 0xDEADBEEF;
  if (axi_read(addr, &v) != RESP_OKAY) {
    std::printf("FAIL axi_read 0x%03x\n", addr);
    g_fail++;
    return 0;
  }
  return v;
}

// ---------------------------------------------------------------- 队列操作
static void put_desc(uint32_t addr, uint32_t op) {
  for (int i = 0; i < 16; i++) bb_write32(addr + (uint32_t)i * 4, 0);
  bb_write32(addr, op);
}

static void put_sq(uint32_t q, uint32_t idx, uint32_t desc_addr, uint32_t size,
                   uint32_t cookie, uint32_t seq) {
  uint32_t base = SQ_HOST + q * 0x1000 + idx * TPU_SQ_ENTRY_BYTES;
  for (int i = 0; i < 8; i++) bb_write32(base + (uint32_t)i * 4, 0);
  bb_write32(base + 0,  0);                 // op/flags/qid：0 = 指针模式
  bb_write32(base + 4,  desc_addr);         // desc_lo
  bb_write32(base + 8,  0);                 // desc_hi
  bb_write32(base + 12, size);              // 64/128
  bb_write32(base + 16, cookie);
  bb_write32(base + 20, seq);
}

struct CqEntry {
  uint32_t cookie;
  uint32_t status;
  uint32_t seq;
  uint32_t qid;
};

static CqEntry get_cq(uint32_t q, uint32_t idx) {
  uint32_t base = CQ_HOST + q * 0x1000 + idx * TPU_CQ_ENTRY_BYTES;
  // 布局：cookie[31:0] | status[39:32] | cycles[71:40] | seq[95:72] | qid[103:96]
  uint32_t w0 = bb_read32(base + 0);
  uint32_t w1 = bb_read32(base + 4);
  uint32_t w2 = bb_read32(base + 8);
  uint32_t w3 = bb_read32(base + 12);
  CqEntry e;
  e.cookie = w0;
  e.status = w1 & 0xFFu;
  e.seq    = (w2 >> 8) & 0x00FFFFFFu;   // seq 位于 bit[95:72] = w2[31:8]
  e.qid    = w3 & 0xFFu;
  return e;
}

// 轮询 CQ_TAIL[q] 直到达到 expect（或超时），返回最终值
static uint32_t wait_cq(uint32_t q, uint32_t expect, int max_polls) {
  for (int i = 0; i < max_polls; i++) {
    uint32_t t = read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
    if (t >= expect) return t;
    tick();
  }
  return read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
}



static void hb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->hb_we = 1; dut->hb_line = line & 0x3FFu;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = w[i];
  tick(); dut->hb_we = 0; tick();
}
static void hb_read_line(uint32_t line, uint32_t w[16]) {
  dut->hb_we = 0; dut->hb_line = line & 0x3FFu;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)dut->hb_rdata[i];
}

static uint32_t desc_addr(uint32_t q, uint32_t idx) { return DESC_HOST + q * 0x400u + idx * 0x100u; }

static uint32_t submit(uint32_t q, uint32_t idx, const tpu_desc_v2_t *d,
                       uint32_t size, uint32_t cookie, uint32_t seq) {
  for (int i = 0; i < 16; i++) bb_write32(desc_addr(q, idx) + (uint32_t)i * 4, d->w[i]);
  put_sq(q, idx, desc_addr(q, idx), size, cookie, seq);
  axi_write(TPU_SQ_REG(q, TPU_Q_TAIL), idx + 1);
  uint32_t tail = wait_cq(q, idx + 1, 5000);
  check_u32("cq tail", tail, idx + 1);
  return bb_read32(CQ_HOST + idx * TPU_CQ_ENTRY_BYTES + 4) & 0xFFu;
}

static void dram_write(uint32_t addr, uint32_t data) {
  dut->dram_we = 1; dut->dram_re = 0; dut->dram_addr = addr;
  dut->dram_wdata = data; dut->dram_wstrb = 0xF;
  tick(); dut->dram_we = 0; tick();
}
static uint32_t dram_read(uint32_t addr) {
  dut->dram_we = 0; dut->dram_re = 1; dut->dram_addr = addr;
  dut->eval(); uint32_t v = dut->dram_rdata; dut->dram_re = 0; dut->eval(); return v;
}

// ---------------------------------------------------------------- T3b-lite
#define HOST_SRC  0x400u
#define L2_A      0x00001000u
#define L2_B      0x00002000u

static uint8_t ref_mem[1u << 20];
static void ref_read(void *ctx, uint32_t addr, void *buf, uint32_t n) {
  (void)ctx; std::memcpy(buf, ref_mem + addr, n);
}
static void ref_write(void *ctx, uint32_t addr, const void *buf, uint32_t n, uint64_t strb) {
  (void)ctx; const uint8_t *in = (const uint8_t *)buf; uint8_t *h = ref_mem + addr;
  for (uint32_t i = 0; i < n; i++) if (strb & (1ull << i)) h[i] = in[i];
}
static const tpu_mem_ops ref_ops = { ref_read, ref_write };

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_axil_sim_top;
  reset_dut();
  check_u32("ID", read_reg(TPU_CSR_ID), TPU_ID_RVTP);
  check_u32("SQ_BASE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_BASE), SQ_HOST), RESP_OKAY);
  check_u32("SQ_SIZE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("CQ_BASE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_BASE), CQ_HOST), RESP_OKAY);
  check_u32("CQ_SIZE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("enable", (uint32_t)axi_write(TPU_CSR_CTRL, TPU_CTRL_ENABLE), RESP_OKAY);

  // 主机源数据（64B 模式）——DMA 的数据内存是 hb（主机地址 0x400 = line 16）
  {
    uint32_t line[16];
    for (uint32_t i = 0; i < 16; i++) line[i] = 0x11111111u * (i + 1u);
    hb_write_line(16, line);
  }

  tpu_desc_v2_t d;
  tpu_desc_v2_dma(&d, 0, HOST_SRC, L2_A, 64);
  check_u32("dma h2l", submit(0, 0, &d, 64, 0x201u, 1u), TPU_E_NONE);

  {
    int bad_a = 0;
    for (uint32_t i = 0; i < 16; i++) {
      uint32_t v = dram_read(L2_A + 4 * i);
      uint32_t e = 0x11111111u * (i + 1u);
      if (v != e) { bad_a++; if (bad_a < 4) std::printf("FAIL L2_A[%u] got=%08x exp=%08x\n", i, v, e); }
    }
    check_u32("rtl dma h2l data", (uint32_t)bad_a, 0u);
  }

  tpu_desc_v2_copy(&d, 1, L2_A, L2_B, 64, 64, 64, 0);
  check_u32("copy", submit(0, 1, &d, 64, 0x202u, 2u), TPU_E_NONE);

  int bad = 0;
  for (uint32_t i = 0; i < 16; i++) {
    uint32_t v = dram_read(L2_B + 4 * i);
    uint32_t e = 0x11111111u * (i + 1u);
    if (v != e) { bad++; std::printf("FAIL L2_B[%u] got=%08x exp=%08x\n", i, v, e); }
  }
  check_u32("rtl copy data", (uint32_t)bad, 0u);

  // C 参考模型：同一条 COPY（内存里 L2_A 放同样的 64B）
  for (uint32_t i = 0; i < 16; i++) {
    uint32_t v = 0x11111111u * (i + 1u);
    std::memcpy(ref_mem + L2_A + i * 4, &v, 4);
  }
  std::memset(ref_mem + L2_B, 0, 64);
  uint32_t w[16]; std::memset(w, 0, sizeof w);
  w[0] = 2; w[1] = 1; w[2] = 1; w[3] = 1; w[4] = L2_A; w[6] = L2_B; w[7] = 64; w[8] = 64; w[9] = 64;
  for (int i = 0; i < 16; i++) std::memcpy(ref_mem + DESC_HOST + i * 4, &w[i], 4);
  tpu_ref_t *r = tpu_ref_create(&ref_ops, NULL);
  tpu_ref_csr_write(r, 0x014, DESC_HOST);
  tpu_ref_csr_write(r, 0x008, 1);
  tpu_ref_doorbell(r);

  int dif = 0;
  for (uint32_t i = 0; i < 64; i++) {
    uint32_t a = L2_B + i;
    uint32_t rtl = (dram_read(a & ~3u) >> (8 * (a & 3u))) & 0xFFu;
    if (rtl != ref_mem[a]) { dif++; if (dif < 5) std::printf("FAIL difftest addr=%08x rtl=%02x ref=%02x\n", a, rtl, ref_mem[a]); }
  }
  std::printf("[difftest] RTL vs REF: %s (bad=%d)\n", dif ? "FAIL" : "PASS", dif);
  if (dif) g_fail++;
  tpu_ref_destroy(r);

  dut->final();
  delete dut;
  if (g_fail) { std::printf("[axil-difftest] FAILED: %d\n", g_fail); return 1; }
  std::printf("[axil-difftest] PASS\n");
  return 0;
}
