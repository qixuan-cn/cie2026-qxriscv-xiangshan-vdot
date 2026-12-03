    .text

#=============================================================================
# vdot 家族指令封装（SEW=8 / LMUL=1 / vm=1，VLEN=128）
#
# 指令编码（opcode 0x57 / funct3 000 / vm=1）：
#   funct6 111111  vdot.vv      INT8，K=8，单结果
#   funct6 111110  vdot4x2.vv   INT4 打包，K=16，双结果（r0|r1<<32）
#   funct6 111101  vtdot.vv     三值，K=16，双结果（r0|r1<<32）
#
# 注意：RVV 的向量装载没有立即数偏移（vle8.v v1, 8(a0) 非法），
# 且 vdot 只消费源寄存器的低 VLEN 位；所以 4 组展开用 addi 逐组推进地址，
# 每组单独 vle8.v 到独立寄存器，而不是用 LMUL=4 一次装载（那会把第 2 组
# 数据放到 vN+1，vdot 看不到）。
#=============================================================================

#---------------------------------------------------------------------------
# int32_t vdot8(const int8_t *w, const int8_t *x)
#---------------------------------------------------------------------------
    .globl vdot8
    .type vdot8, @function
vdot8:
    li      t0, 8
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFE2081D7              # vdot.vv v3, v1, v2
    li      t0, 1
    vsetvli t1, t0, e32, m1
    vmv.x.s a0, v3
    ret
    .size vdot8, .-vdot8

#---------------------------------------------------------------------------
# int32_t vdot8x4(const int8_t *w, const int8_t *x)
#   4 组（K=32）：w/x 各 32 字节，逐组 8 字节装载到 v1..v4 / v5..v8，
#   结果 v9..v12 求和后返回。
#---------------------------------------------------------------------------
    .globl vdot8x4
    .type vdot8x4, @function
vdot8x4:
    li      t0, 8
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    addi    t2, a0, 8
    vle8.v  v2, (t2)
    addi    t2, a0, 16
    vle8.v  v3, (t2)
    addi    t2, a0, 24
    vle8.v  v4, (t2)
    vle8.v  v5, (a1)
    addi    t2, a1, 8
    vle8.v  v6, (t2)
    addi    t2, a1, 16
    vle8.v  v7, (t2)
    addi    t2, a1, 24
    vle8.v  v8, (t2)
    .word   0xFE5084D7              # vdot.vv v9,  v1, v5
    .word   0xFE610557              # vdot.vv v10, v2, v6
    .word   0xFE7185D7              # vdot.vv v11, v3, v7
    .word   0xFE820657              # vdot.vv v12, v4, v8
    # 每个结果只在 element0，向量相加后再一次性读回，省掉 4 次 vmv + 3 次标量 add
    li      t0, 4
    vsetvli t1, t0, e32, m1
    vadd.vv v9, v9, v10
    vadd.vv v9, v9, v11
    vadd.vv v9, v9, v12
    vmv.x.s a0, v9
    ret
    .size vdot8x4, .-vdot8x4

#---------------------------------------------------------------------------
# int64_t vdot4x2(const int8_t *w, const int8_t *x)
#   w/x 各 8 字节 = 16 个 nibble；返回 r0 | (r1 << 32)。
#---------------------------------------------------------------------------
    .globl vdot4x2
    .type vdot4x2, @function
vdot4x2:
    li      t0, 8
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7              # vdot4x2.vv v3, v1, v2
    li      t0, 1
    vsetvli t1, t0, e64, m1
    vmv.x.s a0, v3
    ret
    .size vdot4x2, .-vdot4x2

#---------------------------------------------------------------------------
# int32_t vdot4x2x4(const int8_t *w, const int8_t *x)
#   4 组（K=64）：w/x 各 32 字节（nibble 打包），逐组 8 字节装载。
#   返回 4 组 (r0+r1) 之和。
#---------------------------------------------------------------------------
    .globl vdot4x2x4
    .type vdot4x2x4, @function
vdot4x2x4:
    li      t0, 8
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    addi    t2, a0, 8
    vle8.v  v2, (t2)
    addi    t2, a0, 16
    vle8.v  v3, (t2)
    addi    t2, a0, 24
    vle8.v  v4, (t2)
    vle8.v  v5, (a1)
    addi    t2, a1, 8
    vle8.v  v6, (t2)
    addi    t2, a1, 16
    vle8.v  v7, (t2)
    addi    t2, a1, 24
    vle8.v  v8, (t2)
    .word   0xFA5084D7              # vdot4x2.vv v9,  v1, v5
    .word   0xFA610557              # vdot4x2.vv v10, v2, v6
    .word   0xFA7185D7              # vdot4x2.vv v11, v3, v7
    .word   0xFA820657              # vdot4x2.vv v12, v4, v8
    # e32 下 element0 = r0、element1 = r1；先按元素相加，再读两个元素
    li      t0, 4
    vsetvli t1, t0, e32, m1
    vadd.vv v9, v9, v10
    vadd.vv v9, v9, v11
    vadd.vv v9, v9, v12
    vmv.x.s t2, v9
    vslidedown.vi v10, v9, 1
    vmv.x.s t3, v10
    addw    a0, t2, t3
    ret
    .size vdot4x2x4, .-vdot4x2x4

#---------------------------------------------------------------------------
# int64_t vtdot(const int8_t *x16, const uint8_t *code4)
#   x16: 16 个 int8 激活；code4: 4 字节 = 16 个 2-bit 三值码。
#---------------------------------------------------------------------------
    .globl vtdot
    .type vtdot, @function
vtdot:
    li      t0, 16
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    li      t0, 4
    vsetvli t1, t0, e8, m1
    vle8.v  v2, (a1)
    .word   0xF62081D7              # vtdot.vv v3, v1, v2
    li      t0, 1
    vsetvli t1, t0, e64, m1
    vmv.x.s a0, v3
    ret
    .size vtdot, .-vtdot

#---------------------------------------------------------------------------
# int32_t vtdotx4(const int8_t *x, const uint8_t *code)
#   4 组（K=64）：x 64 字节按 16 字节逐组装入 v1..v4；
#   码 16 字节按 4 字节逐组装入 v5..v8。
#---------------------------------------------------------------------------
    .globl vtdotx4
    .type vtdotx4, @function
vtdotx4:
    li      t0, 16
    vsetvli t1, t0, e8, m1
    vle8.v  v1, (a0)
    addi    t2, a0, 16
    vle8.v  v2, (t2)
    addi    t2, a0, 32
    vle8.v  v3, (t2)
    addi    t2, a0, 48
    vle8.v  v4, (t2)
    li      t0, 4
    vsetvli t1, t0, e8, m1
    vle8.v  v5, (a1)
    addi    t2, a1, 4
    vle8.v  v6, (t2)
    addi    t2, a1, 8
    vle8.v  v7, (t2)
    addi    t2, a1, 12
    vle8.v  v8, (t2)
    .word   0xF65084D7              # vtdot.vv v9,  v1, v5
    .word   0xF6610557              # vtdot.vv v10, v2, v6
    .word   0xF67185D7              # vtdot.vv v11, v3, v7
    .word   0xF6820657              # vtdot.vv v12, v4, v8
    li      t0, 4
    vsetvli t1, t0, e32, m1
    vadd.vv v9, v9, v10
    vadd.vv v9, v9, v11
    vadd.vv v9, v9, v12
    vmv.x.s t2, v9
    vslidedown.vi v10, v9, 1
    vmv.x.s t3, v10
    addw    a0, t2, t3
    ret
    .size vtdotx4, .-vtdotx4
