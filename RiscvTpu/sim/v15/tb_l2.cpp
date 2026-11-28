//=============================================================================
// tb_l2.cpp -- L2 SMEM（qid 分区 + SECDED ECC）验证
//
// 覆盖：分区写入/读回、分区隔离、单比特纠错、双比特检出、越界读写、ECC 计数。
// 运行： scripts/v15_l2_test.sh
//=============================================================================
#include "Vtpu_l2_smem.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_l2_smem *dut;
static int g_fail = 0;

static const uint32_t PART = 1024;   // MEM_LINES/NQ = 4096/4

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->wr_en = 0; dut->wr_qid = 0; dut->wr_line = 0;
  dut->wr_strb = ~0ULL;
  dut->rd_en = 0; dut->rd_qid = 0; dut->rd_line = 0;
  dut->rd32_qid = 0; dut->rd32_line = 0; dut->rd32_word = 0;
  dut->inj_en = 0; dut->inj_qid = 0; dut->inj_line = 0;
  dut->inj_word = 0; dut->inj_bit = 0;
  for (int i = 0; i < 16; i++) dut->wr_data[i] = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static uint32_t pattern(uint32_t q, uint32_t line, int i) {
  return 0x5A000000u | ((q & 0x3u) << 24) | ((line & 0xFFFu) << 12) | (uint32_t)i;
}

static void fill_pat(uint32_t q, uint32_t line, uint32_t w[16]) {
  for (int i = 0; i < 16; i++) w[i] = pattern(q, line, i);
}

static bool wr_line(uint32_t q, uint32_t line, const uint32_t w[16]) {
  dut->wr_en = 1; dut->wr_qid = (uint8_t)q; dut->wr_line = line;
  dut->wr_strb = ~0ULL;
  for (int i = 0; i < 16; i++) dut->wr_data[i] = w[i];
  dut->eval();
  bool ovf = dut->wr_ovf;
  tick();
  dut->wr_en = 0;
  tick();
  return ovf;
}

struct RdRes {
  bool ovf;
  bool corr;
  bool dbl;
  uint32_t w[16];
};

static RdRes rd_line(uint32_t q, uint32_t line) {
  RdRes r;
  dut->rd_en = 1; dut->rd_qid = (uint8_t)q; dut->rd_line = line;
  dut->eval();
  r.ovf  = dut->rd_ovf;
  r.corr = dut->ecc_1bit_pulse;
  r.dbl  = dut->ecc_2bit_pulse;
  for (int i = 0; i < 16; i++) r.w[i] = dut->rd_data[i];
  tick();                 // rd_en 保持到本拍，ECC 计数器在此更新
  dut->rd_en = 0;
  tick();
  return r;
}

static void inject(uint32_t q, uint32_t line, uint32_t word, uint32_t bit) {
  dut->inj_en = 1; dut->inj_qid = (uint8_t)q; dut->inj_line = line;
  dut->inj_word = (uint8_t)word; dut->inj_bit = (uint8_t)bit;
  tick();
  dut->inj_en = 0;
  tick();
}

static void check_data(const char *name, uint32_t q, uint32_t line,
                       const uint32_t got[16], const uint32_t exp[16]) {
  for (int i = 0; i < 16; i++) {
    if (got[i] != exp[i]) {
      std::printf("FAIL %-18s q%u line=%u word=%d got=%08x exp=%08x\n",
                  name, q, line, i, got[i], exp[i]);
      g_fail++;
      return;
    }
  }
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    std::printf("FAIL %-18s got=%u exp=%u\n", name, got, exp);
    g_fail++;
  }
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_l2_smem;
  reset_dut();

  uint32_t exp[16], got[16], tmp[16];

  // ---------------------------------------------------------------- 写/读回 + 隔离
  for (uint32_t q = 0; q < 4; q++) {
    fill_pat(q, 0, exp);
    check_u32("wr ovf=0", (uint32_t)wr_line(q, 0, exp), 0);
  }
  for (uint32_t q = 0; q < 4; q++) {
    fill_pat(q, 0, exp);
    RdRes r = rd_line(q, 0);
    check_u32("rd ovf=0", (uint32_t)r.ovf, 0);
    check_u32("rd clean", (uint32_t)(r.corr || r.dbl), 0);
    check_data("rd back", q, 0, r.w, exp);
  }
  {
    RdRes r = rd_line(0, 1);
    for (int i = 0; i < 16; i++) tmp[i] = 0;
    check_data("untouched=0", 0, 1, r.w, tmp);
  }

  // ---------------------------------------------------------------- 副读口（单字）
  for (uint32_t j = 0; j < 16; j += 5) {
    fill_pat(2, 0, exp);
    dut->rd32_qid = 2; dut->rd32_line = 0;
    dut->rd32_word = (uint8_t)j;
    dut->eval();
    check_u32("rd32 word", (uint32_t)dut->rd32_data, exp[j]);
    dut->rd32_qid = 0;
    dut->eval();
  }

  // ---------------------------------------------------------------- 单比特纠错
  inject(1, 0, 3, 5);
  fill_pat(1, 0, exp);
  {
    RdRes r = rd_line(1, 0);
    check_u32("1bit corr", (uint32_t)r.corr, 1);
    check_u32("1bit no dbl", (uint32_t)r.dbl, 0);
    check_data("1bit data", 1, 0, r.w, exp);
  }

  // ---------------------------------------------------------------- 双比特检出
  inject(2, 0, 7, 0);
  inject(2, 0, 7, 1);
  fill_pat(2, 0, exp);
  {
    RdRes r = rd_line(2, 0);
    check_u32("2bit dbl", (uint32_t)r.dbl, 1);
    check_u32("2bit no corr", (uint32_t)r.corr, 0);
    // 双错不纠正：word7 低 2 位与写入值不同
    check_u32("2bit uncorrected", r.w[7] ^ exp[7], 0x3u);
  }

  // ---------------------------------------------------------------- 越界
  fill_pat(0, PART, exp);
  check_u32("wr ovf=1", (uint32_t)wr_line(0, PART, exp), 1);
  {
    RdRes r = rd_line(0, PART);
    check_u32("rd ovf=1", (uint32_t)r.ovf, 1);
    for (int i = 0; i < 16; i++) tmp[i] = 0;
    check_data("rd ovf=0", 0, PART, r.w, tmp);
  }

  // ---------------------------------------------------------------- 计数
  check_u32("ecc1 cnt", dut->ecc_1bit_cnt, 1);
  check_u32("ecc2 cnt", dut->ecc_2bit_cnt, 1);

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[l2] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[l2] PASS\n");
  return 0;
}
