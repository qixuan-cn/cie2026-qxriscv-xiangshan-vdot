    .section .text.start, "ax", @progbits
    .globl _start
_start:
    la      sp, _stack_top
    li      t0, 0x200           # mstatus.VS = Initial，否则向量指令非法
    csrs    mstatus, t0
    call    kmain
1:
    .word   0x0000006b          # nemu_trap(a0)
    j       1b
