"""vdotlang.tpu —— tile 级 SPMD 层（映射到 RiscvTpu 的整数契约）。

这是 vdotlang 的**第二个层级**：向量级（`vdotlang.language`，一条 `vdot.vv` = 8 个 int8 MAC）
之上再加一层 **tile 级 SPMD**，对应 RiscvTpu 的 tile 阵列：

    from vdotlang import tpu as tl

    @tl.kernel(S=4)                      # S 个 slice = S 个 tile
    def mlp(h, gamma, w_gate, w_up, w_down, out):
        x  = tl.load(h)
        xs = tl.quantize(rmsnorm(x, tl.load(gamma), 1e-5))
        g  = tl.dot(xs, w_gate)          # 每个 tile 自己的 GEMM
        u  = tl.dot(xs, w_up)
        a  = tl.all_gather(silu(g) * u)  # 跨 tile 汇聚（RiscvTpu V2 里走 NoC/L2）
        y  = tl.all_gather(tl.dot(a, w_down))
        if tl.program_id() == 0:
            tl.store(out, x + y)

与 openTPU 的 `@ol.jit` 写法同构：`program_id()` 是 tile 号，`all_gather`/`all_reduce`
是跨 slice 的汇聚。

数值契约（与 RiscvTpu `tests/ref_tpu.py` 一致）：
* int8 × int8 → 精确整数（`dot` 用 int32 矩阵乘，就是 RiscvTpu MXU prec=0 的整数域）；
* 量化/反量化在 host 侧（scale 由调用方持有）。

执行模型（本文件的实现）：
* S 个 slice 用 S 个 Python 线程跑同一个 kernel，`threading.Barrier` 做同步；
* `all_gather` / `all_reduce` 通过共享槽位交换数据（**模拟** NoC/L2，不是真 RTL）；
* `dot` 用 numpy 精确整数矩阵乘（**模拟** MXU，不是 Verilator RTL；真 RTL 见
  `RiscvTpu/tests/run_tpu_tests.py`）。
"""
from __future__ import annotations

import threading

import numpy as np

from .kernels.lib import quantize_i8, rmsnorm, silu

__all__ = [
    "kernel", "TpuKernel", "program_id", "num_programs", "load", "store",
    "dot", "gemm_i8", "all_gather", "all_reduce", "quantize", "rmsnorm", "silu",
    "relu", "sum",
]


class _State:
    __slots__ = ("pid", "S", "barrier", "slots")

    def __init__(self, pid, S, barrier, slots):
        self.pid = pid
        self.S = S
        self.barrier = barrier
        self.slots = slots


_tls = threading.local()


def _state() -> _State:
    st = getattr(_tls, "state", None)
    if st is None:
        raise RuntimeError("不在 @tl.kernel 内：请用 vdotlang.tpu.kernel 装饰 kernel")
    return st


# --------------------------------------------------------------------- kernel
class TpuKernel:
    """`@tl.kernel(S=n)` 装饰后的 tile 级 SPMD kernel。"""

    def __init__(self, fn, S: int = 1):
        self.fn = fn
        self.S = int(S)
        self.__name__ = getattr(fn, "__name__", "kernel")
        self.__doc__ = fn.__doc__

    def run(self, **inputs):
        """跑 S 个 slice（线程），返回每个 slice 的返回值列表。"""
        S = self.S
        barrier = threading.Barrier(S)
        slots = [None] * S
        results = [None] * S
        errors = []

        def body(pid):
            _tls.state = _State(pid, S, barrier, slots)
            try:
                args = {k: _pick(v, pid, S) for k, v in inputs.items()}
                results[pid] = self.fn(**args)
            except Exception as exc:            # noqa: BLE001
                errors.append((pid, exc))
                try:
                    barrier.abort()
                except Exception:               # noqa: BLE001
                    pass
            finally:
                _tls.state = None

        if S == 1:
            body(0)
        else:
            threads = [threading.Thread(target=body, args=(i,)) for i in range(S)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        if errors:
            raise errors[0][1]
        return results

    def __call__(self, **inputs):
        return self.run(**inputs)


def _pick(v, pid, S):
    """kernel 入参：list/tuple 长度为 S 时按 slice 取分片，否则所有 slice 共享。"""
    if isinstance(v, (list, tuple)) and len(v) == S:
        return v[pid]
    return v


def kernel(S: int = 1):
    """`@tl.kernel(S=n)`：n 个 slice（tile）。"""
    def deco(fn):
        return TpuKernel(fn, S=S)
    return deco


# --------------------------------------------------------------- SPMD 原语
def program_id() -> int:
    """本 slice 的编号（= tile 号，0..S-1）。"""
    return _state().pid


def num_programs() -> int:
    """slice 总数（= tile 数）。"""
    return _state().S


def all_gather(x):
    """把所有 slice 的 x 沿最后一维拼接（RiscvTpu V2：跨 tile 走 NoC/L2）。"""
    st = _state()
    st.slots[st.pid] = np.asarray(x)
    st.barrier.wait()
    out = np.concatenate([np.asarray(st.slots[i]) for i in range(st.S)], axis=-1)
    st.barrier.wait()
    return out


def all_reduce(x):
    """把所有 slice 的 x 相加（all-gather 再求和）。"""
    st = _state()
    st.slots[st.pid] = np.asarray(x)
    st.barrier.wait()
    acc = np.array(st.slots[0], copy=True)
    for i in range(1, st.S):
        acc = acc + st.slots[i]
    st.barrier.wait()
    return acc


# ------------------------------------------------------------------ 数据搬运
def load(t):
    """把 tile 读进本 slice（numpy 模型里就是返回数组本身）。"""
    return np.asarray(t)


def store(out, value):
    """把 value 写进 out（原地写）。"""
    out[...] = value
    return None


# ------------------------------------------------------------------ 计算
def dot(a, w):
    """tile 级 GEMM：a[M,K] × w[N,K]^T → [M,N]（int32 精确整数域）。

    与 RiscvTpu MXU prec=0 的整数契约一致：int8×int8 精确累加（无浮点舍入）。
    """
    aa = np.asarray(a).astype(np.int32)
    ww = np.asarray(w).astype(np.int32)
    if aa.ndim == 1:
        aa = aa[None, :]
    return aa @ ww.T


gemm_i8 = dot


def quantize(x, scale=None):
    """对称量化到 int8（host 侧，返回 (q, scale)）。"""
    return quantize_i8(x, scale)


def relu(x):
    return np.maximum(x, 0)


def sum(x, axis=-1):
    return np.asarray(x).sum(axis=axis)
