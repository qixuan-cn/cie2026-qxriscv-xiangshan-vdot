//=============================================================================
// tpu_rtl_device.cpp -- T3b：把 Verilated tpu_top 当 emu 的 TPU 设备后端
//
//   - MMIO：cfg_we/cfg_re + cfg_addr/cfg_wdata/cfg_rdata（与 tpu_csr.sv 一致）
//   - 门铃：写 CTRL.RUN(0x008,bit0) 或 DQ_HEAD(0x014) 后跑 RTL 到 HALT/ERR
//   - 内存：mem_raddr/mem_raddr1/mem_s_raddr 组合读，mem_we 同步写
//           （复用 tpu_emu_ram_xs.c 的 goldenmem + difftest_ram + ref_memcpy）
//=============================================================================
#include "Vtpu_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstring>

extern "C" {
void tpu_xs_mem_read(uint32_t addr, void *buf, uint32_t n);
void tpu_xs_mem_write(uint32_t addr, const void *buf, uint32_t n, uint64_t strb);
}

static Vtpu_top *g_rtl = nullptr;

static void set_wide(VlWide<16> &w, const uint8_t *b) {
  for (int i = 0; i < 16; i++) { uint32_t v; std::memcpy(&v, b + i * 4, 4); w[i] = v; }
}
static void get_wide(const VlWide<16> &w, uint8_t *b) {
  for (int i = 0; i < 16; i++) { uint32_t v = w[i]; std::memcpy(b + i * 4, &v, 4); }
}

static bool in_pmem(uint32_t a) { return a >= 0x80000000u; }

static void serve_read() {
  uint8_t b[64];
  if (in_pmem(g_rtl->mem_raddr)) {
    tpu_xs_mem_read(g_rtl->mem_raddr, b, 64);
  } else {
    std::memset(b, 0, 64);
  }
  set_wide(g_rtl->mem_rdata, b);
  if (in_pmem(g_rtl->mem_raddr1)) {
    tpu_xs_mem_read(g_rtl->mem_raddr1, b, 64);
  } else {
    std::memset(b, 0, 64);
  }
  set_wide(g_rtl->mem_rdata1, b);
  uint32_t s = 0;
  if (in_pmem(g_rtl->mem_s_raddr)) tpu_xs_mem_read(g_rtl->mem_s_raddr, &s, 4);
  g_rtl->mem_s_rdata = s;
}

static void tick() {
  serve_read();
  g_rtl->clk = 0; g_rtl->eval();
  g_rtl->clk = 1; g_rtl->eval();
  if (g_rtl->mem_we) {
    uint8_t b[64];
    get_wide(g_rtl->mem_wdata, b);
    tpu_xs_mem_write(g_rtl->mem_waddr, b, 64, g_rtl->mem_wstrb);
  }
}

extern "C" void tpu_rtl_init(void) {
  if (!g_rtl) g_rtl = new Vtpu_top;
  g_rtl->clk = 0; g_rtl->rst_n = 0;
  g_rtl->cfg_we = 0; g_rtl->cfg_re = 0; g_rtl->cfg_addr = 0; g_rtl->cfg_wdata = 0;
  g_rtl->act_h_we = 0; g_rtl->act_h_idx = 0; g_rtl->act_h_off = 0; g_rtl->act_h_data = 0;
  g_rtl->tm_h_we = 0; g_rtl->tm_h_addr = 0; g_rtl->tm_h_data = 0;
  for (int i = 0; i < 8; i++) { g_rtl->clk = 0; g_rtl->eval(); g_rtl->clk = 1; g_rtl->eval(); }
  g_rtl->rst_n = 1;
  for (int i = 0; i < 4; i++) tick();
}

extern "C" uint32_t tpu_rtl_mmio_read(uint32_t off) {
  if (!g_rtl) tpu_rtl_init();
  g_rtl->cfg_re = 1; g_rtl->cfg_addr = off & 0xFFF; g_rtl->cfg_we = 0;
  g_rtl->eval();
  uint32_t v = g_rtl->cfg_rdata;
  g_rtl->cfg_re = 0;
  tick();
  return v;
}

extern "C" void tpu_rtl_mmio_write(uint32_t off, uint32_t data, uint32_t strb) {
  if (!g_rtl) tpu_rtl_init();
  (void)strb;
  uint32_t a = off & 0xFFF;
  g_rtl->cfg_we = 1; g_rtl->cfg_addr = a; g_rtl->cfg_wdata = data;
  tick();
  g_rtl->cfg_we = 0;
  tick();
  if (a == 0x014 || (a == 0x008 && (data & 1u))) {
    for (int i = 0; i < 4000000; i++) {
      tick();
      if (g_rtl->dbg_state == 6 || g_rtl->dbg_state == 7) break;
    }
  }
}

extern "C" int tpu_rtl_state(void) { return g_rtl ? (int)g_rtl->dbg_state : -1; }
