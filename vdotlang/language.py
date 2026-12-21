"""vdotlang.language —— 面向 vdot 指令族的 Python kernel 语言（import as `ol`）。

用法（与 openTPU 的 `from opentpu import language as ol` 同构）：

    from vdotlang import language as ol

    @ol.jit
    def gemv(x, w, out):
        K = x.shape[0]
        for j in ol.static_range(out.shape[0]):
            acc = 0
            for k in ol.static_range(K // 8):
                a = ol.load(x, k * 8)
                b = ol.load(w, j * K + k * 8)
                acc = acc + ol.vdot(a, b)
            ol.store(out, acc, j)

kernel 在 trace 期把每条语句降成 IR，再编译成 RISC-V 汇编（含 vdot 三条指令），
用打过补丁的 GNU as 汇编、spike 执行；同一份 IR 也能被 numpy 参考解释器执行，
两条路径的结果应逐位一致。

与 openTPU 的差别（见 docs/vdotlang.md）：
* openTPU 的 `ol.dot` 是 tile 级 MXU 矩阵乘；本层是 **向量级**：`ol.vdot` 就是一条
  `vdot.vv`（8 个 int8 MAC）。
* 本机只有 1 个 program，`ol.program_id()` 恒为 0、`ol.num_programs()` 恒为 1。
* `ol.quantize` 是 **host 侧** 的 numpy 帮助函数（vdot 不做浮点量化）。
"""
from __future__ import annotations

import builtins as _builtins
import inspect

from .ir import Buffer, Builder, CompileError, Op, Scalar, Vec, const, Value

__all__ = [
    "jit", "Kernel", "program_id", "num_programs", "static_range", "range",
    "load", "store", "vdot", "vdot4x2", "vtdot", "dot",
    "add", "sub", "mul", "relu", "max", "sum", "ones",
    "quantize", "Buffer", "Vec", "Scalar", "CompileError",
]

_STACK = []          # 追踪栈


def current() -> Builder:
    if not _STACK:
        raise CompileError("不在 @ol.jit kernel 内：请用 @ol.jit 装饰 kernel 函数")
    return _STACK[-1]


# --------------------------------------------------------------------- kernel
class Kernel:
    """被 `@ol.jit` 装饰的 kernel。"""

    def __init__(self, fn):
        self.fn = fn
        self.__name__ = getattr(fn, "__name__", "kernel")
        self.__doc__ = fn.__doc__
        self.__wrapped__ = fn

    # -- trace -----------------------------------------------------------
    def trace(self, *args, **kwargs) -> Builder:
        sig = inspect.signature(self.fn)
        bound = sig.bind(*args, **kwargs)
        bound.apply_defaults()
        b = Builder()
        b.fn = self.__name__
        for v in bound.arguments.values():
            if isinstance(v, Buffer):
                b.register(v)
        _STACK.append(b)
        try:
            self.fn(*bound.args, **bound.kwargs)
        except CompileError:
            raise
        except Exception as exc:                      # trace 期 Python 错误
            raise CompileError(f"trace {self.__name__} 失败: {exc!r}") from exc
        finally:
            _STACK.pop()
        return b

    # -- run -------------------------------------------------------------
    def run(self, *args, backend: str = "spike", **kwargs):
        """trace → 参考解释 →（可选）编译并在 spike 上跑，返回 Result。"""
        from .runtime import run_kernel
        b = self.trace(*args, **kwargs)
        return run_kernel(b, backend=backend)

    def compile(self, *args, **kwargs) -> str:
        """只生成汇编文本（不执行）。"""
        from .compiler import lower
        return lower(self.trace(*args, **kwargs))

    def __call__(self, *args, **kwargs):
        return self.run(*args, **kwargs)


def jit(fn):
    """`@ol.jit`：把一个 Python 函数变成可 trace / 编译 / 运行的 kernel。"""
    return Kernel(fn)


# ------------------------------------------------------------------ SPMD API
def program_id() -> int:
    """本机只有 1 个 program：恒为 0（与 openTPU 的 SPMD 接口对齐）。"""
    return 0


def num_programs() -> int:
    """恒为 1。"""
    return 1


def static_range(n):
    """展开循环（trace 期展开，生成的汇编是直线代码）。"""
    return _builtins.range(int(n))


def range(n):
    """目前与 static_range 相同（trace 期展开）；运行时循环见 docs/vdotlang.md 的 TODO。"""
    return _builtins.range(int(n))


# ---------------------------------------------------------------- memory ops
def load(buf: Buffer, off=0):
    """从 buffer 读一个值。

    int8 buffer  → 返回 Vec（8 个 int8，对应 `vle8.v`，VL=8）
    int32 buffer → 返回 Scalar（对应 `lw`）
    """
    b = current()
    if not isinstance(buf, Buffer):
        raise CompileError(f"load 需要 Buffer，收到 {buf!r}")
    b.register(buf)
    off = const(off) if not isinstance(off, Value) else off
    if buf.dtype == "int8":
        v = b.vec()
        b.emit(Op("vle8", dst=v, buf=buf.name, off=off))
        return v
    s = b.scalar()
    b.emit(Op("lw", dst=s, buf=buf.name, off=off))
    return s


def store(buf: Buffer, value, off=0):
    """向 buffer 写一个值（int8 → `vse8.v`，int32 → `sw`）。"""
    b = current()
    if not isinstance(buf, Buffer):
        raise CompileError(f"store 需要 Buffer，收到 {buf!r}")
    b.register(buf)
    off = const(off) if not isinstance(off, Value) else off
    if buf.dtype == "int8":
        b.emit(Op("vse8", buf=buf.name, off=off, a=value))
    else:
        b.emit(Op("sw", buf=buf.name, off=off, a=value))
    return None


# ------------------------------------------------------------- dot 指令族
def vdot(a: Vec, b: Vec) -> Scalar:
    """`vdot.vv`：8 个 int8 MAC，结果 int32（单结果）。"""
    bld = current()
    s = bld.scalar()
    bld.emit(Op("vdot", dst=s, a=a, b=b))
    return s


def vdot4x2(a: Vec, b: Vec):
    """`vdot4x2.vv`：16 个 int4 MAC，返回 (r0, r1) 两个 Scalar。"""
    bld = current()
    r0 = bld.scalar()
    r1 = bld.scalar()
    bld.emit(Op("vdot4x2", dst=r0, c=r1, a=a, b=b))
    return r0, r1


def vtdot(a: Vec, b: Vec):
    """`vtdot.vv`：16 个三值 MAC，返回 (r0, r1)。"""
    bld = current()
    r0 = bld.scalar()
    r1 = bld.scalar()
    bld.emit(Op("vtdot", dst=r0, c=r1, a=a, b=b))
    return r0, r1


def dot(a: Vec, b: Vec) -> Scalar:
    """`vdot.vv` 的别名（与 openTPU 的 ol.dot 同名，但这里是向量级 8-lane 点积）。"""
    return vdot(a, b)


# ------------------------------------------------------------- 算术与归约
def _is_vec(x):
    return isinstance(x, Vec)


def add(x, y):
    """标量或向量加法。"""
    bld = current()
    if _is_vec(x) or _is_vec(y):
        dst = bld.vec()
        bld.emit(Op("vadd", dst=dst, a=x, b=y))
        return dst
    dst = bld.scalar()
    bld.emit(Op("sadd", dst=dst, a=x, b=y))
    return dst


def sub(x, y):
    bld = current()
    if _is_vec(x) or _is_vec(y):
        dst = bld.vec()
        bld.emit(Op("vsub", dst=dst, a=x, b=y))
        return dst
    dst = bld.scalar()
    bld.emit(Op("ssub", dst=dst, a=x, b=y))
    return dst


def mul(x, y):
    bld = current()
    if _is_vec(x) or _is_vec(y):
        dst = bld.vec()
        bld.emit(Op("vmul", dst=dst, a=x, b=y))
        return dst
    dst = bld.scalar()
    bld.emit(Op("smul", dst=dst, a=x, b=y))
    return dst


def max(x, y):
    """逐元素/标量取大。"""
    bld = current()
    if _is_vec(x) or _is_vec(y):
        dst = bld.vec()
        bld.emit(Op("vmax", dst=dst, a=x, b=y))
        return dst
    dst = bld.scalar()
    bld.emit(Op("smax", dst=dst, a=x, b=y))
    return dst


def relu(x):
    """ReLU：max(x, 0)。"""
    return max(x, 0)


def ones() -> Vec:
    """8-lane 全 1 的 int8 向量（用于把 8 个 lane 求和：vdot(v, ones)）。"""
    bld = current()
    v = bld.vec()
    bld.emit(Op("vconst", dst=v, imm=1))
    return v


def sum(v: Vec) -> Scalar:
    """8 个 int8 lane 求和（`vdot.vv` 配全 1 操作数：一次 8 项累加）。"""
    bld = current()
    s = bld.scalar()
    bld.emit(Op("vsum", dst=s, a=v))
    return s


# ------------------------------------------------------------------ 量化（host）
def quantize(x, scale=None):
    """对称量化到 int8（**host 侧 numpy**，不是被 trace 的指令）。

    x: numpy 数组（浮点或整数）。scale 缺省为 max|x|/127。
    返回 (q, scale)：q 是 int8 数组，scale 是浮点缩放因子。
    """
    import numpy as np
    if isinstance(x, Value):
        raise CompileError(
            "ol.quantize 是 host 侧函数（numpy），不能放进 @ol.jit kernel 里；"
            "请在 kernel 之外量化，kernel 内只做 int8 运算")
    a = np.asarray(x)
    if scale is None:
        amax = float(np.max(np.abs(a))) if a.size else 0.0
        scale = amax / 127.0 if amax > 0 else 1.0
    q = np.rint(a / scale).clip(-128, 127).astype(np.int8)
    return q, scale
