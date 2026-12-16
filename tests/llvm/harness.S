/* harness.S - 调 llc 生成的 run()（内部用 LLVM intrinsic 选出的 vdot.vv），检查 buf_r */
    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      t0, 0x2200
    csrrs   x0, mstatus, t0
    /* 本 intrinsic 不带 vl 操作数：需调用者先把 vtype 设为 e8/m1 */
    vsetvli t0, x0, e8, m1, tu, ma
    call    run
    la      a0, buf_r
    lw      t0, 0(a0)
    li      t1, 0x78
    bne     t0, t1, 9f
    lw      t0, 4(a0)
    bnez    t0, 9f
    lw      t0, 8(a0)
    bnez    t0, 9f
    lw      t0, 12(a0)
    bnez    t0, 9f
    la      t0, tohost
    li      t1, 1
    sd      t1, 0(t0)
8:  j       8b
9:  la      t0, tohost
    li      t1, 3
    sd      t1, 0(t0)
7:  j       7b

    .section .tohost,"aw",@progbits
    .align 6
    .globl tohost
tohost: .dword 0
    .align 6
    .globl fromhost
fromhost: .dword 0
