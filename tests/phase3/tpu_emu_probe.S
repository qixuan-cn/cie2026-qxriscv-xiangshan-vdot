/* T3a 探针：在香山 emu 中访问 TPU 设备（MMIO 0x4000_3000）
 *   1) 读 CS_ID(0x000)   -> 期望 0x52545650 ("RVTP")
 *   2) 读 CS_CAPS(0x040) -> 期望 0x00000027 (int8|int4|tern|RELU)
 *   3) 写 CS_DQ_BASE(0x010)=0x1234 再读回 -> 期望 0x1234
 *   全部经 UART(0x4060_0004) 打印 hex
 * 结束：a0=0 + nemu_trap(0x0005006b) -> GOOD TRAP
 */
#define UART_THR 0x40600004
#define TPU_BASE 0x40003000

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      t0, TPU_BASE
    li      t2, UART_THR

    /* "TPU " */
    li      t4, 84
    sb      t4, 0(t2)
    li      t4, 80
    sb      t4, 0(t2)
    li      t4, 85
    sb      t4, 0(t2)
    li      t4, 32
    sb      t4, 0(t2)

    /* CS_ID */
    lw      t1, 0(t0)
    jal     ra, print_hex

    /* CS_CAPS */
    lw      t1, 0x040(t0)
    jal     ra, print_hex

    /* DQ_BASE 写/读回 */
    li      t3, 0x1234
    sw      t3, 0x010(t0)
    lw      t1, 0x010(t0)
    jal     ra, print_hex

    /* 换行 */
    li      t4, 10
    sb      t4, 0(t2)

    li      a0, 0
    .word   0x0005006b           /* nemu_trap: GOOD TRAP */
9:  j       9b

/* t1 = value；打印 8 位 hex + 空格；t2 = UART */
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
