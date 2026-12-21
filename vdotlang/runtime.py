"""vdotlang.runtime —— 参考解释器 + spike 执行 + 结果比对。

两条执行路径：
* `interpret(builder)`   —— numpy 参考解释器，直接执行 IR
* `run_spike(builder, asm)` —— 汇编 → GNU as → ld → spike，读回 HTIF 控制台输出

参考解释器与 spike 结果应逐位一致（`Result.match`）。
"""
from __future__ import annotations

import os
import subprocess
import sys

import numpy as np

from .ir import Builder, CompileError, FVec, Scalar, Vec

VL = 16                      # VLEN=128 → vint8m1 = 16 个 int8


# --------------------------------------------------------------------- 工具
def _wrap32(x):
    x &= 0xFFFFFFFF
    return x - (1 << 32) if x & (1 << 31) else x


def _sext8(b):
    b &= 0xFF
    return b - 0x100 if b & 0x80 else b


def _sext4(n):
    n &= 0xF
    return n - 0x10 if n & 0x8 else n


def _root():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _tool(name, default):
    return os.environ.get(name, default)


def _spike_paths():
    root = _root()
    gas = _tool("GAS", os.path.join(root, ".tools/src/binutils-gdb-gh/build/gas/as-new"))
    spike = _tool("SPIKE", os.path.join(root, ".tools/src/riscv-isa-sim/build/spike"))
    dtc = _tool("DTC", os.path.join(root, ".tools/src/dtc"))
    cc = _tool("CC", os.path.join(root, ".tools/riscv/bin/riscv-none-elf-gcc"))
    ld = os.path.join(root, "tests/spike/link_spike.ld")
    return gas, spike, dtc, cc, ld


# ------------------------------------------------------------ 参考解释器
def interpret(b: Builder):
    """执行 IR，返回 {buffer 名: numpy 数组}（只含被写过的 buffer）。"""
    data = {}
    for name, buf in b.buffers.items():
        n = buf.n
        dt = {"int8": np.int8, "int32": np.int32, "float32": np.float32}[buf.dtype]
        if buf.data is not None:
            arr = np.asarray(buf.data).reshape(-1)
            out = np.zeros(n, dtype=dt)
            m = min(n, arr.size)
            out[:m] = arr[:m].astype(dt)
            data[name] = out
        else:
            data[name] = np.zeros(n, dtype=dt)

    vals = {}          # 值 id -> python 对象（int 或 ndarray）

    def get(v):
        if isinstance(v, Scalar):
            if v.is_const:
                return int(v.const)
            return vals[("s", v.id)]
        if isinstance(v, Vec):
            return vals[("v", v.id)]
        if isinstance(v, FVec):
            return vals[("f", v.id)]
        return int(v)

    def off_val(o):
        return get(o) if isinstance(o, (Scalar, Vec)) else int(o)

    def vget(v):
        """取一个向量操作数（标量会被广播成 16 个 lane）。"""
        g = get(v)
        if isinstance(g, np.ndarray):
            return g.astype(np.int32)
        return np.full(VL, int(g), dtype=np.int32)

    def run(ops):
        for op in ops:
            step(op)

    def step(op):
        k = op.kind
        if k == "loop":
            cnt = int(get(op.imm)) if isinstance(op.imm, Scalar) else int(op.imm)
            for i in range(cnt):
                vals[("s", op.dst.id)] = i
                run(op.body)
            return
        if k == "smov":
            vals[("s", op.dst.id)] = _wrap32(int(get(op.a)))
            return
        if k == "vle32":
            o = off_val(op.off)
            arr = data[op.buf]
            v = np.zeros(4, dtype=np.float32)
            seg = arr[o:o + 4]
            v[:seg.size] = seg
            vals[("f", op.dst.id)] = v
            return
        if k == "quant":
            x = vals[("f", op.a.id)].astype(np.float64)
            scale = float(op.imm)
            q = np.trunc(x / scale)
            q = np.clip(q, -128.0, 127.0).astype(np.int8)
            out = np.zeros(VL, dtype=np.int8)
            out[:4] = q
            vals[("v", op.dst.id)] = out
            return
        if k == "vle8":
            buf = b.lookup(op.buf)
            o = off_val(op.off)
            arr = data[op.buf]
            v = np.zeros(VL, dtype=np.int8)
            seg = arr[o:o + VL]
            v[:seg.size] = seg
            vals[("v", op.dst.id)] = v
        elif k == "vse8":
            buf = b.lookup(op.buf)
            o = off_val(op.off)
            v = get(op.a)
            arr = data[op.buf]
            seg = v[:max(0, min(VL, arr.size - o))]
            arr[o:o + seg.size] = seg.astype(np.int8)
        elif k == "lw":
            o = off_val(op.off)
            vals[("s", op.dst.id)] = _wrap32(int(data[op.buf][o]))
        elif k == "sw":
            o = off_val(op.off)
            data[op.buf][o] = np.int32(_wrap32(int(get(op.a))))
        elif k == "vdot":
            a = vget(op.a)
            bb = vget(op.b)
            s = int(np.dot(a[:8], bb[:8]))
            vals[("s", op.dst.id)] = _wrap32(s)
        elif k in ("vdot4x2", "vtdot"):
            a = get(op.a)
            bb = get(op.b)
            r0 = r1 = 0
            if k == "vdot4x2":
                ab = np.frombuffer(a[:8].tobytes(), dtype=np.uint8)
                bbx = np.frombuffer(bb[:8].tobytes(), dtype=np.uint8)
                for n in range(16):
                    an = _sext4((int(ab[n // 2]) >> (4 * (n % 2))) & 0xF)
                    bn = _sext4((int(bbx[n // 2]) >> (4 * (n % 2))) & 0xF)
                    if n < 8:
                        r0 += an * bn
                    else:
                        r1 += an * bn
            else:
                codes = np.frombuffer(bb[:4].tobytes(), dtype=np.uint8)
                for i in range(16):
                    ai = int(a[i])
                    code = (int(codes[i // 4]) >> (2 * (i % 4))) & 0x3
                    v = ai if code == 1 else (-ai if code == 2 else 0)
                    if i < 8:
                        r0 += v
                    else:
                        r1 += v
            vals[("s", op.dst.id)] = _wrap32(r0)
            vals[("s", op.c.id)] = _wrap32(r1)
        elif k == "vsum":
            a = vget(op.a)
            vals[("s", op.dst.id)] = _wrap32(int(a[:8].sum()))
        elif k == "vconst":
            vals[("v", op.dst.id)] = np.full(VL, int(op.imm), dtype=np.int8)
        elif k in ("vadd", "vsub", "vmul", "vmax"):
            a = vget(op.a)
            bb = vget(op.b)
            if k == "vadd":
                r = a + bb
            elif k == "vsub":
                r = a - bb
            elif k == "vmul":
                r = a * bb
            else:
                r = np.maximum(a, bb)
            vals[("v", op.dst.id)] = r.astype(np.int8)
        elif k in ("sadd", "ssub", "smul", "smax"):
            a = int(get(op.a))
            bb = int(get(op.b))
            if k == "sadd":
                r = a + bb
            elif k == "ssub":
                r = a - bb
            elif k == "smul":
                r = a * bb
            else:
                r = a if a >= bb else bb
            vals[("s", op.dst.id)] = _wrap32(r)
        else:
            raise CompileError(f"解释器未实现: {k}")

    run(b.ops)
    return {name: data[name] for name in b.stored}


# ------------------------------------------------------------ spike 执行
class Result:
    def __init__(self):
        self.ir = []
        self.asm = ""
        self.ref = {}
        self.sim = {}
        self.match = None
        self.log = ""
        self.stats = {}
        self.asm_insns = 0

    def __repr__(self):
        return f"<Result match={self.match} buffers={sorted(self.ref)}>"


def run_spike(b: Builder, asm: str, workdir=None) -> dict:
    gas, spike, dtc, cc, ld = _spike_paths()
    root = _root()
    out = workdir or os.path.join(root, "build", "vdotlang")
    os.makedirs(out, exist_ok=True)
    name = b.fn or "kernel"
    s_path = os.path.join(out, name + ".s")
    o_path = os.path.join(out, name + ".o")
    elf = os.path.join(out, name + ".elf")
    with open(s_path, "w") as f:
        f.write(asm)
    for tool, label in ((gas, "GNU as"), (spike, "spike"), (cc, "riscv-none-elf-gcc")):
        if not os.path.exists(tool):
            raise CompileError(f"缺少工具 {label}: {tool}（可用环境变量覆盖）")
    env = dict(os.environ)
    env["PATH"] = dtc + os.pathsep + env.get("PATH", "")
    subprocess.run([gas, "-march=rv64gcv", "-mabi=lp64d", "-o", o_path, s_path],
                   check=True, capture_output=True, text=True, env=env)
    subprocess.run([cc, "-march=rv64gcv", "-mabi=lp64d", "-nostdlib", "-nostartfiles",
                    f"-Wl,-T,{ld}", "-o", elf, o_path],
                   check=True, capture_output=True, text=True, env=env)
    p = subprocess.run([spike, "--isa=rv64gcv", elf], capture_output=True, text=True,
                       timeout=120, env=env)
    text = p.stdout
    if p.returncode != 0:
        raise CompileError(f"spike 退出码 {p.returncode}\n{text}\n{p.stderr}")
    return _parse_batched(b, text)


def _parse_batched(b: Builder, text: str) -> dict:
    """批量回读：每个被写过的 buffer 一行，行内是定宽十六进制（int32 → 8 字符，int8 → 2 字符）。"""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    res = {}
    li = 0
    for name2 in b.stored:
        buf = b.lookup(name2)
        n = buf.n
        nchars = 8 if buf.dtype == "int32" else 2
        if li >= len(lines):
            raise CompileError(f"spike 输出行不足：还差 buffer {name2}")
        line = lines[li]
        li += 1
        if len(line) != n * nchars:
            raise CompileError(
                f"spike 输出长度不符：{name2} 期望 {n * nchars} 个十六进制字符，拿到 {len(line)}")
        vals = [int(line[k * nchars:(k + 1) * nchars], 16) for k in range(n)]
        if buf.dtype == "int8":
            arr = np.array([_sext8(v & 0xFF) for v in vals], dtype=np.int8)
        else:
            arr = np.array([_wrap32(v) for v in vals], dtype=np.int32)
        res[name2] = arr
    return res


def count_ops(ops, mult: int = 1) -> dict:
    """统计动态 IR 指令条数（循环体按迭代次数展开计数）。"""
    out = {}
    for op in ops:
        if op.kind == "loop":
            # 运行期边界（Scalar）无法静态展开：按「体算一遍」计，并记一个 dynamic_loops
            if isinstance(op.imm, Scalar):
                sub = count_ops(op.body, mult)
                out["dynamic_loops"] = out.get("dynamic_loops", 0) + 1
            else:
                sub = count_ops(op.body, mult * int(op.imm))
            for k, v in sub.items():
                out[k] = out.get(k, 0) + v
        else:
            out[op.kind] = out.get(op.kind, 0) + mult
    return out


def asm_insn_count(asm: str) -> int:
    """数一数汇编里真正的指令行（去掉指令/标签/空行）。"""
    n = 0
    for ln in asm.splitlines():
        t = ln.strip()
        if not t or t.startswith(".") or t.startswith("#") or t.endswith(":"):
            continue
        n += 1
    return n


def run_nemu(b: Builder, asm: str, workdir=None, max_instr: int = 5000000) -> dict:
    """NEMU 后端：汇编 → ld → objcopy 平面镜像 → nemu -b，UART 输出解析。"""
    gas, spike, dtc, cc, ld = _spike_paths()
    root = _root()
    objcopy = os.path.join(root, ".tools/riscv/bin/riscv-none-elf-objcopy")
    nemu = os.environ.get("NEMU", os.path.join(root, ".tools/nemu/build/riscv64-nemu-interpreter"))
    out = workdir or os.path.join(root, "build", "vdotlang")
    os.makedirs(out, exist_ok=True)
    name = (b.fn or "kernel") + "_nemu"
    s_path = os.path.join(out, name + ".s")
    o_path = os.path.join(out, name + ".o")
    elf = os.path.join(out, name + ".elf")
    img = os.path.join(out, name + ".bin")
    with open(s_path, "w") as f:
        f.write(asm)
    for tool, label in ((gas, "GNU as"), (cc, "riscv-none-elf-gcc"), (objcopy, "objcopy"), (nemu, "NEMU")):
        if not os.path.exists(tool):
            raise CompileError(f"缺少工具 {label}: {tool}")
    env = dict(os.environ)
    subprocess.run([gas, "-march=rv64gcv", "-mabi=lp64d", "-o", o_path, s_path],
                   check=True, capture_output=True, text=True, env=env)
    subprocess.run([cc, "-march=rv64gcv", "-mabi=lp64d", "-nostdlib", "-nostartfiles",
                    f"-Wl,-T,{ld}", "-o", elf, o_path],
                   check=True, capture_output=True, text=True, env=env)
    subprocess.run([objcopy, "-O", "binary", elf, img],
                   check=True, capture_output=True, text=True, env=env)
    p = subprocess.run([nemu, "-b", "-I", str(max_instr), img], capture_output=True,
                       text=True, timeout=180, env=env)
    # NEMU 把 UART 输出写到 stderr，日志写到 stdout；两边都扫，只认「整行就是十六进制」的行
    import re as _re
    text = p.stdout + "\n" + p.stderr
    vals = []
    for ln in text.splitlines():
        t = _re.sub(r"\x1b\[[0-9;]*m", "", ln).strip()
        if _re.fullmatch(r"[0-9a-fA-F]{2,8}", t):
            vals.append(int(t, 16))
    return _unpack(b, vals)


def _unpack(b: Builder, vals):
    """把打印出来的十六进制值按 buffer 还原成 numpy 数组。"""
    res = {}
    i = 0
    for name2 in b.stored:
        buf = b.lookup(name2)
        n = buf.n
        chunk = vals[i:i + n]
        i += n
        if len(chunk) != n:
            raise CompileError(f"输出不足：{name2} 需要 {n} 个值，拿到 {len(chunk)}")
        if buf.dtype == "int8":
            arr = np.array([_sext8(v & 0xFF) for v in chunk], dtype=np.int8)
        else:
            arr = np.array([_wrap32(v) for v in chunk], dtype=np.int32)
        res[name2] = arr
    return res


def run_llvm(b: Builder, workdir=None) -> dict:
    """LLVM 后端：IR → llc → 汇编 → as → ld → spike（harness 调 @kernel）。"""
    from .compiler import AsmGen
    from .llvm import lower_llvm
    gas, spike, dtc, cc, ld = _spike_paths()
    root = _root()
    llc = os.environ.get("LLC", os.path.join(root, ".tools/src/llvm-project/build/bin/llc"))
    out = workdir or os.path.join(root, "build", "vdotlang")
    os.makedirs(out, exist_ok=True)
    name = b.fn or "kernel"
    ll = os.path.join(out, name + "_llvm.ll")
    ks = os.path.join(out, name + "_llvm.s")
    hs = os.path.join(out, name + "_harness.s")
    ko = os.path.join(out, name + "_llvm.o")
    ho = os.path.join(out, name + "_harness.o")
    elf = os.path.join(out, name + "_llvm.elf")
    for tool, label in ((llc, "llc"), (gas, "GNU as"), (cc, "riscv-none-elf-gcc"), (spike, "spike")):
        if not os.path.exists(tool):
            raise CompileError(f"缺少工具 {label}: {tool}")
    with open(ll, "w") as f:
        f.write(lower_llvm(b, name="kernel"))
    subprocess.run([llc, "-mtriple=riscv64", "-mattr=+m,+v,+xcievdot", "-code-model=medium",
                    "-filetype=asm", "-o", ks, ll],
                   check=True, capture_output=True, text=True)
    harness = AsmGen(b, target="spike", external_call="kernel", emit_buffer_data=False).generate()
    with open(hs, "w") as f:
        f.write(harness)
    env = dict(os.environ)
    env["PATH"] = dtc + os.pathsep + env.get("PATH", "")
    for src, obj in ((ks, ko), (hs, ho)):
        subprocess.run([gas, "-march=rv64gcv", "-mabi=lp64d", "-o", obj, src],
                       check=True, capture_output=True, text=True, env=env)
    subprocess.run([cc, "-march=rv64gcv", "-mabi=lp64d", "-nostdlib", "-nostartfiles",
                    f"-Wl,-T,{ld}", "-o", elf, ko, ho],
                   check=True, capture_output=True, text=True, env=env)
    p = subprocess.run([spike, "--isa=rv64gcv", elf], capture_output=True, text=True,
                       timeout=120, env=env)
    if p.returncode != 0:
        raise CompileError(f"spike(LLVM 后端) 退出码 {p.returncode}\n{p.stdout}\n{p.stderr}")
    return _parse_batched(b, p.stdout)


def run_kernel(b: Builder, backend: str = "spike") -> Result:
    from .compiler import lower
    r = Result()
    r.ir = list(b.ops)
    r.stats = count_ops(b.ops)
    r.ref = interpret(b)
    if backend in ("spike", "sim", "all"):
        r.asm = lower(b, target="spike")
        r.asm_insns = asm_insn_count(r.asm)
        r.sim = run_spike(b, r.asm)
    elif backend == "nemu":
        r.asm = lower(b, target="nemu")
        r.asm_insns = asm_insn_count(r.asm)
        r.sim = run_nemu(b, r.asm)
    elif backend == "llvm":
        from .llvm import lower_llvm
        r.asm = lower_llvm(b, name="kernel")
        r.asm_insns = asm_insn_count(r.asm)
        r.sim = run_llvm(b)
    elif backend == "ref":
        r.sim = r.ref
    else:
        raise CompileError(f"未知 backend: {backend}")
    r.match = all(np.array_equal(r.ref[k], r.sim[k]) for k in r.ref) and set(r.ref) == set(r.sim)
    return r
