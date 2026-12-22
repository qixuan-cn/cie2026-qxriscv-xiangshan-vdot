"""vdotlang —— CIE2026 Xcievdot 向量点积指令族的 Python 层。

    from vdotlang import language as ol

    @ol.jit
    def dot8(x, w, out):
        ol.store(out, ol.vdot(ol.load(x), ol.load(w)))

    res = dot8.run(x=buf_x, w=buf_w, out=buf_out)   # 编译 + spike 执行 + 比对
    res.match     # True / False
    res.ref["out"]  # numpy 结果

文档：docs/vdotlang.md
"""
from . import language
from . import tpu
from .ir import Buffer, CompileError, Scalar, Vec
from .language import Kernel, jit
from .runtime import Result, interpret, run_kernel

__all__ = [
    "language", "tpu", "Buffer", "CompileError", "Scalar", "Vec",
    "Kernel", "jit", "Result", "interpret", "run_kernel",
]
