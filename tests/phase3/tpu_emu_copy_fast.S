/* T3a 描述符级探针（字宽优化版）：emu 里让 TPU 设备跑一条 COPY(D2D) 描述符
 *   1) 0x8000_1000 填 1 行 64B（8 个 64 位字）
 *   2) 0x8000_2000 写 16 字描述符（op=0x02 COPY, m=1, n=1, k=64,
 *      a=0x80001000, c=0x80003000, lda=64, ldb=64, ldc=64）
 *   3) 写 DQ_HEAD / CTRL.RUN=1，轮询 STATUS
 *   4) 比对 DST 与 SRC（8 个 64 位字）→ 打印 PASS/FAIL + ICOUNT + STATUS
 */
#define UART_THR 0x40600004
#define TPU_BASE 0x40003000
#define SRC      0x80001000
#define DESC     0x80002000
#define DST      0x80003000

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    /* 1) 填 64B：8 个 64 位字，值 = 0x1111111111111111 * (i+1) */
    li      s0, SRC
    li      t0, 0
    li      t3, 8
    li      t4, 0x1111111111111111
    li      t1, 0
fill:
    add     t1, t1, t4
    sd      t1, 0(s0)
    addi    s0, s0, 8
    addi    t0, t0, 1
    blt     t0, t3, fill

    /* 2) 描述符 */
    li      t0, DESC
    li      t1, 2
    sw      t1, 0(t0)
    li      t1, 1
    sw      t1, 4(t0)          /* m */
    sw      t1, 8(t0)          /* n */
    li      t1, 64
    sw      t1, 12(t0)         /* k */
    li      t1, SRC
    sw      t1, 16(t0)         /* a */
    sw      zero, 20(t0)       /* b */
    li      t1, DST
    sw      t1, 24(t0)         /* c */
    li      t1, 64
    sw      t1, 28(t0)         /* lda */
    sw      t1, 32(t0)         /* ldb */
    sw      t1, 36(t0)         /* ldc */
    sw      zero, 40(t0)
    sw      zero, 44(t0)
    sw      zero, 48(t0)
    sw      zero, 52(t0)
    sw      zero, 56(t0)
    sw      zero, 60(t0)

    /* 2.5) 把 SRC 与 DESC 刷到内存（TPU DMA 读的是 DRAM，不是 CPU cache） */
    li      a0, SRC
    cbo.flush 0(a0)
    li      a0, DESC
    cbo.flush 0(a0)
    fence
    li      t6, 200
dly:
    addi    t6, t6, -1
    bnez    t6, dly

    /* 3) 门铃 + 轮询 */
    li      t0, TPU_BASE
    li      t1, DESC
    sw      t1, 0x14(t0)
    li      t1, 1
    sw      t1, 0x8(t0)
    /* 不轮询：直接读 STATUS 并打印（调试用） */
    lw      t2, 0xC(t0)
    li      t6, 0

    /* 4) 比对 8 个 64 位字 */
    li      s0, SRC
    li      s4, DST
    li      s5, 0
    li      t3, 8
cmp:
    ld      t1, 0(s0)
    ld      t2, 0(s4)
    beq     t1, t2, cmp_ok
    addi    s5, s5, 1
cmp_ok:
    addi    s0, s0, 8
    addi    s4, s4, 8
    addi    t3, t3, -1
    bnez    t3, cmp

    /* 打印 PASS/FAIL + ICOUNT + STATUS */
    li      t2, UART_THR
    li      t4, 83
    sb      t4, 0(t2)
    li      t4, 84
    sb      t4, 0(t2)
    li      t4, 61
    sb      t4, 0(t2)
    lw      t1, 0xC(t0)
    jal     ra, print_hex
    lw      t1, 0x44(t0)
    jal     ra, print_hex
    li      t5, DESC
    lw      t1, 0(t5)
    jal     ra, print_hex
    lw      t1, 4(t5)
    jal     ra, print_hex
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
    lw      t1, 0x24(t0)
    jal     ra, print_hex
    lw      t1, 0xC(t0)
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
