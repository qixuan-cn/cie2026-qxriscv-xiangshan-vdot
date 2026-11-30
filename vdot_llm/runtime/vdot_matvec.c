// 裸机 vdot 矩阵-向量内核：从固定 JOB 地址读取 int8 权重与输入，
// 用 VVDOT 指令计算 int32 点积，经 UART 以十六进制输出。
// 镜像布局：代码从 0x80000000 开始，job 数据由宿主脚本放在 0x80010000。
#include <stdint.h>

#define UART_BASE   0x310B0000u
#define JOB_BASE    0x80010000u

struct job {
    uint32_t m;
    uint32_t k;
    uint32_t w_off;
    uint32_t x_off;
    uint32_t y_off;
    uint32_t reserved;
};

extern int32_t vdot8(const int8_t *w, const int8_t *x);

static void uart_putc(char c) {
    *(volatile uint8_t *)UART_BASE = (uint8_t)c;
}

static void uart_puts(const char *s) {
    while (*s) uart_putc(*s++);
}

static void uart_hex32(uint32_t v) {
    static const char hex[] = "0123456789abcdef";
    for (int i = 28; i >= 0; i -= 4)
        uart_putc(hex[(v >> i) & 0xF]);
}

int kmain(void) {
    const struct job *j = (const struct job *)JOB_BASE;
    const int8_t *w = (const int8_t *)(uintptr_t)(JOB_BASE + j->w_off);
    const int8_t *x = (const int8_t *)(uintptr_t)(JOB_BASE + j->x_off);
    int32_t *y = (int32_t *)(uintptr_t)(JOB_BASE + j->y_off);

    for (uint32_t r = 0; r < j->m; r++) {
        int32_t acc = 0;
        const int8_t *wr = w + (uint64_t)r * j->k;
        for (uint32_t kk = 0; kk < j->k; kk += 8)
            acc += vdot8(wr + kk, x + kk);
        y[r] = acc;
        uart_hex32((uint32_t)acc);
        uart_putc('\n');
    }
    uart_puts("VDOT_DONE\n");
    return 0;
}
