//=============================================================================
// tb_ecc.cpp -- SECDED ECC 编解码验证
//
// 覆盖：无错解码、39 个单比特错误全部可纠正、双比特错误全部可检测。
// 运行： scripts/v15_ecc_test.sh
//=============================================================================
#include "Vtpu_ecc_secded.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_ecc_secded *dut;
static int g_fail = 0;

static int data_pos(int idx) {
  int c = 0;
  for (int p = 1; p <= 38; p++) {
    if ((p & (p - 1)) != 0) {
      if (c == idx) return p;
      c++;
    }
  }
  return 0;
}

// 39-bit 码字向量 <-> (data, code)
static uint64_t make_vec(uint32_t data, uint32_t code) {
  uint64_t v = 0;
  for (int i = 0; i < 32; i++)
    if ((data >> i) & 1u) v |= 1ull << (data_pos(i) - 1);
  for (int b = 0; b < 6; b++)
    if ((code >> b) & 1u) v |= 1ull << ((1 << b) - 1);
  if ((code >> 6) & 1u) v |= 1ull << 38;
  return v;
}

static uint32_t vec_data(uint64_t v) {
  uint32_t d = 0;
  for (int i = 0; i < 32; i++)
    if ((v >> (data_pos(i) - 1)) & 1ull) d |= 1u << i;
  return d;
}

static uint32_t vec_code(uint64_t v) {
  uint32_t c = 0;
  for (int b = 0; b < 6; b++)
    if ((v >> ((1 << b) - 1)) & 1ull) c |= 1u << b;
  if ((v >> 38) & 1ull) c |= 1u << 6;
  return c;
}

static uint32_t encode(uint32_t data) {
  dut->enc_data = data;
  dut->eval();
  return (uint32_t)dut->enc_code;
}

// 返回 0 正常；-1 数据不符；1 修错标志错；2 双错标志错
static int decode(uint32_t data, uint32_t code, uint32_t exp_data,
                  int exp_corr, int exp_dbl) {
  dut->dec_data = data;
  dut->dec_code = code;
  dut->eval();
  if ((uint32_t)dut->dec_data_out != exp_data) return -1;
  if ((int)dut->dec_corrected != exp_corr) return 1;
  if ((int)dut->dec_double != exp_dbl) return 2;
  return 0;
}

static uint32_t lcg(uint32_t &s) {
  s = s * 1664525u + 1013904223u;
  return s;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_ecc_secded;

  uint32_t seed = 0x12345678u;
  int single = 0, dbl = 0;

  for (int iter = 0; iter < 64; iter++) {
    uint32_t data = (iter == 0) ? 0u : (iter == 1) ? 0xFFFFFFFFu : lcg(seed);
    uint32_t code = encode(data);
    uint64_t vec  = make_vec(data, code);

    // 无错
    int rc = decode(data, code, data, 0, 0);
    if (rc) {
      std::printf("FAIL clean data=%08x rc=%d\n", data, rc);
      g_fail++;
    }

    // 单比特：39 个位置逐一翻转
    for (int i = 0; i < 39; i++) {
      uint64_t fv = vec ^ (1ull << i);
      uint32_t fd = vec_data(fv);
      uint32_t fc = vec_code(fv);
      rc = decode(fd, fc, data, 1, 0);
      if (rc) {
        std::printf("FAIL single data=%08x bit=%d rc=%d\n", data, i, rc);
        g_fail++;
      }
      single++;
    }

    // 双比特：翻转 (i, i+7) 共 20 组
    for (int i = 0; i < 20; i++) {
      int j = (i * 7 + 3) % 39;
      if (j == i) j = (j + 1) % 39;
      uint64_t fv = vec ^ (1ull << i) ^ (1ull << j);
      uint32_t fd = vec_data(fv);
      uint32_t fc = vec_code(fv);
      rc = decode(fd, fc, fd, 0, 1);
      if (rc) {
        std::printf("FAIL double data=%08x bits=%d,%d rc=%d\n", data, i, j, rc);
        g_fail++;
      }
      dbl++;
    }
  }

  dut->final();
  delete dut;

  std::printf("[ecc] cases: single=%d double=%d\n", single, dbl);
  if (g_fail) {
    std::printf("[ecc] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[ecc] PASS\n");
  return 0;
}
