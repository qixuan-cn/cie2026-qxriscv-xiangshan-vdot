/*
 * bench_vdot.c - vdot vs 标量基线（rdcycle 计时，裸机）
 *
 * 每个内核跑固定次数，打印总周期与每次周期数。
 * 说明：GEMV 内层每次只用 1 条 vdot，不存在多条在飞的写回冲突。
 */
#include "vdot_lib.h"
#include <riscv_vector.h>

#ifndef UART_BASE
#define UART_BASE 0x310b0000u
#endif
#define UART ((volatile unsigned char *)UART_BASE)

static void putc_(char c) { *UART = (unsigned char)c; }
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void putu(uint64_t v) {
  static const char tab[] = "0123456789abcdef";
  for (int i = 60; i >= 0; i -= 4) putc_(tab[(v >> i) & 0xF]);
}

static inline uint64_t rdcycle(void) {
  uint64_t c;
  __asm__ volatile("rdcycle %0" : "=r"(c));
  return c;
}

#define K       128
#define REPS    16
#define ROWS    4

static int8_t  A[ROWS * K];
static int8_t  V[K];
static int32_t OUT[ROWS];

static uint32_t rng = 999u;
static int32_t rnd(void) { rng = rng * 1103515245u + 12345u; return (int32_t)((rng >> 16) & 0x7F) - 64; }

/* 标量基线：逐元素乘加 */
static int32_t scalar_gemv(const int8_t *m, const int8_t *v, int32_t *o, int M, int k) {
  int32_t s = 0;
  for (int r = 0; r < M; r++) {
    int32_t acc = 0;
    for (int i = 0; i < k; i++) acc += (int32_t)m[r * k + i] * (int32_t)v[i];
    o[r] = acc; s += acc;
  }
  return s;
}

int kmain(void) {
  for (int i = 0; i < ROWS * K; i++) A[i] = (int8_t)rnd();
  for (int i = 0; i < K; i++)       V[i] = (int8_t)rnd();

  volatile int32_t sink = 0;
  uint64_t t0, t1;

  /* 预热 */
  sink += scalar_gemv(A, V, OUT, ROWS, K);
  sink += vdot_dot(A, V, K);

  t0 = rdcycle();
  for (int i = 0; i < REPS; i++) sink += scalar_gemv(A, V, OUT, ROWS, K);
  t1 = rdcycle();
  uint64_t c_scalar = t1 - t0;

  t0 = rdcycle();
  for (int i = 0; i < REPS; i++) { vdot_gemv_i8(A, V, OUT, ROWS, K); sink += OUT[0]; }
  t1 = rdcycle();
  uint64_t c_vdot = t1 - t0;

  puts_("scalar cycles  = "); putu(c_scalar); puts_("\n");
  puts_("vdot   cycles  = "); putu(c_vdot);   puts_("\n");
  puts_("per-call scalar= "); putu(c_scalar / REPS); puts_("\n");
  puts_("per-call vdot  = "); putu(c_vdot / REPS);   puts_("\n");
  puts_("speedup x100   = "); putu((c_scalar * 100) / (c_vdot ? c_vdot : 1)); puts_("\n");
  puts_("sink="); putu((uint64_t)(sink & 0xFFFF)); puts_("\n");
  return 0;
}
