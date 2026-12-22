#!/usr/bin/env python3
"""vdotlang.tpu 测试：tile 级 SPMD 层（映射到 RiscvTpu 的整数契约）。

用法： python3 tests/test_vdotlang_tpu.py

覆盖：
  1. program_id() / num_programs()（S 个 slice = S 个 tile）
  2. all_gather / all_reduce 跨 slice 汇聚
  3. 分片 GEMV：S=4 与 S=1 / 直接 numpy 一致
  4. openTPU 风格 mlp kernel（S=4）
  5. 与 RiscvTpu 黄金模型（RiscvTpu/tests/ref_tpu.py）的整数契约交叉验证
"""
import os
import sys

import numpy as np

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _ROOT)

from vdotlang import tpu as tl                              # noqa: E402
from vdotlang.kernels.lib import rmsnorm, silu             # noqa: E402

RESULTS = []


def check(name, cond, detail=""):
    RESULTS.append((name, bool(cond)))
    print(f"[{'PASS' if cond else 'FAIL'}] {name}" + (f"  {detail}" if detail else ""))
    return bool(cond)


@tl.kernel(S=4)
def ids(out):
    out[tl.program_id()] = tl.program_id()
    return tl.program_id()


@tl.kernel(S=4)
def gather_kernel(parts):
    # 长度为 S 的 list 会被 _pick 按 slice 分片：kernel 内 parts 已是本 slice 的那一片
    return tl.all_gather(parts)


@tl.kernel(S=4)
def reduce_kernel(x):
    return tl.all_reduce(x)


@tl.kernel(S=1)
def gemv_single(x, w, out):
    y = tl.dot(x, w)
    tl.store(out, y)


@tl.kernel(S=4)
def gemv_sharded(x, w_shards, out):
    part = tl.dot(x, w_shards)                      # w_shards 已按 slice 分片 -> [N/S]
    full = tl.all_gather(part)                      # [N]
    if tl.program_id() == 0:
        tl.store(out, full)
    return full


@tl.kernel(S=4)
def mlp(x, gamma, w_gate, w_up, w_down, out):
    """openTPU 风格：quantize → dot(gate/up) → relu*u → all_gather → 分片 dot → all_reduce → 残差。"""
    pid = tl.program_id()
    h = tl.load(x)
    xs = tl.quantize(rmsnorm(h.astype(np.float32), tl.load(gamma), 1e-5))[0]
    g = tl.dot(xs, w_gate)                    # [M, F/S]
    u = tl.dot(xs, w_up)
    a = tl.all_gather(tl.relu(g) * u)         # [M, F]
    C = a.shape[1] // tl.num_programs()
    a_shard = a[:, pid * C:(pid + 1) * C].astype(np.int8)
    y = tl.all_reduce(tl.dot(a_shard, w_down))  # [M, K]
    if pid == 0:
        tl.store(out, h + y)
    return y


def main():
    rng = np.random.default_rng(20261222)
    ok = True

    # 1) program_id / num_programs
    ids_out = np.zeros(4, dtype=np.int32)
    r = ids(out=ids_out)
    ok &= check("program_id/num_programs", list(ids_out) == [0, 1, 2, 3] and sorted(r) == [0, 1, 2, 3],
                f"ids={list(ids_out)}")

    # 2) all_gather / all_reduce
    parts = [np.array([10, 11], dtype=np.int32), np.array([20, 21], dtype=np.int32),
             np.array([30, 31], dtype=np.int32), np.array([40, 41], dtype=np.int32)]
    g = gather_kernel(parts=parts)
    ok &= check("all_gather", all(np.array_equal(x, np.array([10, 11, 20, 21, 30, 31, 40, 41])) for x in g))
    red = reduce_kernel(x=np.array([1, 2, 3], dtype=np.int32))
    ok &= check("all_reduce", all(np.array_equal(x, np.array([4, 8, 12])) for x in red))

    # 3) 分片 GEMV：S=4 与 S=1 / numpy 一致
    N, K = 16, 64
    x = rng.integers(-128, 127, size=K, dtype=np.int8)
    w = rng.integers(-128, 127, size=N * K, dtype=np.int8).reshape(N, K)
    out4 = np.zeros(N, dtype=np.int32)
    gemv_sharded(x=x, w_shards=[w[i * 4:(i + 1) * 4] for i in range(4)], out=out4)
    exp = (w.astype(np.int32) @ x.astype(np.int32))
    ok &= check("分片 GEMV（S=4）", np.array_equal(out4, exp), f"out={out4[:4]} exp={exp[:4]}")
    out1 = np.zeros(N, dtype=np.int32)
    gemv_single(x=x, w=w, out=out1)
    ok &= check("GEMV（S=1）", np.array_equal(out1, exp))

    # 4) openTPU 风格 mlp（S=4）与直接 numpy 计算一致
    M, K, F = 2, 64, 16
    h = rng.integers(-40, 40, size=(M, K), dtype=np.int8)
    gamma = np.ones(K, dtype=np.float32)
    wg = rng.integers(-8, 8, size=(F, K), dtype=np.int8)
    wu = rng.integers(-8, 8, size=(F, K), dtype=np.int8)
    wd = rng.integers(-8, 8, size=(K, F), dtype=np.int8)
    out = np.zeros((M, K), dtype=np.int32)
    mlp(x=h, gamma=gamma,
        w_gate=[wg[i * 4:(i + 1) * 4] for i in range(4)],
        w_up=[wu[i * 4:(i + 1) * 4] for i in range(4)],
        w_down=[wd[:, i * 4:(i + 1) * 4] for i in range(4)],
        out=out)
    from vdotlang.kernels.lib import quantize_i8
    xs = quantize_i8(rmsnorm(h.astype(np.float32), gamma, 1e-5))[0]
    g = xs.astype(np.int32) @ wg.T.astype(np.int32)
    u = xs.astype(np.int32) @ wu.T.astype(np.int32)
    a = np.maximum(g, 0) * u
    C = F // 4
    y = sum(a[:, i * C:(i + 1) * C].astype(np.int8).astype(np.int32) @ wd[:, i * C:(i + 1) * C].T.astype(np.int32)
            for i in range(4))
    exp_mlp = h.astype(np.int32) + y
    ok &= check("openTPU 风格 mlp（S=4）", np.array_equal(out, exp_mlp),
                f"out[0,:3]={out[0,:3]} exp={exp_mlp[0,:3]}")

    # 5) 与 RiscvTpu 黄金模型的整数契约交叉验证
    sys.path.insert(0, os.path.join(_ROOT, "RiscvTpu", "tests"))
    try:
        import ref_tpu as R
        D = R.D
        a_row = rng.integers(-128, 127, size=D, dtype=np.int8)
        w_row = rng.integers(-128, 127, size=D, dtype=np.int8)
        ab = R.pad_block(R.pack_row(a_row, 0))
        wb = R.pad_block(R.pack_row(w_row, 0))
        s = sum(R.group_sum(ab, wb, 0, g, cnt=D) for g in range(R.NGROUP))
        ours = int(np.dot(a_row.astype(np.int32), w_row.astype(np.int32)))
        ok &= check("整数契约 == ref_tpu.group_sum（prec=0）", s == ours, f"ref={s} ours={ours}")
    except Exception as exc:                      # noqa: BLE001
        ok &= check("整数契约 == ref_tpu.group_sum", False, repr(exc)[:120])

    print()
    passed = sum(1 for _, v in RESULTS if v)
    print(f"vdotlang.tpu: {passed}/{len(RESULTS)} PASS")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
