"""vdotlang.llvm —— 把 IR 降成 LLVM IR 文本（P3-2 后端）。

与 compiler.py 的手写汇编后端并行：这里发 LLVM IR，交给 llc 做指令选择 / 寄存器分配 / 调度。

约定：
* 每个 buffer 一个全局 @buf_<name>（符号名 buf_<name>，与汇编 harness 共用）
* kernel 是一个 `define void @kernel()`，harness 调它
* `Vec` = `<vscale x 8 x i8>`（vint8m1），vdot intrinsic 返回 `<vscale x 2 x i32>`（vint32m1）
* 标量（Scalar）用 alloca 保存（可变），这样循环变量与 `ol.local` 天然可用
* intrinsic 名：`llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8` 等（见 patches/llvm-riscv-vdot.patch）

未支持：`quant`（float32 → int8 的 RVV FP 降级）——在 LLVM 后端会明确报错。
"""
from __future__ import annotations

from .ir import Buffer, Builder, CompileError, FVec, Op, Scalar, Vec

V8 = "<vscale x 8 x i8>"
V2I32 = "<vscale x 2 x i32>"

WRAP = {"vdot": "vdot_vv_wrap", "vdot4x2": "vdot4x2_vv_wrap", "vtdot": "vtdot_vv_wrap"}

INTRIN = {
    "vdot": "llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8",
    "vdot4x2": "llvm.riscv.vdot4x2.vv.nxv2i32.nxv8i8.nxv8i8",
    "vtdot": "llvm.riscv.vtdot.vv.nxv2i32.nxv8i8.nxv8i8",
}


class LlvmGen:
    def __init__(self, b: Builder, name: str = "kernel"):
        self.b = b
        self.name = name
        self.L = []
        self.n = 0
        self.loop_id = 0
        self.used_wrappers = set()

    def tmp(self):
        self.n += 1
        return f"%t{self.n}"

    def line(self, s):
        self.L.append(s)

    def emit(self, s):
        self.L.append("  " + s)

    # -- 值 --------------------------------------------------------------
    def sval(self, v):
        """标量操作数 → LLVM 值名（常量直接返回字面量）。"""
        if isinstance(v, Scalar):
            if v.is_const:
                return str(int(v.const))
            t = self.tmp()
            self.emit(f"{t} = load i32, ptr %a{v.id}, align 4")
            return t
        if isinstance(v, int):
            return str(v)
        raise CompileError(f"期望标量操作数，收到 {v!r}")

    def sstore(self, dst_id, value):
        self.emit(f"store i32 {value}, ptr %a{dst_id}, align 4")

    def vval(self, v):
        if isinstance(v, Vec):
            return f"%v{v.id}"
        if isinstance(v, FVec):
            return f"%v{v.id}"
        # 标量广播成向量
        return self.splat(v)

    def splat(self, v):
        s = self.sval(v)
        if s.lstrip("-").isdigit():          # 常量：截到 int8 范围
            val = int(s) & 0xFF
            val = val - 256 if val >= 128 else val
            s = str(val)
        else:                                # i32 值：trunc 到 i8
            t0 = self.tmp()
            self.emit(f"{t0} = trunc i32 {s} to i8")
            s = t0
        t1 = self.tmp()
        self.emit(f"{t1} = insertelement {V8} poison, i8 {s}, i64 0")
        t2 = self.tmp()
        self.emit(f"{t2} = shufflevector {V8} {t1}, {V8} poison, <vscale x 8 x i32> zeroinitializer")
        return t2

    def ptr_for(self, buf: Buffer, off):
        sym = f"@buf_{buf.name}"
        ty = {"int8": "i8", "int32": "i32", "float32": "float"}[buf.dtype]
        if isinstance(off, Scalar) and off.is_const:
            off = int(off.const)
        if isinstance(off, int):
            if off == 0:
                return sym
            p = self.tmp()
            self.emit(f"{p} = getelementptr {ty}, ptr {sym}, i64 {off}")
            return p
        v = self.sval(off)
        w = self.tmp()
        self.emit(f"{w} = sext i32 {v} to i64")
        p = self.tmp()
        self.emit(f"{p} = getelementptr {ty}, ptr {sym}, i64 {w}")
        return p

    # -- 指令 ------------------------------------------------------------
    def op(self, op: Op):
        fn = getattr(self, "op_" + op.kind, None)
        if fn is None:
            raise CompileError(f"LLVM 后端未实现 IR 指令: {op.kind}")
        fn(op)

    def op_vle8(self, op):
        p = self.ptr_for(self.b.lookup(op.buf), op.off)
        self.emit(f"%v{op.dst.id} = load {V8}, ptr {p}, align 1")

    def op_vse8(self, op):
        p = self.ptr_for(self.b.lookup(op.buf), op.off)
        self.emit(f"store {V8} {self.vval(op.a)}, ptr {p}, align 1")

    def op_lw(self, op):
        p = self.ptr_for(self.b.lookup(op.buf), op.off)
        t = self.tmp()
        self.emit(f"{t} = load i32, ptr {p}, align 4")
        self.sstore(op.dst.id, t)

    def op_sw(self, op):
        p = self.ptr_for(self.b.lookup(op.buf), op.off)
        self.emit(f"store i32 {self.sval(op.a)}, ptr {p}, align 4")

    def _call(self, kind, a, b):
        """调用 noinline 包装函数（内部先 vsetvli 再 vdot）。

        为什么包一层：vdot 要求 SEW=8/LMUL=1，而我们的 intrinsic 不带 vl/policy，
        LLVM 的 RVV pass 不会替它维护 vtype；直接把 vsetvli 和 intrinsic 写在一起，
        在循环里会被 LICM/scheduler 重排（e32 的 vmv.x.s 与 e8 的 vdot 顺序错乱）。
        包成 noinline 函数后 vsetvli 与 vdot 在同一个函数里且不可跨越调用边界重排。
        """
        self.used_wrappers.add(kind)
        t = self.tmp()
        self.emit(f"{t} = call {V2I32} @{WRAP[kind]}({V8} {self.vval(a)}, {V8} {self.vval(b)})")
        return t

    def op_vdot(self, op):
        r = self._call("vdot", op.a, op.b)
        e = self.tmp()
        self.emit(f"{e} = extractelement {V2I32} {r}, i64 0")
        self.sstore(op.dst.id, e)

    def _dual(self, op, kind):
        r = self._call(kind, op.a, op.b)
        e0 = self.tmp()
        self.emit(f"{e0} = extractelement {V2I32} {r}, i64 0")
        self.sstore(op.dst.id, e0)
        e1 = self.tmp()
        self.emit(f"{e1} = extractelement {V2I32} {r}, i64 1")
        self.sstore(op.c.id, e1)

    def op_vdot4x2(self, op):
        self._dual(op, "vdot4x2")

    def op_vtdot(self, op):
        self._dual(op, "vtdot")

    def op_vsum(self, op):
        ones = self.splat(1)
        self.used_wrappers.add("vdot")
        t = self.tmp()
        self.emit(f"{t} = call {V2I32} @{WRAP['vdot']}({V8} {self.vval(op.a)}, {V8} {ones})")
        e = self.tmp()
        self.emit(f"{e} = extractelement {V2I32} {t}, i64 0")
        self.sstore(op.dst.id, e)

    def op_vconst(self, op):
        self.emit(f"%v{op.dst.id} = insertelement {V8} poison, i8 {self.sval(op.imm)}, i64 0")
        t = self.tmp()
        self.emit(f"{t} = shufflevector {V8} %v{op.dst.id}, {V8} poison, <vscale x 8 x i32> zeroinitializer")
        # 重新绑定：用 %v{id} 的别名不行，直接再存一个值名
        self.emit(f"%v{op.dst.id} = freeze {V8} {t}")

    def _vbin(self, op, insn):
        a = self.vval(op.a)
        b = self.vval(op.b)
        self.emit(f"%v{op.dst.id} = {insn} {V8} {a}, {b}")

    def op_vadd(self, op):
        self._vbin(op, "add")

    def op_vsub(self, op):
        self._vbin(op, "sub")

    def op_vmul(self, op):
        self._vbin(op, "mul")

    def op_vmax(self, op):
        a = self.vval(op.a)
        b = self.vval(op.b)
        c = self.tmp()
        self.emit(f"{c} = icmp sgt {V8} {a}, {b}")
        self.emit(f"%v{op.dst.id} = select <vscale x 8 x i1> {c}, {V8} {a}, {V8} {b}")

    def _sbin(self, op, insn):
        a = self.sval(op.a)
        b = self.sval(op.b)
        t = self.tmp()
        self.emit(f"{t} = {insn} i32 {a}, {b}")
        self.sstore(op.dst.id, t)

    def op_sadd(self, op):
        self._sbin(op, "add")

    def op_ssub(self, op):
        self._sbin(op, "sub")

    def op_smul(self, op):
        self._sbin(op, "mul")

    def op_smax(self, op):
        a = self.sval(op.a)
        b = self.sval(op.b)
        c = self.tmp()
        self.emit(f"{c} = icmp sgt i32 {a}, {b}")
        t = self.tmp()
        self.emit(f"{t} = select i1 {c}, i32 {a}, i32 {b}")
        self.sstore(op.dst.id, t)

    def op_smov(self, op):
        self.sstore(op.dst.id, self.sval(op.a))

    def op_quant(self, op):
        raise CompileError("LLVM 后端尚未支持 ol.quantize（RVV FP 降级只在汇编后端实现）")

    # -- 循环 ------------------------------------------------------------
    def emit_ops(self, ops):
        for op in ops:
            if op.kind == "loop":
                self.emit_loop(op)
            else:
                self.op(op)

    def emit_loop(self, op):
        self.loop_id += 1
        lid = self.loop_id
        hdr = f"L{lid}_hdr"
        end = f"L{lid}_end"
        self.sstore(op.dst.id, "0")
        self.emit(f"br label %{hdr}")
        self.line(f"{hdr}:")
        self.emit_ops(op.body)
        cur = self.tmp()
        self.emit(f"{cur} = load i32, ptr %a{op.dst.id}, align 4")
        nxt = self.tmp()
        self.emit(f"{nxt} = add i32 {cur}, 1")
        self.sstore(op.dst.id, nxt)
        if isinstance(op.imm, Scalar):
            bound = self.sval(op.imm)
        else:
            bound = str(int(op.imm))
        c = self.tmp()
        self.emit(f"{c} = icmp slt i32 {nxt}, {bound}")
        self.emit(f"br i1 {c}, label %{hdr}, label %{end}")
        self.line(f"{end}:")

    # -- 顶层 ------------------------------------------------------------
    def generate(self) -> str:
        self.line('target triple = "riscv64-unknown-elf"')
        self.line("")
        self.line("@vdotlang_vl = global i64 0")
        for nm, buf in self.b.buffers.items():
            if buf.dtype == "int8":
                vals = list(buf.data.reshape(-1)) if buf.data is not None else [0] * buf.n
                elems = ", ".join(f"i8 {int(v) & 0xFF}" for v in vals)
                self.line(f"@buf_{nm} = global [{buf.n} x i8] [{elems}]")
            elif buf.dtype == "int32":
                vals = list(buf.data.reshape(-1)) if buf.data is not None else [0] * buf.n
                elems = ", ".join(f"i32 {int(v)}" for v in vals)
                self.line(f"@buf_{nm} = global [{buf.n} x i32] [{elems}]")
            else:
                raise CompileError(f"LLVM 后端暂不支持 {buf.dtype} buffer")
        self.line("")
        self.line(f"define void @{self.name}() {{")
        self.line("entry:")
        for sid in range(self.b.nscal):
            self.emit(f"%a{sid} = alloca i32, align 4")
        self.emit_ops(self.b.ops)
        self.emit("ret void")
        self.line("}")
        self.line("")
        for kind, nm in INTRIN.items():
            self.line(f"declare {V2I32} @{nm}({V8}, {V8})")
        self.line("declare i64 @llvm.riscv.vsetvli.i64(i64, i64, i64)")
        for kind in sorted(self.used_wrappers):
            self.line("")
            self.line(f"define {V2I32} @{WRAP[kind]}({V8} %a, {V8} %b) #0 {{")
            self.line("entry:")
            self.line("  %vl = call i64 @llvm.riscv.vsetvli.i64(i64 16, i64 0, i64 0)")
            self.line("  store i64 %vl, ptr @vdotlang_vl, align 8")
            self.line(f"  %r = call {V2I32} @{INTRIN[kind]}({V8} %a, {V8} %b)")
            self.line(f"  ret {V2I32} %r")
            self.line("}")
        if self.used_wrappers:
            self.line("attributes #0 = { noinline }")
        return "\n".join(self.L) + "\n"


def lower_llvm(builder: Builder, name: str = "kernel") -> str:
    return LlvmGen(builder, name=name).generate()
