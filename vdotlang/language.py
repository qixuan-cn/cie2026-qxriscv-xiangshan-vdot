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

from .ir import Buffer, Builder, CompileError, FVec, Op, Scalar, Vec, const, Value

__all__ = [
    "jit", "Kernel", "program_id", "num_programs", "static_range", "range", "local",
    "load", "store", "vdot", "vdot4x2", "vtdot", "dot",
    "add", "sub", "mul", "relu", "max", "sum", "ones",
    "matvec", "gemv", "matvec_i4", "matvec_ternary",
    "quantize", "Buffer", "Vec", "FVec", "Scalar", "CompileError",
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


class _LoopRange:
    """`ol.range(n)` 的运行期循环迭代器。

    trace 期 body 只走一遍：第一次 `__next__` 开循环帧并返回循环变量（Scalar），
    第二次 `__next__` 关帧并 StopIteration。所以汇编里循环体只出现一次。
    """

    def __init__(self, n):
        self.n = n if isinstance(n, Scalar) else int(n)
        self.started = False
        self.finished = False

    def __iter__(self):
        return self

    def __next__(self):
        b = current()
        if not self.started:
            self.started = True
            return b.begin_loop(self.n)
        if not self.finished:
            self.finished = True
            b.end_loop()
        raise StopIteration


def range(n):
    """运行期循环：`for i in ol.range(n): ...`（body trace 一遍，汇编是循环）。

    n 可以是 Python int（静态边界）或 Scalar（运行期边界，见动态形状）。
    """
    return _LoopRange(n)


class Local(Scalar):
    """循环携带的标量变量（固定寄存器，不参与回收）。

        acc = ol.local(0)
        for k in ol.range(K // 8):
            acc += ol.vdot(ol.load(x, k * 8), ol.load(w, k * 8))
        ol.store(out, acc, 0)
    """

    __slots__ = ()

    def _emit_inplace(self, kind, other):
        current().emit(Op(kind, dst=self, a=self, b=other))
        return self

    def __iadd__(self, other):
        return self._emit_inplace("sadd", other)

    def __isub__(self, other):
        return self._emit_inplace("ssub", other)

    def __imul__(self, other):
        return self._emit_inplace("smul", other)

    def set(self, value):
        """原地赋值（不改变对象身份）。"""
        current().emit(Op("smov", dst=self, a=value))
        return self


def local(init=0):
    """声明一个循环携带的标量变量（固定寄存器）。"""
    b = current()
    s = Local(b.scalar().id)
    b.pin(s)
    b.emit(Op("smov", dst=s, a=const(init) if not isinstance(init, Value) else init))
    return s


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
    if buf.dtype == "float32":
        f = b.fvec()
        b.emit(Op("vle32", dst=f, buf=buf.name, off=off))
        return f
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


# ------------------------------------------------------------- tile 级库函数
def matvec(x: Buffer, w: Buffer, out: Buffer):
    """tile 级 GEMV（int8）：out[j] = Σ_k x[k]·w[j*K+k]，K/N 取自 Buffer.shape。

    用运行期循环写的，IR 里就是一个 loop（体只 trace 一遍），所以 K/N 变大也不膨胀。
    """
    K = int(x.shape[0])
    N = int(out.shape[0])
    for j in range(N):
        acc = local(0)
        for k in range(K // 8):
            acc += vdot(load(x, k * 8), load(w, j * K + k * 8))
        store(out, acc, j)


def gemv(x: Buffer, w: Buffer, out: Buffer):
    """`matvec` 的别名（对标 openTPU 的 `ol.dot` 名字；这里是 GEMV）。"""
    return matvec(x, w, out)


def matvec_i4(xp: Buffer, wp: Buffer, out: Buffer):
    """tile 级 INT4 GEMV：`vdot4x2.vv`，out 长度 2N（r0/r1 交替）。"""
    nb = int(xp.shape[0])              # 打包后每行字节数
    n = int(out.shape[0]) // 2
    for j in range(n):
        r0 = local(0)
        r1 = local(0)
        for k in range(nb // 8):
            lo, hi = vdot4x2(load(xp, k * 8), load(wp, j * nb + k * 8))
            r0 += lo
            r1 += hi
        store(out, r0, 2 * j)
        store(out, r1, 2 * j + 1)


def matvec_ternary(x: Buffer, wp: Buffer, out: Buffer):
    """tile 级三值 GEMV：`vtdot.vv`，out 长度 2N（r0/r1 交替）。"""
    K = int(x.shape[0])
    n = int(out.shape[0]) // 2
    wstride = K // 4
    for j in range(n):
        r0 = local(0)
        r1 = local(0)
        for k in range(K // 16):
            lo, hi = vtdot(load(x, k * 16), load(wp, j * wstride + k * 4))
            r0 += lo
            r1 += hi
        store(out, r0, 2 * j)
        store(out, r1, 2 * j + 1)


# ------------------------------------------------------------------ 量化
def quantize(x, scale=None):
    """量化到 int8。两种用法：

    1. **kernel 内**（x 是 FVec，即 ol.load 一个 float32 buffer 得到的值）：
       生成 RVV FP 指令序列 —— vfdiv.vf → vfcvt.rtz.x.f.v → vnclip.wx ×2，
       语义是 q = clip(trunc(x / scale), -128, 127)（4 个 float32 lane → int8 向量低 4 lane）。
       scale 必须显式给出（kernel 内不做 max-abs 归约）。

    2. **host 侧**（x 是 numpy 数组）：对称量化，返回 (q, scale)；scale 缺省为 max|x|/127，
       舍入用 rint。
    """
    import numpy as np
    if isinstance(x, FVec):
        if scale is None:
            raise CompileError(
                "kernel 内的 ol.quantize 需要显式 scale（不做 max-abs 归约；"
                "要动态 scale 请在 host 侧先算好再传进来）")
        bld = current()
        v = bld.vec()
        bld.emit(Op("quant", dst=v, a=x, imm=float(scale)))
        return v
    if isinstance(x, Value):
        raise CompileError(
            "ol.quantize 的 kernel 内输入必须是 float32 向量（ol.load 一个 float32 buffer）；"
            "int8/int32 标量请用 host 侧的 numpy 量化")
    a = np.asarray(x)
    if scale is None:
        amax = float(np.max(np.abs(a))) if a.size else 0.0
        scale = amax / 127.0 if amax > 0 else 1.0
    q = np.rint(a / scale).clip(-128, 127).astype(np.int8)
    return q, scale
