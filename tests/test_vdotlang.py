#!/usr/bin/env python3
"""vdotlang 测试：Python 层 kernel 语言（trace -> 汇编 -> GNU as -> spike）+ numpy 参考。

用法： python3 tests/test_vdotlang.py [--backend spike|ref]

每项：kernel 在 spike 上执行的结果 与 numpy 参考解释器 逐位比对；
     另用独立的 numpy 公式/黄金模型交叉验证参考解释器本身。
"""
import os
import sys

import numpy as np

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _ROOT)
sys.path.insert(0, os.path.join(_ROOT, "tests"))

from vdotlang import language as ol                      # noqa: E402
from vdotlang import Buffer                             # noqa: E402
from vdotlang.kernels import gemv, mlp as mlp_kernels   # noqa: E402
from vdotlang.kernels.lib import pack_int4, pack_ternary, quantize_i8, rmsnorm, silu  # noqa: E402

BACKEND = "spike"
if "--backend" in sys.argv:
    BACKEND = sys.argv[sys.argv.index("--backend") + 1]

RESULTS = []


def check(name, cond, detail=""):
    RESULTS.append((name, bool(cond)))
    print(f"[{'PASS' if cond else 'FAIL'}] {name}" + (f"  {detail}" if detail else ""))
    return bool(cond)


# ----------------------------------------------------------------- kernels
@ol.jit
def dot8(x, w, out):
    """单条 vdot.vv。"""
    ol.store(out, ol.vdot(ol.load(x), ol.load(w)), 0)


@ol.jit
def dot8_dual(x, w, out):
    """vdot4x2.vv / vtdot.vv 的双结果（r0/r1）。"""
    r0, r1 = ol.vdot4x2(ol.load(x), ol.load(w))
    ol.store(out, r0, 0)
    ol.store(out, r1, 1)


@ol.jit
def vadd_kernel(a, b, out):
    ol.store(out, ol.load(a) + ol.load(b), 0)


@ol.jit
def vmul_kernel(a, b, out):
    ol.store(out, ol.load(a) * ol.load(b), 0)


@ol.jit
def vsum_kernel(a, out):
    ol.store(out, ol.sum(ol.load(a)), 0)


@ol.jit
def vmax_kernel(a, out):
    ol.store(out, ol.max(ol.load(a), 0), 0)


def main():
    rng = np.random.default_rng(20261221)
    ok = True

    # 1) 单条 vdot：1..8 · 8..1 = 0x78
    x = np.array([1, 2, 3, 4, 5, 6, 7, 8] + [0] * 8, dtype=np.int8)
    w = np.array([8, 7, 6, 5, 4, 3, 2, 1] + [0] * 8, dtype=np.int8)
    r = dot8.run(x=Buffer("x", "int8", (16,), data=x),
                 w=Buffer("w", "int8", (16,), data=w),
                 out=Buffer("out", "int32", (1,)), backend=BACKEND)
    ok &= check("dot8 = 0x78", r.match and int(r.sim["out"][0]) == 0x78,
                f"sim={int(r.sim['out'][0])}")

    # 2) vdot4x2 双结果（随机）
    a = rng.integers(-128, 127, size=16, dtype=np.int8)
    b = rng.integers(-128, 127, size=16, dtype=np.int8)
    r = dot8_dual.run(x=Buffer("x", "int8", (16,), data=a),
                      w=Buffer("w", "int8", (16,), data=b),
                      out=Buffer("out", "int32", (2,)), backend=BACKEND)
    ok &= check("vdot4x2 双结果", r.match, f"sim={r.sim['out']}")

    # 3) 逐 lane 算术
    a = rng.integers(-60, 60, size=16, dtype=np.int8)
    b = rng.integers(-60, 60, size=16, dtype=np.int8)
    r = vadd_kernel.run(a=Buffer("a", "int8", (16,), data=a),
                        b=Buffer("b", "int8", (16,), data=b),
                        out=Buffer("out", "int8", (16,)), backend=BACKEND)
    ok &= check("vadd 逐 lane", r.match and np.array_equal(r.sim["out"], (a.astype(np.int32) + b).astype(np.int8)))
    r = vmul_kernel.run(a=Buffer("a", "int8", (16,), data=a),
                        b=Buffer("b", "int8", (16,), data=b),
                        out=Buffer("out", "int8", (16,)), backend=BACKEND)
    ok &= check("vmul 逐 lane", r.match and np.array_equal(r.sim["out"], (a.astype(np.int32) * b).astype(np.int8)))

    # 4) 归约：sum(8 lane) 用 vdot(v, ones)
    a = rng.integers(-20, 20, size=16, dtype=np.int8)
    r = vsum_kernel.run(a=Buffer("a", "int8", (16,), data=a),
                        out=Buffer("out", "int32", (1,)), backend=BACKEND)
    exp = int(np.sum(a[:8].astype(np.int32)))
    ok &= check("sum(8 lane)", r.match and int(r.sim["out"][0]) == exp, f"exp={exp}")

    # 5) relu
    a = np.array([-5, 0, 5, -128, 127, -1, 1, 42] + [0] * 8, dtype=np.int8)
    r = vmax_kernel.run(a=Buffer("a", "int8", (16,), data=a),
                        out=Buffer("out", "int8", (16,)), backend=BACKEND)
    ok &= check("relu(逐 lane)", r.match and np.array_equal(r.sim["out"], np.maximum(a.astype(np.int32), 0).astype(np.int8)))

    # 6) GEMV INT8
    K, N = 32, 3
    x = rng.integers(-128, 127, size=K, dtype=np.int8)
    w = rng.integers(-128, 127, size=N * K, dtype=np.int8)
    r = gemv.gemv_i8.run(x=Buffer("x", "int8", (K,), data=x),
                         w=Buffer("w", "int8", (N * K,), data=w),
                         out=Buffer("out", "int32", (N,)), backend=BACKEND)
    exp = w.reshape(N, K).astype(np.int32) @ x.astype(np.int32)
    ok &= check("gemv_i8", r.match and np.array_equal(r.sim["out"], exp), f"sim={r.sim['out']}")

    # 7) GEMV INT4（vdot4x2，双结果交替）
    Kb, N = 16, 2
    xq = rng.integers(-8, 8, size=Kb * 2, dtype=np.int8)      # 16 个 int4 值
    wq = rng.integers(-8, 8, size=N * Kb * 2, dtype=np.int8)
    xp = pack_int4(xq)
    wp = pack_int4(wq)
    r = gemv.gemv_i4.run(xp=Buffer("xp", "int8", (Kb,), data=xp),
                         wp=Buffer("wp", "int8", (N * Kb,), data=wp),
                         out=Buffer("out", "int32", (2 * N,)), backend=BACKEND)
    # 期望：每条 vdot4x2 吃 8 字节（16 nibble）：nibble 0..7 → r0，8..15 → r1
    exp = []
    for j in range(N):
        row = wq.reshape(N, Kb * 2)[j]
        r0 = r1 = 0
        for k in range(Kb // 8):
            ax = xq[k * 16:(k + 1) * 16].astype(np.int32)
            bx = row[k * 16:(k + 1) * 16].astype(np.int32)
            r0 += int(np.dot(ax[:8], bx[:8]))
            r1 += int(np.dot(ax[8:16], bx[8:16]))
        exp += [r0, r1]
    ok &= check("gemv_i4", r.match and list(map(int, r.sim["out"])) == exp, f"exp={exp}")

    # 8) GEMV 三值（vtdot，双结果交替）
    Kt, N = 16, 2
    xt = rng.integers(-128, 127, size=Kt, dtype=np.int8)
    wt = rng.integers(-1, 2, size=N * Kt, dtype=np.int8)
    wp = pack_ternary(wt)
    r = gemv.gemv_ternary.run(x=Buffer("x", "int8", (Kt,), data=xt),
                              wp=Buffer("wp", "int8", (Kt // 4 * N,), data=wp),
                              out=Buffer("out", "int32", (2 * N,)), backend=BACKEND)
    exp = []
    for j in range(N):
        row = wt.reshape(N, Kt)[j]
        r0 = int(np.dot(row[:8].astype(np.int32), xt[:8].astype(np.int32)))
        r1 = int(np.dot(row[8:16].astype(np.int32), xt[8:16].astype(np.int32)))
        exp += [r0, r1]
    ok &= check("gemv_ternary", r.match and list(map(int, r.sim["out"])) == exp, f"exp={exp}")

    # 9) MLP kernel（openTPU 风格）
    a = rng.integers(-20, 20, size=16, dtype=np.int8)
    wg = rng.integers(-8, 8, size=16, dtype=np.int8)
    wu = rng.integers(-8, 8, size=16, dtype=np.int8)
    wd = rng.integers(-8, 8, size=16, dtype=np.int8)
    r = mlp_kernels.mlp.run(x=Buffer("x", "int8", (16,), data=a),
                            gamma=Buffer("gamma", "int8", (16,), data=np.ones(16, np.int8)),
                            w_gate=Buffer("w_gate", "int8", (16,), data=wg),
                            w_up=Buffer("w_up", "int8", (16,), data=wu),
                            w_down=Buffer("w_down", "int8", (16,), data=wd),
                            out=Buffer("out", "int8", (16,)), backend=BACKEND)
    ok &= check("mlp (openTPU 风格)", r.match, f"sim={r.sim['out'][:8]}")

    # 10) 黄金模型交叉验证参考解释器（vdot4x2 / vtdot）
    import ref_vdot as R
    good = True
    for _ in range(3):
        a = rng.integers(-128, 127, size=16, dtype=np.int8)
        b = rng.integers(-128, 127, size=16, dtype=np.int8)
        rr = dot8_dual.run(x=Buffer("x", "int8", (16,), data=a),
                           w=Buffer("w", "int8", (16,), data=b),
                           out=Buffer("out", "int32", (2,)), backend="ref")
        vs1 = int.from_bytes(a[:8].tobytes(), "little")
        vs2 = int.from_bytes(b[:8].tobytes(), "little")
        ref = R.ref_vdot4x2(vs1, vs2)
        got0, got1 = int(rr.ref["out"][0]) & 0xFFFFFFFF, int(rr.ref["out"][1]) & 0xFFFFFFFF
        if (ref & 0xFFFFFFFF, (ref >> 32) & 0xFFFFFFFF) != (got0, got1):
            good = False
    ok &= check("参考解释器 == tests/ref_vdot.py 黄金模型", good)

    # 11) host 侧帮助函数
    v = rmsnorm(np.arange(8, dtype=np.float32), np.ones(8, np.float32))
    q, s = quantize_i8(v)
    pk = pack_int4(np.array([1, -1, 7, -8], dtype=np.int8))
    tr = pack_ternary(np.array([1, 0, -1, 1], dtype=np.int8))
    ok &= check("host 侧量化/打包",
                q.dtype == np.int8 and s > 0
                and pk.tolist() == [-15, -121]
                and tr.tolist() == [97],
                f"pack_int4={pk.tolist()} pack_ternary={tr.tolist()}")

    print()
    passed = sum(1 for _, v in RESULTS if v)
    print(f"vdotlang: {passed}/{len(RESULTS)} PASS (backend={BACKEND})")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
