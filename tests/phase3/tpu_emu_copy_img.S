/* T3a 描述符级探针（镜像内嵌描述符版）
 *   描述符与源数据都在镜像 .data 里（加载时即在内存中，不经过 CPU store）：
 *     - 避开 emu 里「CPU store 还在 L1D、设备 DMA 读不到」的问题
 *   程序只做：写 DQ_HEAD/CTRL -> 读 STATUS -> 比对 DST 与源 -> 打印
 */
#define UART_THR 0x40600004
#define TPU_BASE 0x40003000
#define DST      0x80003000

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      t0, TPU_BASE
    li      t2, UART_THR

    /* 门铃 */
    la      t1, desc
    sw      t1, 0x14(t0)       /* DQ_HEAD */
    li      t1, 1
    sw      t1, 0x8(t0)        /* CTRL.RUN */
    fence                       /* 等 MMIO 写与后续访存有序 */

    /* 读 STATUS / ICOUNT */
    lw      s1, 0xC(t0)
    lw      s2, 0x24(t0)

    /* 比对 DST 与 src（8 个 64 位字） */
    li      s4, DST
    la      s0, src
    li      s5, 0
    li      t3, 8
cmp:
    ld      t1, 0(s0)
    ld      t4, 0(s4)
    beq     t1, t4, cmp_ok
    addi    s5, s5, 1
cmp_ok:
    addi    s0, s0, 8
    addi    s4, s4, 8
    addi    t3, t3, -1
    bnez    t3, cmp

    /* 打印 PASS/FAIL + STATUS + ICOUNT */
    beqz    s5, pass
    li      t4, 70
    sb      t4, 0(t2)
    li      t4, 65
    sb      t4, 0(t2)
    li      t4, 73
    sb      t4, 0(t2)
    li      t4, 76
    sb      t4, 0(t2)
    j       pr
pass:
    li      t4, 80
    sb      t4, 0(t2)
    li      t4, 65
    sb      t4, 0(t2)
    li      t4, 83
    sb      t4, 0(t2)
    li      t4, 83
    sb      t4, 0(t2)
pr:
    li      t4, 32
    sb      t4, 0(t2)
    mv      t1, s1
    jal     ra, print_hex
    mv      t1, s2
    jal     ra, print_hex
    li      t4, 10
    sb      t4, 0(t2)

    li      a0, 0
    .word   0x0005006b
9:  j       9b

print_hex:
    li      t3, 8
2:  srli    t4, t1, 28
    andi    t4, t4, 15
    li      t5, 10
    blt     t4, t5, 3f
    addi    t4, t4, 55
    j       4f
3:  addi    t4, t4, 48
4:  sb      t4, 0(t2)
    slli    t1, t1, 4
    addi    t3, t3, -1
    bnez    t3, 2b
    li      t4, 32
    sb      t4, 0(t2)
    ret

    .section .data
    .align 6
desc:
    .word 2                    /* op = COPY */
    .word 1                    /* m */
    .word 1                    /* n */
    .word 64                   /* k */
    .word src                  /* a = 源地址（链接时解析） */
    .word 0                    /* b */
    .word DST                  /* c = 目的地址 */
    .word 64                   /* lda */
    .word 64                   /* ldb */
    .word 64                   /* ldc */
    .word 0, 0, 0, 0, 0, 0

    .align 6
src:
    .quad 0x1111111111111111
    .quad 0x2222222222222222
    .quad 0x3333333333333333
    .quad 0x4444444444444444
    .quad 0x5555555555555555
    .quad 0x6666666666666666
    .quad 0x7777777777777777
    .quad 0x8888888888888888
