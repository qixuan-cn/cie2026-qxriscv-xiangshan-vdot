#ifndef RISCV_VDOT_H
#define RISCV_VDOT_H

/*
 * riscv_vdot.h - vdot 指令族 C intrinsic（零依赖，无需修改 binutils/LLVM）
 *
 * 三条指令（OP-V 0x57, funct3=000, vm=1）：
 *   vdot.vv      funct6=111111  INT8 x INT8，8 MAC，单结果
 *   vdot4x2.vv   funct6=111110  INT4 打包，16 MAC，双结果 r0/r1
 *   vtdot.vv     funct6=111101  三值（BitNet），16 MAC，双结果 r0/r1
 *
 * 约束：SEW=8、LMUL=1、vm=1、vstart=0；其他配置触发非法指令。
 *
 * 用法：
 *   #include <riscv_vdot.h>
 *   size_t vl = __riscv_vsetvl_e8m1(16);
 *   vint8m1_t a = __riscv_vle8_v_i8m1(pa, vl);
 *   vint8m1_t b = __riscv_vle8_v_i8m1(pb, vl);
 *   vint32m1_t r = __riscv_vdot_vv_i8m1(a, b);
 *   int32_t sum = __riscv_vmv_x_s_i32m1_i32(r);
 *
 * 实现说明：用固定向量寄存器 v1/v2/v3 + 常量机器码。
 * 编译器会把操作数搬到 v1/v2（若已在则零开销），结果读 v3。
 * 这比等上游合并 binutils 补丁更实用——今天就能用。
 */

#include <stdint.h>
#include <riscv_vector.h>

/* ---------------- 编码常量 ---------------- */

#define VDOT_OPCODE   0x57u
#define VDOT_FUNCT3   0x0u
#define VDOT_VM       0x1u

#define VDOT_F6_INT8     0x3Fu  /* 111111 */
#define VDOT_F6_INT4X2   0x3Eu  /* 111110 */
#define VDOT_F6_TERNARY  0x3Du  /* 111101 */

/* 通用编码器：vd/vs1/vs2 必须是编译期常量（0..31） */
#define VDOT_ENC(f6, vd, vs1, vs2)                                   \
  ((((uint32_t)(f6)) << 26) | ((uint32_t)VDOT_VM << 25) |            \
   (((uint32_t)(vs2) & 0x1Fu) << 20) |                               \
   (((uint32_t)(vs1) & 0x1Fu) << 15) |                               \
   (((uint32_t)VDOT_FUNCT3) << 12) |                                 \
   (((uint32_t)(vd) & 0x1Fu) << 7) | (uint32_t)VDOT_OPCODE)

/* ---------------- 固定寄存器 intrinsic（推荐） ---------------- */

/* vdot.vv: 8 x int8 点积，结果在 vd[31:0] */
static inline vint32m1_t __riscv_vdot_vv_i8m1(vint8m1_t vs1, vint8m1_t vs2) {
  register vint8m1_t  r1 asm("v1") = vs1;
  register vint8m1_t  r2 asm("v2") = vs2;
  register vint32m1_t r3 asm("v3");
  __asm__ volatile(".word 0xFE2081D7" : "=vr"(r3) : "vr"(r1), "vr"(r2));
  return r3;
}

/* vdot4x2.vv: 16 x int4 点积，vd[31:0]=r0, vd[63:32]=r1 */
static inline vint32m1_t __riscv_vdot4x2_vv_i8m1(vint8m1_t vs1, vint8m1_t vs2) {
  register vint8m1_t  r1 asm("v1") = vs1;
  register vint8m1_t  r2 asm("v2") = vs2;
  register vint32m1_t r3 asm("v3");
  __asm__ volatile(".word 0xFA2081D7" : "=vr"(r3) : "vr"(r1), "vr"(r2));
  return r3;
}

/* vtdot.vv: 三值 x int8，vd[31:0]=r0, vd[63:32]=r1 */
static inline vint32m1_t __riscv_vtdot_vv_i8m1(vint8m1_t vs1, vint8m1_t vs2) {
  register vint8m1_t  r1 asm("v1") = vs1;
  register vint8m1_t  r2 asm("v2") = vs2;
  register vint32m1_t r3 asm("v3");
  __asm__ volatile(".word 0xF62081D7" : "=vr"(r3) : "vr"(r1), "vr"(r2));
  return r3;
}

/* ---------------- 结果读取辅助 ---------------- */

/* 单结果模式（vdot.vv）：取 vd[31:0] */
static inline int32_t vdot_result_lo(vint32m1_t v) {
  return __riscv_vmv_x_s_i32m1_i32(v);
}

/* 双结果模式（vdot4x2/vtdot）：取 vd[63:32]（元素 1） */
static inline int32_t vdot_result_hi(vint32m1_t v) {
  return __riscv_vmv_x_s_i32m1_i32(__riscv_vslidedown_vx_i32m1(v, 1, 2));
}

#endif /* RISCV_VDOT_H */
