"""vdotlang IR —— 值、缓冲区、指令与追踪构建器。

本模块定义 Python 层 kernel 语言的中间表示：

* `Buffer`    —— 程序内存里的一段数组（int8 / int32）
* `Vec`       —— 一个 8-lane int8 向量值（对应 vint8m1 的 vreg）
* `Scalar`    —— 一个 int32 标量值（寄存器或编译期常量）
* `Op`        —— 一条 IR 指令
* `Builder`   —— 追踪（trace）时收集 `Op` 的容器

IR 指令与硬件指令的对应关系见 `compiler.py`。
"""
from __future__ import annotations

from dataclasses import dataclass, field


class CompileError(RuntimeError):
    """kernel 语言层的编译/追踪错误。"""


class Value:
    """所有 IR 值的基类；算术运算符转到 `language` 里的实现。"""

    __slots__ = ()

    def __add__(self, other):
        from . import language as L
        return L.add(self, other)

    def __radd__(self, other):
        from . import language as L
        return L.add(other, self)

    def __sub__(self, other):
        from . import language as L
        return L.sub(self, other)

    def __rsub__(self, other):
        from . import language as L
        return L.sub(other, self)

    def __mul__(self, other):
        from . import language as L
        return L.mul(self, other)

    def __rmul__(self, other):
        from . import language as L
        return L.mul(other, self)

    def __neg__(self):
        from . import language as L
        return L.sub(0, self)


class Scalar(Value):
    """int32 标量：`id` 是标量寄存器号，`const` 非 None 时是编译期常量。"""

    __slots__ = ("id", "const")

    def __init__(self, id=None, const=None):
        self.id = id
        self.const = const

    @property
    def is_const(self):
        return self.const is not None

    def __repr__(self):
        return f"Scalar(const={self.const})" if self.is_const else f"Scalar(s{self.id})"


class Vec(Value):
    """8-lane int8 向量（vint8m1 的 vreg）。"""

    __slots__ = ("id",)

    def __init__(self, id):
        self.id = id

    def __repr__(self):
        return f"Vec(v{self.id})"


class FVec(Value):
    """4-lane float32 向量（vfloat32m1 的 vreg）。用于 ol.quantize 的输入。"""

    __slots__ = ("id",)

    def __init__(self, id):
        self.id = id

    def __repr__(self):
        return f"FVec(f{self.id})"


class Buffer:
    """程序内存里的数组描述符。

    dtype: "int8"（向量指令的数据）、"int32"（vdot 的结果/累加）或 "float32"（量化输入）。
    data:  输入数据（numpy 数组，可空）。
    output: 标记为输出；kernel 写过的 buffer 会自动被打印回 Python。
    """

    def __init__(self, name, dtype="int8", shape=(), data=None, output=False):
        if dtype not in ("int8", "int32", "float32"):
            raise CompileError(f"不支持的 dtype: {dtype}")
        self.name = name
        self.dtype = dtype
        self.shape = tuple(shape) if not isinstance(shape, int) else (shape,)
        self.data = data
        self.output = output

    @property
    def n(self):
        n = 1
        for d in self.shape:
            n *= int(d)
        return n

    @property
    def elem_bytes(self):
        return 1 if self.dtype == "int8" else 4

    @property
    def nbytes(self):
        return self.n * self.elem_bytes

    def __repr__(self):
        return f"Buffer({self.name!r}, {self.dtype}, {self.shape})"


@dataclass
class Op:
    """一条 IR 指令。

    kind: 指令种类，见 `compiler.py` 的 lowering 表。
    dst:  目的值（Scalar/Vec 或 None）
    a, b, c: 源值（Scalar/Vec/编译期 int 或 None）
    buf:  buffer 名（load/store 类指令）
    off:  buffer 内偏移（元素下标；Scalar 或 int）
    imm:  其它立即数（如 vdot4x2 的第二个目的标量放在 c）
    """

    kind: str
    dst: object = None
    a: object = None
    b: object = None
    c: object = None
    buf: str = ""
    off: object = 0
    imm: object = None
    body: list = field(default_factory=list)   # loop 的循环体


class Builder:
    """追踪期收集 IR 指令、分配虚拟寄存器。"""

    def __init__(self):
        self.ops = []
        self.nvec = 0
        self.nscal = 0
        self.buffers = {}
        self.stored = []          # 被 store 过的 buffer 名（按首次出现顺序）
        self.fn = None
        self.frames = []          # 循环帧栈：每帧 {"var": Scalar, "count": int, "ops": [...]}
        self.pinned = set()       # 不参与寄存器回收的值（ol.local）

    # -- 寄存器分配 ------------------------------------------------------
    def vec(self):
        v = Vec(self.nvec)
        self.nvec += 1
        return v

    def fvec(self):
        f = FVec(self.nvec)
        self.nvec += 1
        return f

    def scalar(self):
        s = Scalar(id=self.nscal)
        self.nscal += 1
        return s

    # -- 记录 ------------------------------------------------------------
    def emit(self, op):
        target = self.frames[-1]["ops"] if self.frames else self.ops
        target.append(op)
        if op.buf and op.kind in ("vse8", "sw") and op.buf not in self.stored:
            self.stored.append(op.buf)
        return op

    # -- 循环 ------------------------------------------------------------
    def begin_loop(self, count):
        """开一个运行期循环：返回循环变量（Scalar），body 收集进当前帧。

        count 可以是 Python int（静态边界）或 Scalar（运行期边界，动态形状）。
        """
        if isinstance(count, Scalar) and not count.is_const:
            n = count                       # 运行期边界
        else:
            n = int(count)
            if n < 1:
                raise CompileError(f"ol.range 需要 >=1 的迭代次数，收到 {count}")
        var = self.scalar()
        self.pin(var)
        self.frames.append({"var": var, "count": n, "ops": []})
        return var

    def end_loop(self):
        if not self.frames:
            raise CompileError("end_loop 没有对应的 begin_loop")
        frame = self.frames.pop()
        op = Op("loop", dst=frame["var"], imm=frame["count"], body=frame["ops"])
        (self.frames[-1]["ops"] if self.frames else self.ops).append(op)
        return op

    def pin(self, v):
        """标记一个值不参与寄存器回收（ol.local 用）。"""
        k = ("s", v.id) if isinstance(v, Scalar) else ("v", v.id)
        self.pinned.add(k)

    def register(self, buf):
        self.buffers[buf.name] = buf
        return buf

    def lookup(self, name):
        try:
            return self.buffers[name]
        except KeyError:
            raise CompileError(f"未知 buffer: {name}") from None


def const(x):
    """把 Python 数值包成常量 Scalar（已经是 Value 的原样返回）。"""
    if isinstance(x, Value):
        return x
    return Scalar(const=int(x))
