/*
 * test_vdot_lib.c - 算子库自检（裸机，打印 PASS/FAIL，返回失败数作为 trap code）
 */
#include "vdot_lib.h"
#include <riscv_vector.h>

#ifndef UART_BASE
#define UART_BASE 0x310b0000u
#endif
#define UART ((volatile unsigned char *)UART_BASE)

static void putc_(char c) { *UART = (unsigned char)c; }
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void putint(int32_t v) {
  static const char tab[] = "0123456789abcdef";
  if (v < 0) { putc_('-'); v = -v; }
  for (int i = 28; i >= 0; i -= 4) putc_(tab[(v >> i) & 0xF]);
}

static int fails = 0;
static void check(const char *name, int32_t got, int32_t want) {
  puts_(got == want ? "  OK   " : "  FAIL ");
  puts_(name);
  if (got != want) {
    puts_("  got="); putint(got); puts_(" want="); putint(want);
    fails++;
  }
  puts_("\n");
}

/* 标量参考实现 */
static int32_t ref_dot(const int8_t *a, const int8_t *b, int n) {
  int32_t s = 0;
  for (int i = 0; i < n; i++) s += (int32_t)a[i] * (int32_t)b[i];
  return s;
}

#define MAXK 64
static int8_t  A[4 * MAXK];
static int8_t  V[MAXK];
static int8_t  Bm[4 * MAXK];
static int8_t  Bt[4 * MAXK];
static int32_t OUT[16];
static float   FX[MAXK];
static int8_t  QX[MAXK];
static float   DX[MAXK];
static uint8_t WP[4 * (MAXK / 4)];
static int8_t  ACT[MAXK];

static uint8_t I4W[4 * (MAXK / 2)];   /* INT4 权重（每行 K/2 字节） */
static uint8_t I4X[MAXK / 2];
static int8_t  I4Q[4 * MAXK];        /* INT4 未打包参考 */
static int8_t  I4V[MAXK];
static uint8_t TGW[4 * (MAXK / 4)];
static int8_t  ACTG[4 * MAXK];      /* 三值 GEMM 的 M x K 激活 */

static uint32_t rng = 12345u;
static int32_t rnd(void) { rng = rng * 1103515245u + 12345u; return (int32_t)((rng >> 16) & 0x7F) - 64; }

int kmain(void) {
  const int M = 4, N = 4, K = 32;

  for (int i = 0; i < M * K; i++) A[i] = (int8_t)rnd();
  for (int i = 0; i < K; i++)     V[i] = (int8_t)rnd();
  for (int i = 0; i < K * N; i++) Bm[i] = (int8_t)rnd();

  puts_("[1] vdot_dot8\n");
  check("dot8", vdot_dot8(A, V), ref_dot(A, V, 8));

  puts_("[2] vdot_dot (K=32)\n");
  for (int m = 0; m < M; m++)
    check("dot32", vdot_dot(A + m * K, V, K), ref_dot(A + m * K, V, K));

  puts_("[3] GEMV\n");
  vdot_gemv_i8(A, V, OUT, M, K);
  for (int m = 0; m < M; m++)
    check("gemv", OUT[m], ref_dot(A + m * K, V, K));

  puts_("[4] GEMM (Bt 打包)\n");
  vdot_pack_b(Bm, Bt, N, K);
  vdot_gemm_i8(A, Bt, OUT, M, N, K);
  for (int m = 0; m < M; m++)
    for (int n = 0; n < N; n++) {
      int32_t want = 0;
      for (int k = 0; k < K; k++) want += (int32_t)A[m * K + k] * (int32_t)Bm[k * N + n];
      check("gemm", OUT[m * N + n], want);
    }

  puts_("[5] 量化往返\n");
  for (int i = 0; i < K; i++) FX[i] = (float)(i - 16) * 0.25f;
  vdot_quant_i8(FX, QX, K, 0.25f);
  vdot_dequant_i8(QX, DX, K, 0.25f);
  {
    int bad = 0;
    for (int i = 0; i < K; i++) {
      float d = DX[i] - FX[i];
      if (d < 0) d = -d;
      if (d > 0.13f) bad++;
    }
    check("quant roundtrip", bad, 0);
  }

  puts_("[6] 三值 GEMV\n");
  /* 权重：每 16 个元素 4 字节码；这里 K=32 -> 每组 4 字节，2 组 */
  for (int m = 0; m < M; m++) {
    for (int g = 0; g < K / 16; g++) {
      uint32_t codes = 0;
      for (int e = 0; e < 16; e++) {
        int code = (int)(rng >> 8) & 3;   /* 0..3 -> 00/01/10/11 */
        codes |= (uint32_t)code << (2 * e);
      }
      uint8_t *dst = WP + (size_t)m * (K / 16) * 4 + g * 4;
      dst[0] = (uint8_t)(codes);       dst[1] = (uint8_t)(codes >> 8);
      dst[2] = (uint8_t)(codes >> 16); dst[3] = (uint8_t)(codes >> 24);
    }
  }
  for (int i = 0; i < K; i++) ACT[i] = (int8_t)rnd();
  vdot_gemv_ternary(WP, ACT, OUT, M, K);
  for (int m = 0; m < M; m++) {
    int32_t want = 0;
    for (int k = 0; k < K; k++) {
      int g = k / 16, e = k % 16;
      const uint8_t *p = WP + (size_t)m * (K / 16) * 4 + g * 4;
      uint32_t codes = (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
                       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
      int code = (codes >> (2 * e)) & 3;
      int a = ACT[k];
      if (code == 1) want += a;
      else if (code == 2) want -= a;
    }
    check("ternary gemv", OUT[m], want);
  }


  puts_("[7] INT4 GEMV\n");
  for (int i = 0; i < M * K; i++) I4Q[i] = (int8_t)(rnd() / 8);   /* -8..7 */
  for (int i = 0; i < K; i++)     I4V[i] = (int8_t)(rnd() / 8);
  for (int m = 0; m < M; m++)
    vdot_pack_i4(I4Q + m * K, I4W + m * (K / 2), K);
  vdot_pack_i4(I4V, I4X, K);
  vdot_gemv_i4(I4W, I4X, OUT, M, K);
  for (int m = 0; m < M; m++) {
    int32_t want = 0;
    for (int k = 0; k < K; k++) want += (int32_t)I4Q[m * K + k] * (int32_t)I4V[k];
    check("int4 gemv", OUT[m], want);
  }

  puts_("[8] 三值 GEMM\n");
  for (int n = 0; n < N; n++) {
    for (int g = 0; g < K / 16; g++) {
      uint32_t codes = 0;
      for (int e = 0; e < 16; e++) {
        int code = (int)((rng >> 8) & 3);
        codes |= (uint32_t)code << (2 * e);
      }
      uint8_t *dst = TGW + (size_t)n * (K / 16) * 4 + g * 4;
      dst[0] = (uint8_t)(codes);       dst[1] = (uint8_t)(codes >> 8);
      dst[2] = (uint8_t)(codes >> 16); dst[3] = (uint8_t)(codes >> 24);
    }
  }
  for (int i = 0; i < M * K; i++) ACTG[i] = (int8_t)rnd();
  vdot_gemm_ternary(TGW, ACTG, OUT, M, N, K);
  for (int m = 0; m < M; m++)
    for (int n = 0; n < N; n++) {
      int32_t want = 0;
      for (int k = 0; k < K; k++) {
        int g = k / 16, e = k % 16;
        const uint8_t *p = TGW + (size_t)n * (K / 16) * 4 + g * 4;
        uint32_t codes = (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
                         ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
        int code = (codes >> (2 * e)) & 3;
        int a = ACTG[m * K + k];
        if (code == 1) want += a;
        else if (code == 2) want -= a;
      }
      check("ternary gemm", OUT[m * N + n], want);
    }

  puts_(fails ? "RESULT: FAIL\n" : "RESULT: PASS\n");
  return fails;
}