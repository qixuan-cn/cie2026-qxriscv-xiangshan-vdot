"""vdotlang.compiler —— 把 IR 降成 RISC-V 汇编（含 vdot 三条指令）。

目标机：RV64GCV + 自定义 Xcievdot（vdot.vv / vdot4x2.vv / vtdot.vv）。

寄存器约定（与 include/riscv_vdot.h 一致）：
* 向量寄存器：v1..v29 给 IR 的 Vec，v30/v31 是临时
* 标量寄存器：a0..a7, t3..t6 给 IR 的 Scalar
* 缓冲基址：s1..s9（最多 9 个 Buffer）
* s10 = 十六进制字符表，s11 = tohost（HTIF）
* 临时：t0/t1/t2

生成的程序结构：
    _start: 置 mstatus、装基址、跑 kernel、把写过的 buffer 以十六进制打到 HTIF
            控制台（device 1 cmd 1）、最后 tohost=1 退出。
"""
from __future__ import annotations

from .ir import Buffer, Builder, CompileError, FVec, Op, Scalar, Vec

SCALAR_POOL = ["a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7",
               "t3", "t4", "t5", "t6"]
VEC_POOL = [f"v{i}" for i in range(1, 30)]
BASE_POOL = [f"s{i}" for i in range(1, 10)]
HEX_REG = "s10"
TOHOST_REG = "s11"
SCRATCH = ["t0", "t1", "t2"]
VEC_TMP = ["v30", "v31"]

HEXDIGITS = "0123456789abcdef"


class AsmGen:
    def __init__(self, builder: Builder, target: str = "spike", external_call=None,
                 emit_buffer_data: bool = True):
        if target not in ("spike", "nemu"):
            raise CompileError(f"未知 target: {target}")
        self.b = builder
        self.target = target
        self.external_call = external_call      # LLVM 后端：harness 只调这个函数
        self.emit_buffer_data = emit_buffer_data
        self.lines = []
        self.lbl = 0
        self.bases = {}          # buffer name -> base register
        self._assign_bases()
        # 物理寄存器分配（带活跃期回收：值在最后一次使用后归还池子）
        self.free_s = list(SCALAR_POOL)
        self.free_v = list(VEC_POOL)
        self.sreg_map = {}       # scalar id -> phys reg
        self.vreg_map = {}       # vec id -> phys reg
        self.flat = self._flatten(builder.ops, [])
        self.last_use = self._liveness(self.flat)
        self.fconsts = []
        self.hexbuf_size = 16
        for name in builder.stored:
            buf = builder.lookup(name)
            nchars = 8 if buf.dtype == "int32" else 2
            self.hexbuf_size = max(self.hexbuf_size, buf.n * nchars + 1)

    # -- IR 树摊平（循环体只算一次） --------------------------------------
    def _flatten(self, ops, out):
        for op in ops:
            if op.kind == "loop":
                out.append(("begin", op))
                self._flatten(op.body, out)
                out.append(("end", op))
            else:
                out.append(("op", op))
        return out

    # -- 活跃期 ----------------------------------------------------------
    @staticmethod
    def _key(v):
        if isinstance(v, Scalar) and not v.is_const:
            return ("s", v.id)
        if isinstance(v, Vec):
            return ("v", v.id)
        if isinstance(v, FVec):
            return ("f", v.id)
        return None

    def _liveness(self, flat):
        last = {}
        for i, (kind, op) in enumerate(flat):
            if kind != "op":
                continue
            for v in (op.a, op.b, op.c):
                k = self._key(v)
                if k is not None:
                    last[k] = i
        # 循环变量活到循环结束；运行期边界（Scalar）也活到循环结束
        for i, (kind, op) in enumerate(flat):
            if kind == "end":
                for v in (op.dst, op.imm):
                    k = self._key(v)
                    if k is not None:
                        last[k] = max(last.get(k, i), i)
        # ol.local 钉住：永不回收
        for k in self.b.pinned:
            last[k] = len(flat) + 1
        return last

    def _alloc(self, v):
        k = self._key(v)
        if k is None or k in self.sreg_map or k in self.vreg_map:
            return
        if k[0] == "s":
            if not self.free_s:
                raise CompileError("标量寄存器不够（活跃值超过 12 个）")
            self.sreg_map[k] = self.free_s.pop(0)
        else:                       # "v" 和 "f" 共用向量寄存器池
            if not self.free_v:
                raise CompileError("向量寄存器不够（活跃值超过 29 个）")
            self.vreg_map[k] = self.free_v.pop(0)

    def _free_after(self, idx):
        for k, lu in list(self.last_use.items()):
            if lu == idx:
                if k[0] == "s":
                    reg = self.sreg_map.pop(k, None)
                    if reg:
                        self.free_s.append(reg)
                else:
                    reg = self.vreg_map.pop(k, None)
                    if reg:
                        self.free_v.append(reg)

    # -- 基础设施 --------------------------------------------------------
    def line(self, s=""):
        self.lines.append(s)

    def label(self, prefix="L"):
        self.lbl += 1
        return f".L{prefix}{self.lbl}"

    def _assign_bases(self):
        names = list(self.b.buffers)
        if len(names) > len(BASE_POOL):
            raise CompileError(f"buffer 太多（{len(names)} > {len(BASE_POOL)}）")
        for name, reg in zip(names, BASE_POOL):
            self.bases[name] = reg

    def vreg(self, v):
        if isinstance(v, Vec):
            return self.vreg_map[("v", v.id)]
        if isinstance(v, FVec):
            return self.vreg_map[("f", v.id)]
        raise CompileError(f"期望向量值，收到 {v!r}")

    def sreg(self, s):
        if isinstance(s, Scalar):
            if s.is_const:
                raise CompileError("常量没有寄存器")
            return self.sreg_map[("s", s.id)]
        raise CompileError(f"期望标量值，收到 {s!r}")

    # -- 地址 ------------------------------------------------------------
    def _byte_off(self, buf: Buffer, off):
        """返回常量字节偏移；off 不是常量时返回 None。"""
        if isinstance(off, Scalar):
            if not off.is_const:
                return None
            o = int(off.const)
        elif isinstance(off, int):
            o = off
        else:
            return None
        return o * buf.elem_bytes

    def _addr(self, buf: Buffer, off, dst="t1", vector=False):
        """把 buffer+off 的地址算好；返回 (base_reg, disp) 供 lw/sw/vle 直接使用。

        vector=True 时：`vle8.v` / `vse8.v` 是 unit-stride 形式，没有偏移字段，
        所以非零偏移必须先把地址算进寄存器（返回 disp 恒为 0）。
        """
        base = self.bases[buf.name]
        bo = self._byte_off(buf, off)
        if bo is not None:
            if bo == 0:
                return base, 0
            if not vector and -2048 <= bo < 2048:
                return base, bo
            self.line(f"    li {dst}, {bo}")
            self.line(f"    add {dst}, {base}, {dst}")
            return dst, 0
        # 寄存器偏移
        reg = self.sreg(off)
        if buf.elem_bytes == 4:
            self.line(f"    slli {dst}, {reg}, 2")
            self.line(f"    add {dst}, {base}, {dst}")
        else:
            self.line(f"    add {dst}, {base}, {reg}")
        return dst, 0

    # -- 标量操作数 ------------------------------------------------------
    def _sval(self, v, tmp="t2"):
        """把标量操作数落到寄存器（常量装进 tmp）。"""
        if isinstance(v, Scalar):
            if v.is_const:
                self.line(f"    li {tmp}, {int(v.const)}")
                return tmp
            return self.sreg(v)
        if isinstance(v, int):
            self.line(f"    li {tmp}, {v}")
            return tmp
        raise CompileError(f"期望标量操作数，收到 {v!r}")

    def _vval(self, v, tmp="v31"):
        """把向量操作数落到向量寄存器（常量广播进 tmp）。"""
        if isinstance(v, Vec):
            return self.vreg(v)
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        reg = self._sval(v, tmp="t2")
        self.line(f"    vmv.v.x {tmp}, {reg}")
        return tmp

    # -- 指令 ------------------------------------------------------------
    def op(self, op: Op):
        fn = getattr(self, "op_" + op.kind, None)
        if fn is None:
            raise CompileError(f"未实现的 IR 指令: {op.kind}")
        fn(op)

    def op_vle8(self, op):
        buf = self.b.lookup(op.buf)
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        base, disp = self._addr(buf, op.off, vector=True)
        self.line(f"    vle8.v {self.vreg(op.dst)}, {disp}({base})")

    def op_vse8(self, op):
        buf = self.b.lookup(op.buf)
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        base, disp = self._addr(buf, op.off, vector=True)
        self.line(f"    vse8.v {self.vreg(op.a)}, {disp}({base})")

    def op_lw(self, op):
        buf = self.b.lookup(op.buf)
        base, disp = self._addr(buf, op.off)
        self.line(f"    lw {self.sreg(op.dst)}, {disp}({base})")

    def op_sw(self, op):
        buf = self.b.lookup(op.buf)
        src = self._sval(op.a)
        base, disp = self._addr(buf, op.off)
        self.line(f"    sw {src}, {disp}({base})")

    def op_vle32(self, op):
        """float32 向量载入（4 lane）。"""
        buf = self.b.lookup(op.buf)
        self.line("    vsetivli t0, 4, e32, m1, tu, ma")
        base, disp = self._addr(buf, op.off, vector=True)
        self.line(f"    vle32.v {self.vreg(op.dst)}, {disp}({base})")

    def _fconst_label(self, value):
        """把一个 float32 常量登记到 .data 里，返回标签。"""
        import struct
        bits = struct.unpack("<I", struct.pack("<f", float(value)))[0]
        for lbl, b in self.fconsts:
            if b == bits:
                return lbl
        lbl = f"fconst{len(self.fconsts)}"
        self.fconsts.append((lbl, bits))
        return lbl

    def op_quant(self, op):
        """float32 向量 → int8 向量：vfdiv.vf → vfcvt.rtz.x.f.v → vnclip.wx ×2。"""
        lbl = self._fconst_label(op.imm)
        vsrc = self.vreg(op.a)
        vd = VEC_TMP[0]
        self.line(f"    la t1, {lbl}")
        self.line("    flw ft0, 0(t1)")
        self.line("    vsetivli t0, 4, e32, m1, tu, ma")
        self.line(f"    vfdiv.vf {vd}, {vsrc}, ft0")
        self.line(f"    vfcvt.rtz.x.f.v {vd}, {vd}")
        self.line("    vsetivli t0, 4, e16, m1, tu, ma")
        self.line(f"    vnclip.wx {vd}, {vd}, x0")
        self.line("    vsetivli t0, 4, e8, m1, tu, ma")
        self.line(f"    vnclip.wx {vd}, {vd}, x0")
        self.line(f"    vmv.v.v {self.vreg(op.dst)}, {vd}")

    def op_vdot(self, op):
        vd = VEC_TMP[0]
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        self.line(f"    vdot.vv {vd}, {self.vreg(op.a)}, {self.vreg(op.b)}")
        self.line("    vsetivli t0, 1, e32, m1, tu, ma")
        self.line(f"    vmv.x.s {self.sreg(op.dst)}, {vd}")

    def _dual(self, op, mnemonic):
        vd = VEC_TMP[0]
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        self.line(f"    {mnemonic} {vd}, {self.vreg(op.a)}, {self.vreg(op.b)}")
        self.line("    vsetivli t0, 1, e32, m1, tu, ma")
        self.line(f"    vmv.x.s {self.sreg(op.dst)}, {vd}")
        self.line(f"    vslidedown.vi {vd}, {vd}, 1")
        self.line(f"    vmv.x.s {self.sreg(op.c)}, {vd}")

    def op_vdot4x2(self, op):
        self._dual(op, "vdot4x2.vv")

    def op_vtdot(self, op):
        self._dual(op, "vtdot.vv")

    def op_vsum(self, op):
        # vdot(v, ones) —— 8 个 int8 lane 求和
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        self.line(f"    vmv.v.i {VEC_TMP[0]}, 1")
        self.line(f"    vdot.vv {VEC_TMP[1]}, {self.vreg(op.a)}, {VEC_TMP[0]}")
        self.line("    vsetivli t0, 1, e32, m1, tu, ma")
        self.line(f"    vmv.x.s {self.sreg(op.dst)}, {VEC_TMP[1]}")

    def op_vconst(self, op):
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        reg = self._sval(op.imm)
        self.line(f"    vmv.v.x {self.vreg(op.dst)}, {reg}")

    def _vbin(self, op, mnemonic):
        ra = self._vval(op.a, VEC_TMP[0])
        rb = self._vval(op.b, VEC_TMP[1])
        self.line("    vsetivli t0, 16, e8, m1, tu, ma")
        self.line(f"    {mnemonic} {self.vreg(op.dst)}, {ra}, {rb}")

    def op_vadd(self, op):
        self._vbin(op, "vadd.vv")

    def op_vsub(self, op):
        self._vbin(op, "vsub.vv")

    def op_vmul(self, op):
        self._vbin(op, "vmul.vv")

    def op_vmax(self, op):
        self._vbin(op, "vmax.vv")

    def _sbin(self, op, mnemonic, immediate=None):
        rd = self.sreg(op.dst)
        ra = self._sval(op.a, "t2")
        # 常量右操作数可用立即数形式
        if immediate and isinstance(op.b, Scalar) and op.b.is_const:
            imm = int(op.b.const)
            if -2048 <= imm < 2048:
                self.line(f"    {immediate} {rd}, {ra}, {imm}")
                return
        rb = self._sval(op.b, "t2")
        self.line(f"    {mnemonic} {rd}, {ra}, {rb}")

    def op_sadd(self, op):
        self._sbin(op, "add", "addi")

    def op_ssub(self, op):
        self._sbin(op, "sub", "addi")

    def op_smul(self, op):
        self._sbin(op, "mul")

    def op_smov(self, op):
        rd = self.sreg(op.dst)
        if isinstance(op.a, Scalar) and op.a.is_const:
            self.line(f"    li {rd}, {int(op.a.const)}")
        elif isinstance(op.a, int):
            self.line(f"    li {rd}, {op.a}")
        else:
            self.line(f"    mv {rd}, {self._sval(op.a, 't2')}")

    def op_smax(self, op):
        rd = self.sreg(op.dst)
        ra = self._sval(op.a, "t2")
        rb = self._sval(op.b, "t2")
        lbl = self.label("max")
        self.line(f"    mv {rd}, {ra}")
        self.line(f"    bge {ra}, {rb}, {lbl}")
        self.line(f"    mv {rd}, {rb}")
        self.line(f"{lbl}:")

    # -- 打印 ------------------------------------------------------------
    def _emit_char(self, char_reg="t4"):
        """把一个字符（在 char_reg 里）输出到控制台。

        spike：HTIF bcd 控制台（device 1 cmd 1，`tohost=(1<<56)|(1<<48)|ch`），
               写后轮询 `tohost` 直到被宿主清零。
        nemu ：UART16550 MMIO `0x310b0000`，一条 `sb` 即可。
        """
        if self.target == "nemu":
            self.line(f"    sb {char_reg}, 0({TOHOST_REG})")
            return
        lbl = self.label("h")
        self.line(f"    li t5, 0x0101000000000000")
        self.line(f"    or t5, t5, {char_reg}")
        self.line(f"    sd t5, 0({TOHOST_REG})")
        self.line(f"{lbl}:")
        self.line(f"    ld t5, 0({TOHOST_REG})")
        self.line(f"    bnez t5, {lbl}")

    def _emit_hex(self, nchars):
        """把 t2 里的值按 nchars 个十六进制字符打印（每字符一次 HTIF 写）。"""
        for i in range(nchars):
            sh = (nchars - 1 - i) * 4
            if sh:
                self.line(f"    srli t3, t2, {sh}")
            else:
                self.line("    mv t3, t2")
            self.line("    andi t3, t3, 0xf")
            self.line(f"    add t3, t3, {HEX_REG}")
            self.line("    lbu t4, 0(t3)")
            self._emit_char("t4")
        self.line("    li t4, 10")
        self._emit_char("t4")

    def emit_prints(self):
        if self.target == "spike":
            return self.emit_prints_batch()
        return self.emit_prints_chars()

    def emit_prints_batch(self):
        """spike：每行先在内存里拼好十六进制字符串，再用 HTIF syscall write 一次写出。

        比逐字符（每字符一次 tohost 往返）快很多：一个 N 元素 buffer 从 N*9 次往返降到 1 次。
        """
        for name in self.b.stored:
            buf = self.b.lookup(name)
            base = self.bases[name]
            nchars = 8 if buf.dtype == "int32" else 2
            self.line("    la a0, hexbuf")            # 写指针
            for i in range(buf.n):
                bo = i * buf.elem_bytes
                if bo < 2048:
                    if buf.dtype == "int32":
                        self.line(f"    lw t2, {bo}({base})")
                    else:
                        self.line(f"    lbu t2, {bo}({base})")
                else:
                    self.line(f"    li t1, {bo}")
                    self.line(f"    add t1, {base}, t1")
                    self.line("    lw t2, 0(t1)" if buf.dtype == "int32" else "    lbu t2, 0(t1)")
                for j in range(nchars):
                    sh = (nchars - 1 - j) * 4
                    if sh:
                        self.line(f"    srli t3, t2, {sh}")
                    else:
                        self.line("    mv t3, t2")
                    self.line("    andi t3, t3, 0xf")
                    self.line(f"    add t3, t3, {HEX_REG}")
                    self.line("    lbu t3, 0(t3)")
                    self.line("    sb t3, 0(a0)")
                    self.line("    addi a0, a0, 1")
            self.line("    li t3, 10")
            self.line("    sb t3, 0(a0)")
            self.line("    addi a0, a0, 1")
            # 长度 = a0 - hexbuf
            self.line("    la t4, hexbuf")
            self.line("    sub t0, a0, t4")
            self._emit_syscall_write()

    def _emit_syscall_write(self):
        """HTIF syscall 64（write）：magicmem[0]=64, [1]=1(stdout), [2]=buf, [3]=len。"""
        lbl = self.label("sys")
        self.line("    la t1, htif_syscall")
        self.line("    li t2, 64")
        self.line("    sd t2, 0(t1)")
        self.line("    li t2, 1")
        self.line("    sd t2, 8(t1)")
        self.line("    la t2, hexbuf")
        self.line("    sd t2, 16(t1)")
        self.line("    sd t0, 24(t1)")
        self.line(f"    sd t1, 0({TOHOST_REG})")
        self.line(f"{lbl}:")
        self.line(f"    ld t2, 0({TOHOST_REG})")
        self.line(f"    bnez t2, {lbl}")

    def emit_prints_chars(self):
        for name in self.b.stored:
            buf = self.b.lookup(name)
            base = self.bases[name]
            n = buf.n
            nchars = 8 if buf.dtype == "int32" else 2
            for i in range(n):
                bo = i * buf.elem_bytes
                if bo < 2048:
                    if buf.dtype == "int32":
                        self.line(f"    lw t2, {bo}({base})")
                    else:
                        self.line(f"    lbu t2, {bo}({base})")
                else:
                    self.line(f"    li t1, {bo}")
                    self.line(f"    add t1, {base}, t1")
                    if buf.dtype == "int32":
                        self.line("    lw t2, 0(t1)")
                    else:
                        self.line("    lbu t2, 0(t1)")
                self._emit_hex(nchars)

    # -- 数据 ------------------------------------------------------------
    def emit_data(self):
        self.line()
        self.line("    .section .rodata")
        self.line("hexdigits:")
        self.line(f'    .ascii "{HEXDIGITS}"')
        for name, buf in (self.b.buffers.items() if self.emit_buffer_data else []):
            self.line()
            self.line("    .section .data")
            self.line("    .balign 16")
            self.line(f"buf_{name}:")
            data = buf.data
            if data is None:
                vals = [0] * buf.n
            else:
                vals = list(data.reshape(-1))
            if not vals:
                self.line("    .zero 8")
            elif buf.dtype == "float32":
                import struct
                for i in range(0, len(vals), 4):
                    chunk = vals[i:i + 4]
                    bits = [struct.unpack("<I", struct.pack("<f", float(v)))[0] for v in chunk]
                    self.line("    .word " + ", ".join(str(b) for b in bits))
            elif buf.dtype == "int32":
                for i in range(0, len(vals), 8):
                    chunk = vals[i:i + 8]
                    self.line("    .word " + ", ".join(str(int(v)) for v in chunk))
            else:
                for i in range(0, len(vals), 16):
                    chunk = vals[i:i + 16]
                    self.line("    .byte " + ", ".join(str(int(v) & 0xFF) for v in chunk))
        for lbl, bits in self.fconsts:
            self.line()
            self.line("    .section .data")
            self.line("    .balign 4")
            self.line(f"{lbl}:")
            self.line(f"    .word {bits}")
        if self.external_call:
            self.line()
            self.line("    .section .data")
            self.line("    .balign 16")
            self.line("vdotlang_stack:")
            self.line("    .zero 4096")
            self.line("vdotlang_stack_top:")
        if self.target == "spike":
            self.line()
            self.line("    .section .data")
            self.line("    .balign 16")
            self.line("hexbuf:")
            self.line(f"    .zero {self.hexbuf_size}")
            self.line("    .balign 16")
            self.line("htif_syscall:")
            self.line("    .zero 64")
            self.line()
            self.line('    .section .tohost,"aw",@progbits')
            self.line("    .align 6")
            self.line("    .globl tohost")
            self.line("tohost: .dword 0")
            self.line("    .align 6")
            self.line("    .globl fromhost")
            self.line("fromhost: .dword 0")

    # -- 主流程 ----------------------------------------------------------
    def generate(self) -> str:
        self.line("    .section .text.init, \"ax\", @progbits")
        self.line("    .globl _start")
        self.line("_start:")
        self.line("    li t0, 0x2200")
        self.line("    csrrs x0, mstatus, t0")
        if self.target == "nemu":
            self.line(f"    lui {TOHOST_REG}, 0x310b0")      # UART16550 MMIO
        else:
            self.line(f"    la {TOHOST_REG}, tohost")
        self.line(f"    la {HEX_REG}, hexdigits")
        for name, reg in self.bases.items():
            self.line(f"    la {reg}, buf_{name}")
        if self.external_call:
            # LLVM 生成的函数会用 sp（alloca / 调用约定），给一个栈
            self.line("    la sp, vdotlang_stack_top")
            self.line(f"    call {self.external_call}")
        loop_stack = []
        for i, (kind, op) in enumerate(self.flat if not self.external_call else []):
            if kind == "op":
                self._alloc(op.dst)
                if op.kind in ("vdot4x2", "vtdot"):
                    self._alloc(op.c)
                self.op(op)
                self._free_after(i)
            elif kind == "begin":
                self._alloc(op.dst)
                reg = self.sreg(op.dst)
                lbl = self.label("loop")
                self.line(f"    li {reg}, 0")
                self.line(f"{lbl}:")
                loop_stack.append((lbl, reg, op.imm))
            else:                      # end
                lbl, reg, count = loop_stack.pop()
                self.line(f"    addi {reg}, {reg}, 1")
                if isinstance(count, int):
                    self.line(f"    li t0, {count}")
                    self.line(f"    blt {reg}, t0, {lbl}")
                else:                  # 运行期边界：count 是 Scalar 的寄存器
                    self.line(f"    blt {reg}, {self.sreg(count)}, {lbl}")
                self._free_after(i)
        self.emit_prints()
        if self.target == "nemu":
            self.line("    li a0, 0")                 # 退出码 0
            self.line("    .word 0x0000006B")         # nemu_trap
        else:
            self.line("    li t0, 1")
            self.line(f"    sd t0, 0({TOHOST_REG})")
            lbl = self.label("halt")
            self.line(f"{lbl}:")
            self.line(f"    j {lbl}")
        self.emit_data()
        return "\n".join(self.lines) + "\n"


def lower(builder: Builder, target: str = "spike") -> str:
    """把 trace 出来的 IR 降成完整汇编文本（target: "spike" 走 HTIF，"nemu" 走 UART）。"""
    return AsmGen(builder, target=target).generate()
