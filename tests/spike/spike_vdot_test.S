/* spike_vdot_test.S - 在 spike 上验证 vdot 三指令（tohost 退出约定）
 *   vdot.vv     v3,  v1, v2   -> v3[31:0] = 0x78
 *   vdot4x2.vv  v12, v4, v5   -> r0=r1=0x10（全 1 × 全 2，各 8 lane）
 *   vtdot.vv    v13, v10, v11 -> 见文末说明
 * 期望：退出码 0
 */
    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      t0, 0x2200
    csrrs   x0, mstatus, t0

    /* vdot.vv: v1=1..8, v2=8..1 -> 0x78 */
    la      a0, k_a
    la      a1, k_b
    vsetvli t1, x0, e8, m1, tu, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    vdot.vv v3, v1, v2
    vsetvli t2, x0, e32, m1
    vmv.x.s t0, v3
    li      t1, 0x78
    bne     t0, t1, 9f

    /* vdot4x2.vv: v4=全 1 字节, v5=全 2 字节 -> r0=r1=0x10 */
    la      a0, k_c
    la      a1, k_d
    vsetvli t1, x0, e8, m1, tu, ma
    vle8.v  v4, (a0)
    vle8.v  v5, (a1)
    vdot4x2.vv v12, v4, v5
    vsetvli t2, x0, e32, m1
    vmv.x.s t0, v12
    li      t1, 8
    bne     t0, t1, 9f
    vsetvli t2, x0, e32, m1
    vslidedown.vi v12, v12, 1
    vmv.x.s t0, v12
    bne     t0, t1, 9f

    /* vtdot.vv: v10=全 1 int8, v11 码全 01(+a) -> r0=r1=8 */
    la      a0, k_c
    la      a1, k_t
    vsetvli t1, x0, e8, m1, tu, ma
    vle8.v  v10, (a0)
    vle8.v  v11, (a1)
    vtdot.vv v13, v10, v11
    vsetvli t2, x0, e32, m1
    vmv.x.s t0, v13
    li      t1, 8
    bne     t0, t1, 9f
    vsetvli t2, x0, e32, m1
    vslidedown.vi v13, v13, 1
    vmv.x.s t0, v13
    bne     t0, t1, 9f

    /* 成功：tohost=1 (exit code 0) */
    la      t0, tohost
    li      t1, 1
    sd      t1, 0(t0)
    j       8f
9:  /* 失败：tohost=3 (exit code 1) */
    la      t0, tohost
    li      t1, 3
    sd      t1, 0(t0)
8:  j       8b

    .section .data
    .balign 16
k_a: .byte 1,2,3,4,5,6,7,8, 0,0,0,0,0,0,0,0
    .balign 16
k_b: .byte 8,7,6,5,4,3,2,1, 0,0,0,0,0,0,0,0
    .balign 16
k_c: .byte 1,1,1,1,1,1,1,1, 1,1,1,1,1,1,1,1
    .balign 16
k_d: .byte 2,2,2,2,2,2,2,2, 2,2,2,2,2,2,2,2
    .balign 16
k_t: .byte 0x55,0x55,0x55,0x55, 0,0,0,0, 0,0,0,0, 0,0,0,0

    .section .tohost,"aw",@progbits
    .align 6
    .globl tohost
tohost: .dword 0
    .align 6
    .globl fromhost
fromhost: .dword 0
