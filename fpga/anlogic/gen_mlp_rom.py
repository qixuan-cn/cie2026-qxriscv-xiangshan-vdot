#!/usr/bin/env python3
"""生成 Phase C 的 MLP 权重/输入 ROM（fpga/anlogic/mlp_rom.v）与期望输出。

小模型：2 层 MLP（int8）
    x[64]  --W1[16][64]-->  acc[16] --(>>7, ReLU, clamp127)-->  h[16] --W2[8][16]--> y[8]

数值契约与 vdotlang 的 gemv_i8 一致：int8×int8 精确整数累加（int32）。
h 的量化：h_i = clamp(acc_i >> 7, 0, 127)（算术右移 7 位 + ReLU + 截到 int8）。

ROM 布局（128-bit 字，7-bit 地址）：
    0..3    x（4 字 × 16 字节）
    4..67   W1（行主序：行 i 的字 k 在 4 + i*4 + k）
    68..75  W2（行 j 在 68 + j；低 8 字节 = k=0，高 8 字节 = k=1）
    76      expected y[0..3]（4 × 32-bit）
    77      expected y[4..7]

用法： python3 fpga/anlogic/gen_mlp_rom.py
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

K = 64          # 输入维度
H = 16          # 隐藏维度
N = 8           # 输出维度
SHIFT = 7       # 隐藏层右移位数


def pack16(vals):
    """把 16 个 int8 打包成一个 128-bit 整数（lane0 在最低字节）。"""
    v = 0
    for i, b in enumerate(vals):
        v |= (int(b) & 0xFF) << (8 * i)
    return v


def pack4x32(vals):
    v = 0
    for i, x in enumerate(vals):
        v |= (int(x) & 0xFFFFFFFF) << (32 * i)
    return v


def build():
    rng = np.random.default_rng(20261223)
    x = rng.integers(-128, 128, K, dtype=np.int8)
    w1 = rng.integers(-128, 128, (H, K), dtype=np.int8)
    w2 = rng.integers(-128, 128, (N, H), dtype=np.int8)

    acc1 = w1.astype(np.int32) @ x.astype(np.int32)          # [H]
    h = np.clip(acc1 >> SHIFT, 0, 127).astype(np.int8)       # 算术右移 + ReLU + clamp
    y = w2.astype(np.int32) @ h.astype(np.int32)             # [N]

    words = [0] * 78
    for i in range(4):
        words[i] = pack16(x[i * 16:(i + 1) * 16])
    for i in range(H):
        for k in range(4):
            words[4 + i * 4 + k] = pack16(w1[i][k * 16:(k + 1) * 16])
    for j in range(N):
        words[68 + j] = pack16(w2[j])          # 一行 16 个 int8 = 1 个字
    words[76] = pack4x32(y[0:4])
    words[77] = pack4x32(y[4:8])
    return x, w1, w2, h, y, words


def main():
    x, w1, w2, h, y, words = build()
    out = os.path.join(HERE, "mlp_rom.v")
    lines = []
    lines.append("// 由 gen_mlp_rom.py 生成，请勿手改（黄金模型 numpy int32）")
    lines.append("`default_nettype none")
    lines.append("")
    lines.append("module mlp_rom (")
    lines.append("    input  wire [6:0]   addr,")
    lines.append("    output reg  [127:0] data")
    lines.append(");")
    lines.append("  always @(*) begin")
    lines.append("    case (addr)")
    for i, w in enumerate(words):
        lines.append(f"      7'd{i}: data = 128'h{w:032x};")
    lines.append("      default: data = 128'd0;")
    lines.append("    endcase")
    lines.append("  end")
    lines.append("endmodule")
    lines.append("`default_nettype wire")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {out}  ({len(words)} words)")
    print("h[16] =", " ".join(str(int(v)) for v in h))
    print("y[8]  =", " ".join(str(int(v)) for v in y))
    print("y hex =", " ".join(f"{int(v) & 0xFFFFFFFF:08x}" for v in y))


if __name__ == "__main__":
    main()
