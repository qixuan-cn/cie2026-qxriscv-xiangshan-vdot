/*
 * vdot_demo.c - 用 riscv_vdot.h 的 intrinsic 计算点积并打印结果
 *
 * 编译：见 build.sh；运行：NEMU 或香山 emu
 * 期望：vdot=00000078 (120)，三值 vtdot=00000002
 */
#include <stdint.h>
#include <riscv_vector.h>
#include "riscv_vdot.h"

#ifndef UART_BASE
#define UART_BASE 0x310b0000u   /* NEMU UART16550；emu 用 0x40600004 */
#endif

#define UART ((volatile unsigned char *)UART_BASE)

static void putc_(char c) { *UART = (unsigned char)c; }
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void puthex(uint32_t v) {
  static const char tab[] = "0123456789abcdef";
  for (int i = 28; i >= 0; i -= 4) putc_(tab[(v >> i) & 0xF]);
}

static const int8_t A[16] = {1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0};
static const int8_t B[16] = {8, 7, 6, 5, 4, 3, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0};
/* 三值：vs1 激活 = 1，vs2 码 = 01(+a) x8 -> 和 = 8；再 8 个 00 -> 0 */
static const int8_t T[16] = {1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0};
static const int8_t C[16] = {0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55,
                             0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00};

int kmain(void) {
  size_t vl = __riscv_vsetvl_e8m1(16);
  int fails = 0;

  vint8m1_t va = __riscv_vle8_v_i8m1(A, vl);
  vint8m1_t vb = __riscv_vle8_v_i8m1(B, vl);
  vint32m1_t r = __riscv_vdot_vv_i8m1(va, vb);
  uint32_t got = (uint32_t)vdot_result_lo(r);
  puts_("vdot     = "); puthex(got); puts_(" (expect 00000078)\n");
  if (got != 120u) fails++;

  vint8m1_t vt = __riscv_vle8_v_i8m1(T, vl);
  vint8m1_t vc = __riscv_vle8_v_i8m1(C, vl);
  vint32m1_t rt = __riscv_vtdot_vv_i8m1(vt, vc);
  uint32_t gt = (uint32_t)vdot_result_lo(rt);
  puts_("vtdot    = "); puthex(gt); puts_(" (expect 00000008)\n");
  if (gt != 8u) fails++;

  puts_(fails ? "RESULT: FAIL\n" : "RESULT: PASS\n");
  return fails;
}
