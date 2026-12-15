/*
 * vdot_lib.c - vdot 指令族算子库实现（裸机可用，无 libc 依赖）
 */
#include "vdot_lib.h"
#include <riscv_vector.h>
#include "riscv_vdot.h"

/* 一次性设定 vl，之后复用。注意：库里假定调用方不改变 vl。 */
static inline size_t vl16(void) { return __riscv_vsetvl_e8m1(16); }

int32_t vdot_dot8(const int8_t *a, const int8_t *b) {
  size_t vl = vl16();
  vint8m1_t va = __riscv_vle8_v_i8m1(a, vl);
  vint8m1_t vb = __riscv_vle8_v_i8m1(b, vl);
  return vdot_result_lo(__riscv_vdot_vv_i8m1(va, vb));
}

int32_t vdot_dot(const int8_t *a, const int8_t *b, int n) {
  size_t vl = vl16();
  int64_t acc = 0;
  int i = 0;
  for (; i + 8 <= n; i += 8) {
    vint8m1_t va = __riscv_vle8_v_i8m1(a + i, vl);
    vint8m1_t vb = __riscv_vle8_v_i8m1(b + i, vl);
    acc += vdot_result_lo(__riscv_vdot_vv_i8m1(va, vb));
  }
  /* 尾部不足 8 个：标量补齐 */
  for (; i < n; i++) acc += (int32_t)a[i] * (int32_t)b[i];
  return (int32_t)acc;
}

void vdot_gemv_i8(const int8_t *mat, const int8_t *vec, int32_t *out,
                  int M, int K) {
  for (int m = 0; m < M; m++)
    out[m] = vdot_dot(mat + (size_t)m * K, vec, K);
}

void vdot_pack_b(const int8_t *B, int8_t *Bt, int N, int K) {
  for (int n = 0; n < N; n++)
    for (int k = 0; k < K; k++)
      Bt[(size_t)n * K + k] = B[(size_t)k * N + n];
}

void vdot_gemm_i8(const int8_t *A, const int8_t *Bt, int32_t *out,
                  int M, int N, int K) {
  for (int m = 0; m < M; m++) {
    const int8_t *arow = A + (size_t)m * K;
    for (int n = 0; n < N; n++)
      out[(size_t)m * N + n] = vdot_dot(arow, Bt + (size_t)n * K, K);
  }
}

void vdot_quant_i8(const float *x, int8_t *q, int n, float scale) {
  float inv = 1.0f / scale;
  for (int i = 0; i < n; i++) {
    float v = x[i] * inv;
    int t = (int)(v < 0.0f ? v - 0.5f : v + 0.5f);   /* 四舍五入 */
    if (t > 127) t = 127;
    if (t < -127) t = -127;
    q[i] = (int8_t)t;
  }
}

void vdot_dequant_i8(const int8_t *q, float *x, int n, float scale) {
  for (int i = 0; i < n; i++) x[i] = (float)q[i] * scale;
}

/* 三值 GEMV：每 16 个元素一条 vtdot。
 * 权重按 2 bit/元素连续打包：元素 i 的码在 bit[2i+1:2i]，
 * 正好等于 vtdot 从 vs2 读 lane i 的位段，因此低 4 字节可直接加载。 */
void vdot_gemv_ternary(const uint8_t *wpacked, const int8_t *act,
                       int32_t *out, int M, int K) {
  size_t vl = vl16();
  int kg = (K + 15) / 16;            /* 16 元素一组 */
  for (int m = 0; m < M; m++) {
    const uint8_t *wp = wpacked + (size_t)m * kg * 4;  /* 每组 4 字节码 */
    int64_t acc = 0;
    for (int g = 0; g < kg; g++) {
      vint8m1_t vcodes = __riscv_vle8_v_i8m1(wp + (size_t)g * 4, vl);
      vint8m1_t vact   = __riscv_vle8_v_i8m1(act + (size_t)g * 16, vl);
      vint32m1_t r = __riscv_vtdot_vv_i8m1(vact, vcodes);
      acc += vdot_result_lo(r) + vdot_result_hi(r);
    }
    out[m] = (int32_t)acc;
  }
}
/* ---------------- INT4（vdot4x2） ---------------- */

/* 4-bit 二补码 -> 有符号整数（-8..7） */
static inline int sext4(uint8_t n) {
  n &= 0xF;
  return (n & 8) ? (int)n - 16 : (int)n;
}

void vdot_pack_i4(const int8_t *src, uint8_t *dst, int n) {
  for (int i = 0; i < n; i += 2) {
    uint8_t lo = (uint8_t)(src[i] & 0xF);
    uint8_t hi = (i + 1 < n) ? (uint8_t)(src[i + 1] & 0xF) : 0;
    dst[i >> 1] = (uint8_t)(lo | (hi << 4));
  }
}

int32_t vdot_dot_i4(const uint8_t *a, const uint8_t *b, int n) {
  size_t vl = __riscv_vsetvl_e8m1(8);   /* 16 nibble = 8 字节 */
  int64_t acc = 0;
  int i = 0;
  for (; i + 16 <= n; i += 16) {
    vint8m1_t va = __riscv_vle8_v_i8m1((const int8_t *)(a + (i >> 1)), vl);
    vint8m1_t vb = __riscv_vle8_v_i8m1((const int8_t *)(b + (i >> 1)), vl);
    vint32m1_t r = __riscv_vdot4x2_vv_i8m1(va, vb);
    acc += vdot_result_lo(r) + vdot_result_hi(r);
  }
  for (; i < n; i++) {
    int av = sext4((uint8_t)(a[i >> 1] >> ((i & 1) * 4)));
    int bv = sext4((uint8_t)(b[i >> 1] >> ((i & 1) * 4)));
    acc += av * bv;
  }
  return (int32_t)acc;
}

void vdot_gemv_i4(const uint8_t *wpacked, const uint8_t *xpacked,
                  int32_t *out, int M, int K) {
  int kb = ((K + 15) / 16) * 8;          /* 每行按 16 nibble 对齐后的字节数 */
  for (int m = 0; m < M; m++)
    out[m] = vdot_dot_i4(wpacked + (size_t)m * kb, xpacked, K);
}

void vdot_gemm_i4(const uint8_t *A, const uint8_t *Bt, int32_t *out,
                  int M, int N, int K) {
  int kb = ((K + 15) / 16) * 8;
  for (int m = 0; m < M; m++)
    for (int n = 0; n < N; n++)
      out[(size_t)m * N + n] = vdot_dot_i4(A + (size_t)m * kb,
                                           Bt + (size_t)n * kb, K);
}

/* ---------------- 三值 GEMM ---------------- */

void vdot_gemm_ternary(const uint8_t *wpacked, const int8_t *act,
                       int32_t *out, int M, int N, int K) {
  size_t vl = vl16();
  int kg = (K + 15) / 16;
  size_t wstride = (size_t)kg * 4;
  for (int m = 0; m < M; m++) {
    const int8_t *arow = act + (size_t)m * K;
    for (int n = 0; n < N; n++) {
      const uint8_t *wp = wpacked + (size_t)n * wstride;
      int64_t acc = 0;
      for (int g = 0; g < kg; g++) {
        vint8m1_t vcodes = __riscv_vle8_v_i8m1((const int8_t *)(wp + (size_t)g * 4), vl);
        vint8m1_t vact   = __riscv_vle8_v_i8m1(arow + (size_t)g * 16, vl);
        vint32m1_t r = __riscv_vtdot_vv_i8m1(vact, vcodes);
        acc += vdot_result_lo(r) + vdot_result_hi(r);
      }
      out[(size_t)m * N + n] = (int32_t)acc;
    }
  }
}
