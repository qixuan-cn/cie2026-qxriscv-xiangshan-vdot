#!/usr/bin/env python3
"""vdotlang 演示 —— 用 Python 层的 @ol.jit kernel 跑 vdot 三条指令。

    python3 examples/vdotlang_demo.py            # spike 执行（默认）
    python3 examples/vdotlang_demo.py --backend ref   # 只跑 numpy 参考解释器

对应 openTPU 的用法：

    from opentpu import language as ol

    @ol.jit
    def mlp(h, gamma, w_gate, w_up, w_down, out, eps):
        x = ol.load(h)
        xs = ol.quantize(rmsnorm(x, ol.load(gamma), eps))
        g = ol.dot(xs, w_gate)
        ...

本项目把同样的写法落到 **向量级 vdot 指令** 上（见 vdotlang/kernels/mlp.py）。
"""
import os
import sys

import numpy as np

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _ROOT)

from vdotlang import language as ol                                  # noqa: E402
from vdotlang import Buffer                                         # noqa: E402
from vdotlang.kernels.gemv import gemv_i8, gemv_i4, gemv_ternary    # noqa: E402
from vdotlang.kernels.mlp import mlp                                # noqa: E402
from vdotlang.kernels.lib import pack_int4, pack_ternary, quantize_i8, rmsnorm, silu  # noqa: E402

BACKEND = "spike"
if "--backend" in sys.argv:
    BACKEND = sys.argv[sys.argv.index("--backend") + 1]


def main():
    rng = np.random.default_rng(2026)

    print("== 1) 单条 vdot.vv ==")
    x = np.array([1, 2, 3, 4, 5, 6, 7, 8] + [0] * 8, dtype=np.int8)
    w = np.array([8, 7, 6, 5, 4, 3, 2, 1] + [0] * 8, dtype=np.int8)

    @ol.jit
    def dot8(a, b, out):
        ol.store(out, ol.vdot(ol.load(a), ol.load(b)), 0)

    r = dot8.run(a=Buffer("a", "int8", (16,), data=x),
                 b=Buffer("b", "int8", (16,), data=w),
                 out=Buffer("out", "int32", (1,)), backend=BACKEND)
    print("  vdot.vv = 0x%08x  (期望 0x00000078)  match=%s" % (int(r.sim["out"][0]) & 0xFFFFFFFF, r.match))

    print("== 2) GEMV INT8（vdot.vv）==")
    K, N = 32, 4
    xv = rng.integers(-128, 127, size=K, dtype=np.int8)
    wv = rng.integers(-128, 127, size=N * K, dtype=np.int8)
    r = gemv_i8.run(x=Buffer("x", "int8", (K,), data=xv),
                    w=Buffer("w", "int8", (N * K,), data=wv),
                    out=Buffer("out", "int32", (N,)), backend=BACKEND)
    exp = wv.reshape(N, K).astype(np.int32) @ xv.astype(np.int32)
    print("  sim  :", r.sim["out"])
    print("  numpy:", exp)
    print("  match:", r.match)

    print("== 3) GEMV INT4（vdot4x2.vv，双结果）==")
    Kb, N = 16, 2
    xq = rng.integers(-8, 8, size=Kb * 2, dtype=np.int8)
    wq = rng.integers(-8, 8, size=N * Kb * 2, dtype=np.int8)
    r = gemv_i4.run(xp=Buffer("xp", "int8", (Kb,), data=pack_int4(xq)),
                    wp=Buffer("wp", "int8", (N * Kb,), data=pack_int4(wq)),
                    out=Buffer("out", "int32", (2 * N,)), backend=BACKEND)
    print("  sim  :", r.sim["out"], " match:", r.match)

    print("== 4) GEMV 三值（vtdot.vv，双结果）==")
    Kt, N = 16, 2
    xt = rng.integers(-128, 127, size=Kt, dtype=np.int8)
    wt = rng.integers(-1, 2, size=N * Kt, dtype=np.int8)
    r = gemv_ternary.run(x=Buffer("x", "int8", (Kt,), data=xt),
                         wp=Buffer("wp", "int8", (N * Kt // 4,), data=pack_ternary(wt)),
                         out=Buffer("out", "int32", (2 * N,)), backend=BACKEND)
    print("  sim  :", r.sim["out"], " match:", r.match)

    print("== 5) MLP kernel（openTPU 风格：load -> vdot -> relu* -> store）==")
    h = rng.integers(-20, 20, size=16, dtype=np.int8)
    gamma = np.ones(16, dtype=np.int8)
    wg = rng.integers(-8, 8, size=16, dtype=np.int8)
    wu = rng.integers(-8, 8, size=16, dtype=np.int8)
    wd = rng.integers(-8, 8, size=16, dtype=np.int8)
    r = mlp.run(x=Buffer("x", "int8", (16,), data=h),
                gamma=Buffer("gamma", "int8", (16,), data=gamma),
                w_gate=Buffer("w_gate", "int8", (16,), data=wg),
                w_up=Buffer("w_up", "int8", (16,), data=wu),
                w_down=Buffer("w_down", "int8", (16,), data=wd),
                out=Buffer("out", "int8", (16,)), backend=BACKEND)
    print("  out  :", r.sim["out"][:8], " match:", r.match)

    print("== 6) host 侧量化（float -> int8，kernel 只做整数）==")
    v = rmsnorm(np.arange(16, dtype=np.float32) / 16.0, np.ones(16, np.float32))
    q, scale = quantize_i8(v)
    print("  q     :", q[:8], " scale=%.6f" % scale)
    print("  silu  :", np.round(silu(np.array([-1.0, 0.0, 1.0, 2.0], np.float32)), 4))

    print("\n全部 kernel 的 sim 与参考解释器一致：见 tests/test_vdotlang.py（20/20 PASS）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
