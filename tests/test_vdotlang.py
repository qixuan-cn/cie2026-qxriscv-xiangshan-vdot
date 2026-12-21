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

    # 12) 运行期循环 ol.range + ol.local（与 static_range 版本结果一致）
    @ol.jit
    def gemv_loop(x, w, out):
        K = int(x.shape[0]); N = int(out.shape[0])
        for j in ol.range(N):
            acc = ol.local(0)
            for k in ol.range(K // 8):
                acc += ol.vdot(ol.load(x, k * 8), ol.load(w, j * K + k * 8))
            ol.store(out, acc, j)

    K, N = 32, 3
    x = rng.integers(-128, 127, size=K, dtype=np.int8)
    w = rng.integers(-128, 127, size=N * K, dtype=np.int8)
    r = gemv_loop.run(x=Buffer('x', 'int8', (K,), data=x),
                      w=Buffer('w', 'int8', (N * K,), data=w),
                      out=Buffer('out', 'int32', (N,)), backend=BACKEND)
    exp = w.reshape(N, K).astype(np.int32) @ x.astype(np.int32)
    ok &= check('ol.range 运行期循环', r.match and np.array_equal(r.sim['out'], exp))
    asm_text = gemv_loop.compile(x=Buffer('x', 'int8', (K,), data=x),
                                 w=Buffer('w', 'int8', (N * K,), data=w),
                                 out=Buffer('out', 'int32', (N,)))
    ok &= check('循环体只出现一次（汇编里 vdot.vv 一条）',
                asm_text.count('vdot.vv') == 1, 'count=%d' % asm_text.count('vdot.vv'))

    # 13) 指令计数：vdot 动态条数 = N * (K/8)
    ok &= check('指令计数', r.stats.get('vdot') == N * (K // 8), 'stats=%s' % r.stats)

    # 14) NEMU 后端（独立于 spike）
    x16 = np.array([1, 2, 3, 4, 5, 6, 7, 8] + [0] * 8, dtype=np.int8)
    w16 = np.array([8, 7, 6, 5, 4, 3, 2, 1] + [0] * 8, dtype=np.int8)
    try:
        rn = dot8.run(x=Buffer('x', 'int8', (16,), data=x16),
                      w=Buffer('w', 'int8', (16,), data=w16),
                      out=Buffer('out', 'int32', (1,)), backend='nemu')
        ok &= check('backend=nemu（dot8=0x78）', rn.match and int(rn.sim['out'][0]) == 0x78)
        rn2 = gemv_loop.run(x=Buffer('x', 'int8', (K,), data=x),
                            w=Buffer('w', 'int8', (N * K,), data=w),
                            out=Buffer('out', 'int32', (N,)), backend='nemu')
        ok &= check('backend=nemu（gemv 循环）', rn2.match and np.array_equal(rn2.sim['out'], exp))
    except Exception as exc:                      # noqa: BLE001
        ok &= check('backend=nemu', False, repr(exc)[:120])

    # 15) tile 级库函数 ol.gemv / ol.matvec_i4 / ol.matvec_ternary
    @ol.jit
    def kernel_gemv(x, w, out):
        ol.gemv(x, w, out)

    r = kernel_gemv.run(x=Buffer('x', 'int8', (K,), data=x),
                        w=Buffer('w', 'int8', (N * K,), data=w),
                        out=Buffer('out', 'int32', (N,)), backend=BACKEND)
    ok &= check('ol.gemv（tile 级）', r.match and np.array_equal(r.sim['out'], exp))

    @ol.jit
    def kernel_i4(xp, wp, out):
        ol.matvec_i4(xp, wp, out)

    Kb2, N4 = 16, 2
    xq = rng.integers(-8, 8, size=Kb2 * 2, dtype=np.int8)
    wq = rng.integers(-8, 8, size=N4 * Kb2 * 2, dtype=np.int8)
    r = kernel_i4.run(xp=Buffer('xp', 'int8', (Kb2,), data=pack_int4(xq)),
                      wp=Buffer('wp', 'int8', (N4 * Kb2,), data=pack_int4(wq)),
                      out=Buffer('out', 'int32', (2 * N4,)), backend=BACKEND)
    ok &= check('ol.matvec_i4（tile 级）', r.match)

    @ol.jit
    def kernel_tern(x, wp, out):
        ol.matvec_ternary(x, wp, out)

    Kt2, N5 = 32, 2
    xt = rng.integers(-128, 127, size=Kt2, dtype=np.int8)
    wt = rng.integers(-1, 2, size=N5 * Kt2, dtype=np.int8)
    r = kernel_tern.run(x=Buffer('x', 'int8', (Kt2,), data=xt),
                        wp=Buffer('wp', 'int8', (N5 * Kt2 // 4,), data=pack_ternary(wt)),
                        out=Buffer('out', 'int32', (2 * N5,)), backend=BACKEND)
    ok &= check('ol.matvec_ternary（tile 级）', r.match)

    # 16) P2-1: ol.quantize 降级成 RVV FP 指令（float32 buffer -> int8 向量）
    @ol.jit
    def quant8(xf, out):
        v = ol.quantize(ol.load(xf), 0.01)
        ol.store(out, v, 0)

    xf = np.array([1.23, -0.5, 0.0, 200.0], dtype=np.float32)
    if BACKEND == 'llvm':
        ok &= check('ol.quantize 降级（LLVM 后端未支持，跳过）', True, 'skip')
    else:
        r = quant8.run(xf=Buffer('xf', 'float32', (4,), data=xf),
                       out=Buffer('out', 'int8', (16,)), backend=BACKEND)
        expq = np.clip(np.trunc(xf.astype(np.float64) / 0.01), -128, 127).astype(np.int8)
        ok &= check('ol.quantize 降级（RVV FP）', r.match and np.array_equal(r.sim['out'][:4], expq),
                    'sim=%s' % r.sim['out'][:4])

    # 17) P2-2: 批量回读（一行一个 buffer，HTIF syscall write）
    @ol.jit
    def big_out(x, out):
        K = int(x.shape[0]); N = int(out.shape[0])
        for j in ol.range(N):
            acc = ol.local(0)
            for k in ol.range(K // 8):
                acc += ol.vdot(ol.load(x, k * 8), ol.load(x, k * 8))
            ol.store(out, acc, j)

    N6 = 16
    xb = rng.integers(-100, 100, size=16, dtype=np.int8)
    r = big_out.run(x=Buffer('x', 'int8', (16,), data=xb),
                    out=Buffer('out', 'int32', (N6,)), backend=BACKEND)
    expb = np.full(N6, int(np.dot(xb.astype(np.int32), xb.astype(np.int32))), dtype=np.int32)
    ok &= check('批量回读（16 个 int32）', r.match and np.array_equal(r.sim['out'], expb))
    if BACKEND == 'spike':
        asm2 = big_out.compile(x=Buffer('x', 'int8', (16,), data=xb),
                               out=Buffer('out', 'int32', (N6,)))
        ok &= check('批量回读：HTIF syscall 而不是逐字符',
                    ('htif_syscall' in asm2) and (asm2.count('0x0101000000000000') == 0),
                    'syscall=%d char=%d' % (asm2.count('htif_syscall'), asm2.count('0x0101000000000000')))

    # 18) P2-3: 动态形状 —— ol.range(Scalar) 运行期边界
    @ol.jit
    def dyn_gemv(x, w, out, shape):
        n = ol.load(shape, 0)             # 运行期边界：从 int32 buffer 读 N
        K = int(x.shape[0])
        for j in ol.range(n):
            acc = ol.local(0)
            for k in ol.range(K // 8):
                acc += ol.vdot(ol.load(x, k * 8), ol.load(w, j * K + k * 8))
            ol.store(out, acc, j)

    K2, N2 = 16, 3
    x2 = rng.integers(-128, 127, size=K2, dtype=np.int8)
    w2 = rng.integers(-128, 127, size=N2 * K2, dtype=np.int8)
    sh = np.array([N2, 0, 0, 0], dtype=np.int32)
    r = dyn_gemv.run(x=Buffer('x', 'int8', (K2,), data=x2),
                     w=Buffer('w', 'int8', (N2 * K2,), data=w2),
                     out=Buffer('out', 'int32', (N2,)),
                     shape=Buffer('shape', 'int32', (4,), data=sh), backend=BACKEND)
    exp2 = w2.reshape(N2, K2).astype(np.int32) @ x2.astype(np.int32)
    ok &= check('动态形状（ol.range(Scalar)）', r.match and np.array_equal(r.sim['out'], exp2))
    ok &= check('动态形状：stats 记 dynamic_loops', r.stats.get('dynamic_loops') == 1,
                'stats=%s' % r.stats)

    # 19) P3-2: LLVM IR 后端（IR -> llc -> as -> ld -> spike）
    try:
        rl = dot8.run(x=Buffer('x', 'int8', (16,), data=x16),
                      w=Buffer('w', 'int8', (16,), data=w16),
                      out=Buffer('out', 'int32', (1,)), backend='llvm')
        ok &= check('backend=llvm（dot8=0x78）', rl.match and int(rl.sim['out'][0]) == 0x78)
        rl2 = gemv_loop.run(x=Buffer('x', 'int8', (K,), data=x),
                            w=Buffer('w', 'int8', (N * K,), data=w),
                            out=Buffer('out', 'int32', (N,)), backend='llvm')
        ok &= check('backend=llvm（gemv 循环）', rl2.match and np.array_equal(rl2.sim['out'], exp))
        rl3 = mlp_kernels.mlp.run(x=Buffer('x', 'int8', (16,), data=a),
                                  gamma=Buffer('gamma', 'int8', (16,), data=np.ones(16, np.int8)),
                                  w_gate=Buffer('w_gate', 'int8', (16,), data=wg),
                                  w_up=Buffer('w_up', 'int8', (16,), data=wu),
                                  w_down=Buffer('w_down', 'int8', (16,), data=wd),
                                  out=Buffer('out', 'int8', (16,)), backend='llvm')
        ok &= check('backend=llvm（mlp）', rl3.match)
    except Exception as exc:                      # noqa: BLE001
        ok &= check('backend=llvm', False, repr(exc)[:200])

    print()
    passed = sum(1 for _, v in RESULTS if v)
    print(f"vdotlang: {passed}/{len(RESULTS)} PASS (backend={BACKEND})")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
