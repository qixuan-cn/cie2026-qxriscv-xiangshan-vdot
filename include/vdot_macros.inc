/*
 * vdot_macros.inc - vdot 指令族的 GNU as 宏定义（无需修改 binutils）
 *
 * 用法：
 *   .include "vdot_macros.inc"
 *   VDOT_VV      v3,  v1, v2     # vdot.vv     vd=3,  vs1=1,  vs2=2
 *   VDOT4X2_VV   v12, v4, v5     # vdot4x2.vv
 *   VTDOT_VV     v13, v10, v11   # vtdot.vv
 *
 * 寄存器参数必须是数字字面量（0..31），例如 `VDOT_VV 3, 1, 2`。
 * 若写成 `v3` 形式，gas 无法在 .word 表达式里求值。
 *
 * 编码（OP-V 0x57, funct3=000, vm=1）：
 *   [31:26] funct6  [25] vm=1  [24:20] vs2  [19:15] vs1  [11:7] vd
 */

.macro VDOT_VV vd, vs1, vs2
  .word ((0x3F << 26) | (1 << 25) | (((\vs2) & 0x1F) << 20) | (((\vs1) & 0x1F) << 15) | (((\vd) & 0x1F) << 7) | 0x57)
.endm

.macro VDOT4X2_VV vd, vs1, vs2
  .word ((0x3E << 26) | (1 << 25) | (((\vs2) & 0x1F) << 20) | (((\vs1) & 0x1F) << 15) | (((\vd) & 0x1F) << 7) | 0x57)
.endm

.macro VTDOT_VV vd, vs1, vs2
  .word ((0x3D << 26) | (1 << 25) | (((\vs2) & 0x1F) << 20) | (((\vs1) & 0x1F) << 15) | (((\vd) & 0x1F) << 7) | 0x57)
.endm

/* 便于 objdump 阅读：给这三条指令一个伪助记符注释约定 */
/* objdump 会显示 .word 0x..., 对照表见 docs/toolchain.md */
