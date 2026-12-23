#=============================================================================
# vdot_core_prog.S —— Phase B 测试程序（RV32I 子集 + 真 vdot 指令）
#
#   1. vle8.v 把 x[16]、w[16] 从 ROM 数据区读进 v1/v2
#   2. vdot.vv / vdot4x2.vv / vtdot.vv 各算一次 → v3/v4/v5
#   3. vse8.v 存到 RAM(0x1000/0x1010/0x1020)，lw 取低字
#   4. 经 UART(0x10000000) 打印 3 个 8 位 hex + 空格 + 换行 + "OK" + 换行
#   5. 写 0x10000004 halt
#
# 汇编：patched binutils（.tools/src/binutils-gdb-gh/build/gas/as-new -march=rv32iv）
#=============================================================================
    .text
    .globl _start
_start:
    la    x1, xdata
    vle8.v v1, (x1)
    addi  x1, x1, 16
    vle8.v v2, (x1)

    vdot.vv    v3, v1, v2
    vdot4x2.vv v4, v1, v2
    vtdot.vv   v5, v1, v2

    li    x2, 0x1000
    vse8.v v3, (x2)
    lw    x3, 0(x2)
    jal   x10, print_hex

    li    x2, 0x1010
    vse8.v v4, (x2)
    lw    x3, 0(x2)
    jal   x10, print_hex

    li    x2, 0x1020
    vse8.v v5, (x2)
    lw    x3, 0(x2)
    jal   x10, print_hex

    li    x7, 0x10000000
    li    x8, 10
    sb    x8, 0(x7)
    li    x8, 79
    sb    x8, 0(x7)
    li    x8, 75
    sb    x8, 0(x7)
    li    x8, 10
    sb    x8, 0(x7)

    li    x2, 0x10000004
    sw    x0, 0(x2)
1:  jal   x0, 1b

# x3 = value → 打印 8 个 hex + 空格
print_hex:
    li    x6, 8
    li    x7, 0x10000000
2:  srli  x8, x3, 28
    andi  x8, x8, 15
    li    x9, 10
    blt   x8, x9, 3f
    addi  x8, x8, 55
    jal   x0, 4f
3:  addi  x8, x8, 48
4:  sb    x8, 0(x7)
    slli  x3, x3, 4
    addi  x6, x6, -1
    bne   x6, x0, 2b
    li    x8, 32
    sb    x8, 0(x7)
    jalr  x0, x10, 0

    .align 4
xdata:
    .byte 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16
wdata:
    .byte 16,15,14,13,12,11,10,9,8,7,6,5,4,3,2,1
