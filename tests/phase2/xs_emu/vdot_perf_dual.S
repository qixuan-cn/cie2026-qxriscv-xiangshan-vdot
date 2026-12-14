/*
 * vdot_perf_dual.S - INT4/三值 单指令 per-iteration 成本测量
 *
 * 与 vdot_perf.S 同构：循环体只放一条指令，配合 perf_empty 相减得到每次迭代成本。
 *   PERF_MODE=4 -> vdot4x2.vv (0xFA2081D7)，16 MAC/指令
 *   PERF_MODE=5 -> vtdot.vv   (0xF62081D7)，16 MAC/指令
 *
 * 期望结果：
 *   vdot4x2: v1=1..8 v2=8..1 -> r0=60, r1=60, 高位 0
 *   vtdot  : v1=全 1  v2=全 0x55（码全为 01=+a）-> r0=8, r1=8, 高位 0
 */
#ifndef PERF_MODE
#define PERF_MODE 4
#endif
#ifndef PERF_NITER
#define PERF_NITER 2000
#endif
#ifndef UART_THR
#define UART_THR 0x40600004
#endif

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      t0, 0x2200
    csrrs   x0, mstatus, t0
    li      t2, UART_THR
    la      a0, k_a
    la      a1, k_b
    vsetvli t1, x0, e8, m1, tu, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    li      s0, PERF_NITER
loop:
#if PERF_MODE == 4
    .word   0xFA2081D7              /* vdot4x2.vv v3, v1, v2 */
#elif PERF_MODE == 5
    .word   0xF62081D7              /* vtdot.vv v3, v1, v2 */
#endif
    addi    s0, s0, -1
    bnez    s0, loop

    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, tu, ma
    vse8.v  v3, (a2)

    li      s4, 0
    lw      a0, 0(a2)
    li      a3, EXPECT_LO
    bne     a0, a3, 3f
    lw      a0, 4(a2)
    li      a3, EXPECT_HI
    bne     a0, a3, 3f
    lwu     t4, 8(a2)
    bnez    t4, 3f
    lwu     t4, 12(a2)
    bnez    t4, 3f
    la      a0, ok_str
    jal     ra, puts
    j       4f
3:  addi    s4, s4, 1
    la      a0, bad_str
    jal     ra, puts
4:  mv      a0, s4
    .word   0x0005006b              /* nemu_trap: trap code = 失败数 */
9:  j       9b

puts:
1:  lbu     t4, 0(a0)
    beqz    t4, 2f
    sb      t4, 0(t2)
    addi    a0, a0, 1
    j       1b
2:  ret

    .section .data
    .balign 16
dst:
    .word   0, 0, 0, 0
    .balign 16
#if PERF_MODE == 4
k_a:
    .byte   1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0
    .balign 16
k_b:
    .byte   8, 7, 6, 5, 4, 3, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0
#else
k_a:
    .byte   1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
    .balign 16
k_b:
    .byte   0x55, 0x55, 0x55, 0x55, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
#endif

    .section .rodata
ok_str:
    .asciz  "PERF result=OK\n"
bad_str:
    .asciz  "PERF result=BAD\n"
