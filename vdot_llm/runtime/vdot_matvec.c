// 裸机 vdot 矩阵-向量内核：从固定 JOB 地址读取量化权重与 int8 激活，
// 用 vdot 家族指令计算 int32 点积，经 UART 以十六进制输出。
// 镜像布局：代码从 0x80000000 开始，job 数据由宿主脚本放在 0x80010000。
//
// job.mode 选择指令与权重打包格式：
//   0  vdot.vv      INT8  每行 k 字节
//   1  vdot4x2.vv   INT4  每行 k/2 字节（每字节 2 个 nibble）
//   2  vtdot.vv     三值  每行 k/4 字节（每字节 4 个 2-bit 码）
#include <stdint.h>

#define UART_BASE   0x310B0000u
#define JOB_BASE    0x80010000u

struct job {
    uint32_t m;
    uint32_t k;
    uint32_t w_off;
    uint32_t x_off;
    uint32_t y_off;
    uint32_t mode;
};

extern int32_t vdot8(const int8_t *w, const int8_t *x);
extern int32_t vdot8x4(const int8_t *w, const int8_t *x);
extern int64_t vdot4x2(const int8_t *w, const int8_t *x);
extern int32_t vdot4x2x4(const int8_t *w, const int8_t *x);
extern int64_t vtdot(const int8_t *x, const uint8_t *code);
extern int32_t vtdotx4(const int8_t *x, const uint8_t *code);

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

// mode 0：权重 int8，K=8/组，4 组展开。
static int32_t dot_i8(const int8_t *w, const int8_t *x, uint32_t k) {
    int32_t acc = 0;
    uint32_t kk = 0;
    for (; kk + 32 <= k; kk += 32)
        acc += vdot8x4(w + kk, x + kk);
    for (; kk < k; kk += 8)
        acc += vdot8(w + kk, x + kk);
    return acc;
}

// mode 1：vdot4x2.vv 的两个源操作数都按 4-bit nibble 解释。
// 为得到 W4A8，宿主把 int8 激活无损拆成 xh/xl 两个 4-bit 流（a = 16*ah + al），
// 权重 nibble 打包一次、被两个流复用：acc = 16*dot(w,ah) + dot(w,al)。
static int32_t dot_i4(const int8_t *wp, const int8_t *xh, const int8_t *xl, uint32_t k) {
    int32_t acc = 0;
    uint32_t kk = 0;
    for (; kk + 64 <= k; kk += 64) {
        int32_t sh = vdot4x2x4(wp + kk / 2, xh + kk / 2);
        int32_t sl = vdot4x2x4(wp + kk / 2, xl + kk / 2);
        acc += (sh << 4) + sl;
    }
    for (; kk < k; kk += 16) {
        int64_t vh = vdot4x2(wp + kk / 2, xh + kk / 2);
        int64_t vl = vdot4x2(wp + kk / 2, xl + kk / 2);
        int32_t sh = (int32_t)vh + (int32_t)(vh >> 32);
        int32_t sl = (int32_t)vl + (int32_t)(vl >> 32);
        acc += (sh << 4) + sl;
    }
    return acc;
}

// mode 2：三值码打包，K=16/组，4 组展开。
static int32_t dot_t2(const int8_t *x, const uint8_t *cp, uint32_t k) {
    int32_t acc = 0;
    uint32_t kk = 0;
    for (; kk + 64 <= k; kk += 64)
        acc += vtdotx4(x + kk, cp + kk / 4);
    for (; kk < k; kk += 16) {
        int64_t v = vtdot(x + kk, cp + kk / 4);
        acc += (int32_t)v + (int32_t)(v >> 32);
    }
    return acc;
}

int kmain(void) {
    const struct job *j = (const struct job *)JOB_BASE;
    const int8_t *w = (const int8_t *)(uintptr_t)(JOB_BASE + j->w_off);
    const int8_t *x = (const int8_t *)(uintptr_t)(JOB_BASE + j->x_off);
    int32_t *y = (int32_t *)(uintptr_t)(JOB_BASE + j->y_off);

    // 每行字节数取决于打包格式
    uint32_t rbytes = j->k;
    if (j->mode == 1) rbytes = j->k / 2;
    else if (j->mode == 2) rbytes = j->k / 4;

    for (uint32_t r = 0; r < j->m; r++) {
        const int8_t *wr = (const int8_t *)((const uint8_t *)w + (uint64_t)r * rbytes);
        int32_t acc;
        if (j->mode == 0)      acc = dot_i8(wr, x, j->k);
        else if (j->mode == 1) acc = dot_i4(wr, x, (const int8_t *)x + j->k / 2, j->k);
        else                   acc = dot_t2(x, (const uint8_t *)wr, j->k);
        y[r] = acc;
        uart_hex32((uint32_t)acc);
        uart_putc('\n');
    }
    uart_puts("VDOT_DONE\n");
    return 0;
}
