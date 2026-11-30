    .text
    .globl vdot8
    .type vdot8, @function
# int32_t vdot8(const int8_t *w, const int8_t *x)
# 8 路有符号点积，对应 VVDOT 指令：vd[31:0] = sum(sext8(w[i]) * sext8(x[i]))
vdot8:
    li      t0, 8
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    # vdot.vv v3, v1, v2：opcode 0x57 / funct3=000 / funct6=111111 / vm=1
    # 手工编码，避免汇编器把 0x7f 拆成 funct2 字段
    .word   0xFE2081D7
    vsetvli t1, t0, e32, m1
    vmv.x.s a0, v3
    ret
    .size vdot8, .-vdot8
