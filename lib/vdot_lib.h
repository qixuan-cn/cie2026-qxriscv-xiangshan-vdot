#ifndef VDOT_LIB_H
#define VDOT_LIB_H

/*
 * vdot_lib.h - 基于 vdot 指令族的算子库（GEMV / GEMM / QUANT / TERNARY）
 *
 * 设计约定：
 *   - int8 通路：vdot.vv，每次 8 个 MAC，结果 20-bit 有符号（±524288）
 *   - int4 通路：vdot4x2.vv，每次 16 个 MAC，双结果各 12-bit
 *   - 三值通路：vtdot.vv，每次 16 个 MAC，双结果各 12-bit
 *   - 库内部按「分组累加 + 溢出保护」处理：每累加 VDOT_ACC_SAFE 次就折回 int32
 *
 * 所有函数都是裸机可用的纯 C（无 libc 依赖）。
 */

#include <stdint.h>
#include <stddef.h>

/* 单次 vdot 结果的绝对值上限：8 * 128 * 128 = 131072；留足余量后取 2^20 */
#define VDOT_ACC_SAFE 4096

/* ---------------- 基础算子 ---------------- */

/* 8 个 int8 的点积（一条 vdot.vv）。a/b 至少可读 16 字节，只用前 8 个。 */
int32_t vdot_dot8(const int8_t *a, const int8_t *b);

/* 长度 n 的 int8 点积，n 自动向上补齐到 8 的倍数（补 0）。 */
int32_t vdot_dot(const int8_t *a, const int8_t *b, int n);

/* ---------------- 矩阵算子 ---------------- */

/* GEMV: out[m] = sum_k mat[m*K + k] * vec[k]，mat 行优先。 */
void vdot_gemv_i8(const int8_t *mat, const int8_t *vec, int32_t *out,
                  int M, int K);

/* GEMM: out[m*N + n] = sum_k A[m*K + k] * Bt[n*K + k]。
 * Bt 是 B 的转置（N x K，行优先），这样每个输出列在内存里连续，
 * 可以直接喂给 vdot；调用方需自行转置或用 vdot_pack_b() 生成。 */
void vdot_gemm_i8(const int8_t *A, const int8_t *Bt, int32_t *out,
                  int M, int N, int K);

/* 把 B(K x N 行优先) 转置打包成 Bt(N x K)，供 vdot_gemm_i8 使用。
 * Bt 需要 N*K 字节空间。 */
void vdot_pack_b(const int8_t *B, int8_t *Bt, int N, int K);

/* ---------------- 量化 ---------------- */

/* 对称量化：q = clamp(round(x / scale), -127, 127) */
void vdot_quant_i8(const float *x, int8_t *q, int n, float scale);

/* 反量化：x = q * scale */
void vdot_dequant_i8(const int8_t *q, float *x, int n, float scale);

/* ---------------- 三值（BitNet） ---------------- */

/* 三值 GEMV：权重按 2 bit/元素打包（每字节 4 个），
 * 码 00/11 -> 0、01 -> +act、10 -> -act（与 vtdot.vv 语义一致）。
 * out[m] = sum_k ternary(W[m*K + k]) * act[k]，K 自动补齐到 16 的倍数。 */
void vdot_gemv_ternary(const uint8_t *wpacked, const int8_t *act,
                       int32_t *out, int M, int K);

/* ---------------- INT4（vdot4x2.vv） ---------------- */

/* 把 n 个 int8 值（必须在 [-8,7]）打包成 int4 nibble：偶数元素在低 nibble。 */
void vdot_pack_i4(const int8_t *src, uint8_t *dst, int n);

/* 打包 int4 点积：n 个元素（n 向上补齐到 16），a/b 各 n/2 字节。
 * 每条 vdot4x2.vv 处理 16 个 nibble（8 字节），r0+r1 求和。 */
int32_t vdot_dot_i4(const uint8_t *a, const uint8_t *b, int n);

/* INT4 GEMV: out[m] = sum_k i4(w[m*K+k]) * i4(x[k])
 * w: M 行，每行 K 个 nibble（K/2 字节）；x: K 个 nibble。 */
void vdot_gemv_i4(const uint8_t *wpacked, const uint8_t *xpacked,
                  int32_t *out, int M, int K);

/* INT4 GEMM: out[m*N+n] = sum_k i4(A[m*K+k]) * i4(Bt[n*K+k])
 * A: M 行、每行 K nibble；Bt: N 行、每行 K nibble（B 的转置）。 */
void vdot_gemm_i4(const uint8_t *A, const uint8_t *Bt, int32_t *out,
                  int M, int N, int K);

/* 三值 GEMM: out[m*N+n] = sum_k ternary(W[n,k]) * act[m,k]
 * wpacked: N 行打包权重（每行 K 个 2-bit 码，K/4 字节）；act: M x K int8。 */
void vdot_gemm_ternary(const uint8_t *wpacked, const int8_t *act,
                       int32_t *out, int M, int N, int K);

#endif /* VDOT_LIB_H */