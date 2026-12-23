#!/usr/bin/env python3
"""生成安路 FPGA 验证用的测试向量 ROM（fpga/anlogic/vdot_rom.v）。

向量与期望值来自黄金模型 tests/ref_vdot.py，保证与 NEMU / spike / 形式化平台一致。
用法： python3 fpga/anlogic/gen_rom.py
"""
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tests"))
import ref_vdot as R  # noqa: E402

N_VEC = 24


def _bytes_to_int(bs):
    v = 0
    for i, b in enumerate(bs):
        v |= (b & 0xFF) << (8 * i)
    return v


def build_vectors():
    rnd = random.Random(20261222)
    vecs = []          # (vs1_128, vs2_128, mode, exp_vd)

    # ---- mode 0: vdot.vv (INT8)
    pairs = [
        ([1] * 8, [1] * 8),
        ([-128] * 8, [-128] * 8),
        ([127] * 8, [127] * 8),
        ([-128] * 8, [127] * 8),
    ]
    for a, b in pairs:
        vs1 = _bytes_to_int(a)
        vs2 = _bytes_to_int(b)
        vecs.append((vs1, vs2, 0, R.ref_vdot(a, b)))
    for _ in range(4):
        a = [rnd.randint(-128, 127) for _ in range(8)]
        b = [rnd.randint(-128, 127) for _ in range(8)]
        vecs.append((_bytes_to_int(a), _bytes_to_int(b), 0, R.ref_vdot(a, b)))

    # ---- mode 1: vdot4x2.vv (INT4 packed)
    def pack_nibbles(vals):
        v = 0
        for i, x in enumerate(vals):
            v |= (x & 0xF) << (4 * i)
        return v

    int4_cases = [
        ([7] * 16, [7] * 16),
        ([-8] * 16, [-8] * 16),
        ([-8] * 16, [7] * 16),
        ([7] * 16, [-8] * 16),
    ]
    for a, b in int4_cases:
        vs1 = pack_nibbles(a)
        vs2 = pack_nibbles(b)
        vecs.append((vs1, vs2, 1, R.ref_vdot4x2(vs1, vs2)))
    for _ in range(4):
        a = [rnd.randint(-8, 7) for _ in range(16)]
        b = [rnd.randint(-8, 7) for _ in range(16)]
        vs1 = pack_nibbles(a)
        vs2 = pack_nibbles(b)
        vecs.append((vs1, vs2, 1, R.ref_vdot4x2(vs1, vs2)))

    # ---- mode 2: vtdot.vv (ternary)
    def pack_codes(codes):
        v = 0
        for i, c in enumerate(codes):
            v |= (c & 0x3) << (2 * i)
        return v

    tern_cases = [
        ([127] * 16, [1] * 16),          # 全 +1
        ([-128] * 16, [2] * 16),         # 全 -1，且 a=-128 取反 = +128
        ([127] * 16, [0] * 16),          # 全 0
        ([-128] * 16, [3] * 16),         # code=11 也当 0
    ]
    for a, c in tern_cases:
        vs1 = _bytes_to_int(a)
        vs2 = pack_codes(c)
        vecs.append((vs1, vs2, 2, R.ref_vtdot(vs1, vs2)))
    for _ in range(4):
        a = [rnd.randint(-128, 127) for _ in range(16)]
        c = [rnd.randint(0, 3) for _ in range(16)]
        vs1 = _bytes_to_int(a)
        vs2 = pack_codes(c)
        vecs.append((vs1, vs2, 2, R.ref_vtdot(vs1, vs2)))

    assert len(vecs) == N_VEC
    return vecs


def main():
    vecs = build_vectors()
    out = os.path.join(HERE, "vdot_rom.v")
    lines = []
    lines.append("// 由 gen_rom.py 生成，请勿手改（黄金模型 tests/ref_vdot.py）")
    lines.append("`default_nettype none")
    lines.append("")
    lines.append("module vdot_rom (")
    lines.append("    input  wire [4:0]   addr,")
    lines.append("    output reg  [127:0] vs1,")
    lines.append("    output reg  [127:0] vs2,")
    lines.append("    output reg  [1:0]   mode,")
    lines.append("    output reg  [127:0] exp_vd")
    lines.append(");")
    lines.append("  always @(*) begin")
    lines.append("    vs1 = 128'd0; vs2 = 128'd0; mode = 2'd0; exp_vd = 128'd0;")
    lines.append("    case (addr)")
    for i, (vs1, vs2, mode, exp) in enumerate(vecs):
        lines.append(
            f"      5'd{i}: begin vs1 = 128'h{vs1:032x}; vs2 = 128'h{vs2:032x}; "
            f"mode = 2'd{mode}; exp_vd = 128'h{exp:032x}; end")
    lines.append("      default: ;")
    lines.append("    endcase")
    lines.append("  end")
    lines.append("endmodule")
    lines.append("`default_nettype wire")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"wrote {out}  ({len(vecs)} vectors)")


if __name__ == "__main__":
    main()
