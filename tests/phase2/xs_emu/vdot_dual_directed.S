/* 阶段二 · 香山昆明湖 V2 emu 定向测试：vdot4x2.vv / vtdot.vv 双结果通路
 *
 * 运行环境：XiangShan SimTop emu（UART Lite THR = 0x40600004）
 *
 * 编码（funct3=000, opcode=0x57, vm=1, vd=v3, vs1=v1, vs2=v2）：
 *   vdot4x2.vv v3, v1, v2   funct6=111110 => 0xFA2081D7
 *   vtdot.vv   v3, v1, v2   funct6=111101 => 0xF62081D7
 *   （vdot.vv   v3, v1, v2   funct6=111111 => 0xFE2081D7，见 vdot_directed.S）
 *
 * 语义：
 *   vdot4x2：vs1/vs2 各 16 个 INT4 半字节，第 n 个 MAC 取
 *            sext4(vs1 nibble n) * sext4(vs2 nibble n)；
 *            r0 = vd[31:0]  = Σ n=0..7，r1 = vd[63:32] = Σ n=8..15；
 *            vd[127:64] = 0。
 *   vtdot  ：vs1 的 16 个 INT8 为激活值 a_i，vs2 低 32 bit 每 2 bit 为权重码
 *            code_i（00/11 -> 0，01 -> +a_i，10 -> -a_i）；
 *            r0 = Σ i=0..7，r1 = Σ i=8..15；vd[127:64] = 0。
 *
 * 每个用例写回整个 128 bit vd，同时校验 r0、r1 与高 64 bit 是否全 0；
 * 失败累加到 s4，最终作为 nemu_trap 的 trap code。
 *
 * 期望值（由 tests/ref_vdot.py 独立算出，不依赖 RTL）：
 *   D0 0x11 x 0x11                 r0=r1=8       (0x00000008)
 *   D1 0x77 x 0x77                 r0=r1=392     (0x00000188)
 *   D2 0x88 x 0x88                 r0=r1=512     (0x00000200)
 *   D3 0x88 x 0x77                 r0=r1=-448    (0xFFFFFE40)
 *   D4 0xF8 x 0x71                 r0=r1=-60     (0xFFFFFFC4)
 *   D5 ramp 1..16 x 16..1          r0=-20 (0xFFFFFFEC), r1=-36 (0xFFFFFFDC)
 *   D6 vl=0：不写回，vd 保持 sentinel
 *   T0 a=1,  code=01 (0x55555555)  r0=r1=8       (0x00000008)
 *   T1 a=1,  code=10 (0xAAAAAAAA)  r0=r1=-8      (0xFFFFFFF8)
 *   T2 a=-128, code=01             r0=r1=-1024   (0xFFFFFC00)
 *   T3 a=-128, code=10             r0=r1=1024    (0x00000400)
 *   T4 a=-128, code=11 (0xFFFFFFFF) r0=r1=0      (0x00000000)
 *   T5 a=1..16, code=0b11100100 每字节 => r0=r1=-2 (0xFFFFFFFE)
 *   T6 vl=0：不写回，vd 保持 sentinel
 */
#ifndef UART_THR
#define UART_THR 0x40600004          /* XiangShan SimTop UART Lite THR */
#endif

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    /* 裸机复位后 mstatus.FS/VS = Off，向量指令非法；先置 Initial */
    li      t0, 0x2200
    csrrs   x0, mstatus, t0

    li      t2, UART_THR
    la      s3, hextab
    li      s4, 0                   /* 失败计数 */

    /* ================= vdot4x2.vv（INT4 双结果） ================= */

    /* ---------------- D0: 0x11 x 0x11 = 8 ---------------- */
    li      s6, '0'
    la      a0, d0_vs1
    la      a1, d0_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7              /* vdot4x2.vv v3, v1, v2 */
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 8
    li      a4, 8
    jal     ra, chk_dual

    /* ---------------- D1: 0x77 x 0x77 = 392 ---------------- */
    li      s6, '1'
    la      a0, d1_vs1
    la      a1, d1_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 392
    li      a4, 392
    jal     ra, chk_dual

    /* ---------------- D2: 0x88 x 0x88 = 512 ---------------- */
    li      s6, '2'
    la      a0, d2_vs1
    la      a1, d2_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 512
    li      a4, 512
    jal     ra, chk_dual

    /* ---------------- D3: 0x88 x 0x77 = -448 ---------------- */
    li      s6, '3'
    la      a0, d3_vs1
    la      a1, d3_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -448                /* 0xFFFFFE40 */
    li      a4, -448
    jal     ra, chk_dual

    /* ---------------- D4: 0xF8 x 0x71 = -60 ---------------- */
    li      s6, '4'
    la      a0, d4_vs1
    la      a1, d4_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -60                 /* 0xFFFFFFC4 */
    li      a4, -60
    jal     ra, chk_dual

    /* ---------------- D5: ramp 1..16 x 16..1，两个结果不同 ---------------- */
    li      s6, '5'
    la      a0, d5_vs1
    la      a1, d5_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xFA2081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -20                 /* 0xFFFFFFEC */
    li      a4, -36                 /* 0xFFFFFFDC */
    jal     ra, chk_dual

    /* ---------------- D6: vl=0 不写回，vd 保持 sentinel ---------------- */
    li      s6, '6'
    la      a0, d0_vs1
    la      a1, d0_vs2
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    la      a0, sentinel
    vle8.v  v3, (a0)
    li      t0, 0
    vsetvli t1, t0, e8, m1, ta, ma   /* vl = 0 */
    .word   0xFA2081D7               /* 应无任何写回 */
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vse8.v  v3, (a2)
    jal     ra, chk_sentinel

    /* ================= vtdot.vv（BitNet 三值双结果） ================= */

    /* ---------------- T0: a=1, code=01 -> +1 x 8 = 8 ---------------- */
    li      s6, 'A'
    la      a0, t0_vs1
    la      a1, t0_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7              /* vtdot.vv v3, v1, v2 */
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 8
    li      a4, 8
    jal     ra, chk_dual

    /* ---------------- T1: a=1, code=10 -> -1 x 8 = -8 ---------------- */
    li      s6, 'B'
    la      a0, t1_vs1
    la      a1, t1_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -8                  /* 0xFFFFFFF8 */
    li      a4, -8
    jal     ra, chk_dual

    /* ---------------- T2: a=-128, code=01 -> -1024 ---------------- */
    li      s6, 'C'
    la      a0, t2_vs1
    la      a1, t2_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -1024               /* 0xFFFFFC00 */
    li      a4, -1024
    jal     ra, chk_dual

    /* ---------------- T3: a=-128, code=10 -> +1024 ---------------- */
    li      s6, 'D'
    la      a0, t3_vs1
    la      a1, t3_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 1024                /* 0x00000400 */
    li      a4, 1024
    jal     ra, chk_dual

    /* ---------------- T4: code=11 全零权重 -> 0 ---------------- */
    li      s6, 'E'
    la      a0, t4_vs1
    la      a1, t4_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, 0
    li      a4, 0
    jal     ra, chk_dual

    /* ---------------- T5: a=1..16, code=0b11100100 -> -2 ---------------- */
    li      s6, 'F'
    la      a0, t5_vs1
    la      a1, t5_vs2
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    .word   0xF62081D7
    vse8.v  v3, (a2)
    lw      a0, 0(a2)
    lw      a1, 4(a2)
    li      a3, -2                  /* 0xFFFFFFFE */
    li      a4, -2
    jal     ra, chk_dual

    /* ---------------- T6: vl=0 不写回，vd 保持 sentinel ---------------- */
    li      s6, 'G'
    la      a0, t0_vs1
    la      a1, t0_vs2
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vle8.v  v1, (a0)
    vle8.v  v2, (a1)
    la      a0, sentinel
    vle8.v  v3, (a0)
    li      t0, 0
    vsetvli t1, t0, e8, m1, ta, ma   /* vl = 0 */
    .word   0xF62081D7               /* 应无任何写回 */
    la      a2, dst
    li      t0, 16
    vsetvli t1, t0, e8, m1, ta, ma
    vse8.v  v3, (a2)
    jal     ra, chk_sentinel

    /* ---------------- 汇总 ---------------- */
    la      a0, summary_str
    jal     ra, puts
    mv      a0, s4
    jal     ra, print_hex
    la      a0, newline_str
    jal     ra, puts

    mv      a0, s4                   /* 0 -> GOOD TRAP */
    .word   0x0005006b
9:
    j       9b

/* ----------------------- 子程序 ----------------------- */

/* chk_dual: a0=r0 实际, a1=r1 实际, a2=&dst, a3=r0 期望, a4=r1 期望, s6=用例字符
 * 检查 r0/r1 均相等，且 dst[8..15]（vd[127:64]）全 0
 */
chk_dual:
    mv      s9, ra
    mv      s5, a0
    mv      s10, a1
    sb      s6, 0(t2)
    li      a0, ' '
    sb      a0, 0(t2)
    mv      a0, s5
    jal     ra, print_hex
    li      a0, '/'
    sb      a0, 0(t2)
    mv      a0, s10
    jal     ra, print_hex
    bne     s5, a3, 1f
    bne     s10, a4, 1f
    lwu     t4, 8(a2)
    bnez    t4, 1f
    lwu     t4, 12(a2)
    bnez    t4, 1f
    la      a0, ok_str
    jal     ra, puts
    j       2f
1:
    addi    s4, s4, 1
    la      a0, bad_str
    jal     ra, puts
2:
    mv      ra, s9
    ret

/* chk_sentinel: a2=&dst，逐字比对 16 字节 sentinel，s6=用例字符 */
chk_sentinel:
    mv      s9, ra
    sb      s6, 0(t2)
    li      a0, ' '
    sb      a0, 0(t2)
    la      a4, sentinel
    lwu     a5, 0(a4)
    lwu     t4, 0(a2)
    bne     t4, a5, 1f
    lwu     a5, 4(a4)
    lwu     t4, 4(a2)
    bne     t4, a5, 1f
    lwu     a5, 8(a4)
    lwu     t4, 8(a2)
    bne     t4, a5, 1f
    lwu     a5, 12(a4)
    lwu     t4, 12(a2)
    bne     t4, a5, 1f
    la      a0, ok_str
    jal     ra, puts
    j       2f
1:
    addi    s4, s4, 1
    la      a0, bad_str
    jal     ra, puts
2:
    mv      ra, s9
    ret

/* print_hex: a0=32 bit 值，输出 8 个十六进制字符（clobber t3/t4/t5/a0） */
print_hex:
    li      t3, 8
1:
    srli    t4, a0, 28
    andi    t4, t4, 0xf
    add     t4, t4, s3
    lbu     t5, 0(t4)
    sb      t5, 0(t2)
    slli    a0, a0, 4
    addi    t3, t3, -1
    bnez    t3, 1b
    ret

/* puts: a0=NUL 结尾字符串（clobber t4/a0） */
puts:
1:
    lbu     t4, 0(a0)
    beqz    t4, 2f
    sb      t4, 0(t2)
    addi    a0, a0, 1
    j       1b
2:
    ret

/* ----------------------- 数据 ----------------------- */
    .section .data
    .balign 16
dst:
    .word   0, 0, 0, 0

    .balign 16
sentinel:
    .word   0xDEADBEEF, 0xCAFEBABE, 0x12345678, 0x9ABCDEF0

    .balign 16
d0_vs1:
    .byte   17, 17, 17, 17, 17, 17, 17, 17
    .byte   17, 17, 17, 17, 17, 17, 17, 17
d0_vs2:
    .byte   17, 17, 17, 17, 17, 17, 17, 17
    .byte   17, 17, 17, 17, 17, 17, 17, 17

    .balign 16
d1_vs1:
    .byte   119, 119, 119, 119, 119, 119, 119, 119
    .byte   119, 119, 119, 119, 119, 119, 119, 119
d1_vs2:
    .byte   119, 119, 119, 119, 119, 119, 119, 119
    .byte   119, 119, 119, 119, 119, 119, 119, 119

    .balign 16
d2_vs1:
    .byte   136, 136, 136, 136, 136, 136, 136, 136
    .byte   136, 136, 136, 136, 136, 136, 136, 136
d2_vs2:
    .byte   136, 136, 136, 136, 136, 136, 136, 136
    .byte   136, 136, 136, 136, 136, 136, 136, 136

    .balign 16
d3_vs1:
    .byte   136, 136, 136, 136, 136, 136, 136, 136
    .byte   136, 136, 136, 136, 136, 136, 136, 136
d3_vs2:
    .byte   119, 119, 119, 119, 119, 119, 119, 119
    .byte   119, 119, 119, 119, 119, 119, 119, 119

    .balign 16
d4_vs1:
    .byte   248, 248, 248, 248, 248, 248, 248, 248
    .byte   248, 248, 248, 248, 248, 248, 248, 248
d4_vs2:
    .byte   113, 113, 113, 113, 113, 113, 113, 113
    .byte   113, 113, 113, 113, 113, 113, 113, 113

    .balign 16
d5_vs1:
    .byte   1, 2, 3, 4, 5, 6, 7, 8
    .byte   9, 10, 11, 12, 13, 14, 15, 16
d5_vs2:
    .byte   16, 15, 14, 13, 12, 11, 10, 9
    .byte   8, 7, 6, 5, 4, 3, 2, 1

    .balign 16
t0_vs1:
    .byte   1, 1, 1, 1, 1, 1, 1, 1
    .byte   1, 1, 1, 1, 1, 1, 1, 1
t0_vs2:
    .byte   85, 85, 85, 85, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .balign 16
t1_vs1:
    .byte   1, 1, 1, 1, 1, 1, 1, 1
    .byte   1, 1, 1, 1, 1, 1, 1, 1
t1_vs2:
    .byte   170, 170, 170, 170, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .balign 16
t2_vs1:
    .byte   128, 128, 128, 128, 128, 128, 128, 128
    .byte   128, 128, 128, 128, 128, 128, 128, 128
t2_vs2:
    .byte   85, 85, 85, 85, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .balign 16
t3_vs1:
    .byte   128, 128, 128, 128, 128, 128, 128, 128
    .byte   128, 128, 128, 128, 128, 128, 128, 128
t3_vs2:
    .byte   170, 170, 170, 170, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .balign 16
t4_vs1:
    .byte   128, 128, 128, 128, 128, 128, 128, 128
    .byte   128, 128, 128, 128, 128, 128, 128, 128
t4_vs2:
    .byte   255, 255, 255, 255, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .balign 16
t5_vs1:
    .byte   1, 2, 3, 4, 5, 6, 7, 8
    .byte   9, 10, 11, 12, 13, 14, 15, 16
t5_vs2:
    .byte   228, 228, 228, 228, 0, 0, 0, 0
    .byte   0, 0, 0, 0, 0, 0, 0, 0

    .section .rodata
    .balign 4
hextab:
    .ascii  "0123456789abcdef"
ok_str:
    .asciz  " OK\n"
bad_str:
    .asciz  " BAD\n"
summary_str:
    .asciz  "DUAL fails="
newline_str:
    .asciz  "\n"
