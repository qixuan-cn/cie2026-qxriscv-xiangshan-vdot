# vdot 算子库（lib/）

> 目标：让应用**不用碰指令编码**就能用上 `vdot` —— 直接调 `vdot_gemv_i8()` 这样的函数。
> 全部纯 C，裸机可用（无 libc、无 malloc）。

---

## 1. 提供的算子

| 函数 | 说明 | 内部用到的指令 |
|---|---|---|
| `vdot_dot8(a, b)` | 8 个 int8 点积 | `vdot.vv` ×1 |
| `vdot_dot(a, b, n)` | 任意长度点积（尾部标量补齐） | `vdot.vv` ×⌊n/8⌋ |
| `vdot_gemv_i8(mat, vec, out, M, K)` | 矩阵-向量乘 | `vdot.vv` |
| `vdot_pack_b(B, Bt, N, K)` | 把 B 转置打包成 vdot 友好的布局 | — |
| `vdot_gemm_i8(A, Bt, out, M, N, K)` | 矩阵-矩阵乘（Bt 为转置） | `vdot.vv` |
| `vdot_quant_i8(x, q, n, scale)` | 对称量化 | — |
| `vdot_dequant_i8(q, x, n, scale)` | 反量化 | — |
| `vdot_gemv_ternary(wpacked, act, out, M, K)` | 三值权重 GEMV（BitNet） | `vtdot.vv` |
| `vdot_pack_i4(src, dst, n)` | int8 → INT4 nibble 打包（偶数元素在低 nibble） | — |
| `vdot_dot_i4(a, b, n)` | INT4 点积（n 向上补齐到 16） | `vdot4x2.vv` |
| `vdot_gemv_i4(wpacked, xpacked, out, M, K)` | INT4 GEMV | `vdot4x2.vv` |
| `vdot_gemm_i4(A, Bt, out, M, N, K)` | INT4 GEMM（Bt 转置） | `vdot4x2.vv` |
| `vdot_gemm_ternary(wpacked, act, out, M, N, K)` | 三值权重 GEMM（act 为 M×K） | `vtdot.vv` |

---

## 2. 用法

```c
#include "vdot_lib.h"

/* GEMV: out[4] = mat[4][32] * vec[32] */
vdot_gemv_i8(mat, vec, out, 4, 32);

/* GEMM: out[4][4] = A[4][32] * B[32][4] */
vdot_pack_b(B, Bt, 4, 32);      /* Bt 需要 4*32 字节空间 */
vdot_gemm_i8(A, Bt, out, 4, 4, 32);
```

---

## 3. 自检

```bash
bash lib/build.sh
.tools/nemu/build/riscv64-nemu-interpreter -b lib/build/test_vdot_lib.bin
```

预期输出（2026-12-15 实测，50 项 OK）：

```
[1] vdot_dot8
  OK   dot8
[2] vdot_dot (K=32)
  OK   dot32  (x4)
[3] GEMV
  OK   gemv   (x4)
[4] GEMM (Bt 打包)
  OK   gemm   (x16)
[5] 量化往返
  OK   quant roundtrip
[6] 三值 GEMV
  OK   ternary gemv (x4)
[7] INT4 GEMV
  OK   int4 gemv (x4)
[8] 三值 GEMM
  OK   ternary gemm (x16)
RESULT: PASS
```

---

## 4. 基准测试

`bench/bench_vdot.c` 用 `rdcycle` 对比标量基线与 vdot 路径（GEMV，K=128、4 行、16 次；含 INT8 / INT4 / 三值三模式）：

```bash
# 在 emu 上跑（UART 基址需改成 0x40600004）
```

---

## 5. 已知限制

| 限制 | 说明 |
|---|---|
| 多条 vdot 背靠背 | **已修复（2026-12-15）**：`VDotUnit` 源操作数改为随 `pipeReg` 流水，`chain=4` 三模式 16 用例全 PASS；库 API 与手写汇编都无需插读回 |
| `K` 非 8 倍数 | 尾部用标量补齐，正确但略慢 |
| 累加器宽度 | 单条结果 ≤ ±131072，库内用 `int64_t` 累加，长 K 安全 |
| 三值权重布局 | 每 16 元素 4 字节码，码序与 `vtdot.vv` 的 vs2 位段一致 |
| 无 malloc | 所有工作区由调用方提供 |

---

## 6. 基准实测（NEMU，指令数口径）

`bench/bench_vdot.c`，参数 `K=128 / ROWS=4 / REPS=16`：

| 内核 | 总计数（十六进制） | 总计数 | 比值 |
|---|---|---|---|
| INT8 标量基线 `scalar_gemv` | 0x5424 | 21,540 | — |
| INT8 vdot `vdot_gemv_i8` | 0x30e2 | 12,514 | **1.72×** |
| INT4 标量基线 `scalar_gemv_i4` | 0x5424 | 21,540 | — |
| INT4 vdot `vdot_gemv_i4` | 0x25e2 | 9,698 | **2.22×** |
| 三值 标量基线 `scalar_gemv_ternary` | 0x1e3b2 | 123,826 | — |
| 三值 vdot `vdot_gemv_ternary` | 0x2062 | 8,290 | **14.94×** |

> **口径警告**：NEMU 不建模周期，这里的 `rdcycle` 实际反映**指令数**，
> 只能说明「vdot 路径执行的指令更少」，**不能**当作周期加速比。
> 周期精确的加速比需在香山 emu 上测（P4 阶段，复用 `tests/phase2/xs_emu/vdot_perf.S` 的四内核框架）。

> 注：同一程序在 emu 上需约 40 分钟（33K 指令），因此本阶段只在 NEMU 上取数；
> 若要在 emu 上跑，建议把 `REPS` 降到 2–4。