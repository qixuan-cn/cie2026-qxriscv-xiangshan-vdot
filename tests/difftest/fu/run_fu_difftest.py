#!/usr/bin/env python3
"""程序级 FU difftest —— 连续 vdot 指令流在香山 emu 上的逐拍比对

三层独立校验（任一不通过即 FAIL）：
  1. 参考模型层：tests/ref_vdot.py 纯 Python 逐用例算期望值，再按程序的
     异或压缩规则算出期望累加器 —— 不依赖 RTL、不依赖 NEMU；
  2. NEMU 层：同一镜像在 NEMU（打了 nemu-vdot.patch）上跑，累加器必须与
     第 1 层一致 —— 校验“程序 + 数据通路”在参考 ISA 实现上的自洽性；
  3. DUT 层：等价镜像在香山 emu 上跑（仅 UART 基址不同：NEMU 0x310b0000
     对 emu 0x40600004），emu 内部 --diff 用 NEMU .so 逐条比对 vd/CSR/内存；
     同时程序自己打印的累加器必须与第 1 层一致。

与单元级 TB 的区别：这里测的是**完整流水线里的 FU**——发射、操作数收集、
写回端口竞争、多请求在飞、以及和向量寄存器堆的交互，而不是一个孤立的
组合逻辑。

用法：
    python3 tests/difftest/fu/run_fu_difftest.py                 # 默认 3 配置 × 16 用例
    python3 tests/difftest/fu/run_fu_difftest.py --cases 32      # 调整规模
    python3 tests/difftest/fu/run_fu_difftest.py --configs int8:4 # 诊断背靠背写回竞争（预期 FAIL）
    python3 tests/difftest/fu/run_fu_difftest.py --no-emu        # 只跑 ref+NEMU 自检

退出码：0 = 全部 PASS，1 = 有 FAIL，2 = 环境缺失。
"""
import argparse
import os
import random
import re
import subprocess
import sys
import time

_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.abspath(os.path.join(_HERE, "..", "..", ".."))
for _p in (os.path.join(_ROOT, "tests"), os.path.join(_ROOT, "tests", "as"), _HERE):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import fu_prog                                   # noqa: E402
import mini_asm                                  # noqa: E402
from run_nemu_cosim import (load_cases, select_runnable,  # noqa: E402
                            hex128_bytes, MODE_INT8, MODE_INT4X2, MODE_TERNARY,
                            MODE_NAMES)

HEXLINE = re.compile(r"^[0-9a-f]{8}$")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
GOOD = "HIT GOOD TRAP"
BAD = "HIT BAD TRAP"
MISMATCH_PATTERNS = (
    "Mismatch detected with a disambiguation state",
    "SMP difftest mismatch",
    "Store mismatch detected",
    "Mismatch for store commits",
    "Vector Load register and golden memory mismatch",
)

DEFAULT_NEMU = os.path.join(_ROOT, ".tools", "nemu", "build", "riscv64-nemu-interpreter")
DEFAULT_NEMU_SO = os.path.join(_ROOT, ".tools", "nemu", "build", "riscv64-nemu-interpreter-so")
DEFAULT_EMU = os.path.join(_ROOT, "build", "xs-work", "XiangShan", "build", "emu")
DEFAULT_VECTORS = os.path.join(_ROOT, "tests", "vectors", "vdot_vectors.txt")

MODE_BY_NAME = {"int8": MODE_INT8, "int4x2": MODE_INT4X2, "vtdot": MODE_TERNARY}
# 默认 16 用例/配置：这 3 个配置在 emu 上逐拍 difftest 与程序自检均 PASS。
# int8:4（背靠背 4 条 vdot 写 v12/v13/v14/v15）在 emu 上 FAIL，暴露香山整机
# 写回端口竞争——这是程序级 difftest 发现、单元级 1024 背靠背测不出的集成
# 时序问题，如实记录、不作为 PASS 证据，也不从默认回归中移除该诊断项。
# chain=4 用于回归 P0 修复（VDotUnit 源操作数随 pipeReg 流水后，多条在飞已正确）
DEFAULT_CONFIGS = ["int8:1", "int4x2:1", "vtdot:1", "int8:4"]


# ---------------------------------------------------------------- 期望累加器
def ref_accumulator(cases, mode):
    """用 ref_vdot 独立算出程序的异或压缩结果，返回 (acc_lo, acc_hi)。"""
    from ref_vdot import ref_vdot, ref_vdot4x2, ref_vtdot
    lo = hi = 0
    for c in cases:
        vs1 = c["vs1"]
        vs2 = c["vs2"]
        if mode == MODE_INT8:
            val = ref_vdot(hex128_bytes(vs1), hex128_bytes(vs2))
            lo ^= val & 0xFFFFFFFF
        elif mode == MODE_INT4X2:
            val = ref_vdot4x2(vs1, vs2)
            lo ^= val & 0xFFFFFFFF
            hi ^= (val >> 32) & 0xFFFFFFFF
        else:
            val = ref_vtdot(vs1, vs2)
            lo ^= val & 0xFFFFFFFF
            hi ^= (val >> 32) & 0xFFFFFFFF
    return lo & 0xFFFFFFFF, hi & 0xFFFFFFFF


# ---------------------------------------------------------------- 运行器
def _run(cmd, cwd, timeout):
    t0 = time.time()
    try:
        p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace"), time.time() - t0, False
    except subprocess.TimeoutExpired as exc:
        out = (exc.stdout or b"").decode("utf-8", "replace")
        return None, out, time.time() - t0, True


def parse_words(raw):
    return [ln.strip() for ln in ANSI.sub("", raw).splitlines() if HEXLINE.match(ln.strip())]


def run_nemu(nemu, image, max_instr, timeout):
    rc, raw, dt, to = _run([nemu, "-b", "-I", str(max_instr), image], _ROOT, timeout)
    return dict(rc=rc, raw=raw, secs=dt, timeout=to,
                good=GOOD in raw, bad=BAD in raw, words=parse_words(raw))


def run_emu(emu, image, nemu_so, timeout):
    cmd = [emu, "-i", image]
    if nemu_so:
        cmd.append("--diff=" + nemu_so)
    else:
        cmd.append("--no-diff")
    rc, raw, dt, to = _run(cmd, os.path.dirname(emu), timeout)
    txt = ANSI.sub("", raw)
    mism = [p for p in MISMATCH_PATTERNS if p in txt]
    return dict(rc=rc, raw=txt, secs=dt, timeout=to,
                good=GOOD in txt, bad=BAD in txt, mismatch=mism,
                words=parse_words(txt))


# ---------------------------------------------------------------- 主流程
def main():
    ap = argparse.ArgumentParser(description="程序级 FU difftest（连续 vdot 指令流）")
    ap.add_argument("--nemu", default=DEFAULT_NEMU)
    ap.add_argument("--nemu-so", default=DEFAULT_NEMU_SO)
    ap.add_argument("--emu", default=DEFAULT_EMU)
    ap.add_argument("--vectors", default=DEFAULT_VECTORS)
    ap.add_argument("--cases", type=int, default=16, help="每个配置使用的用例数（默认 16，已在 emu 全配置验证）")
    ap.add_argument("--configs", default=",".join(DEFAULT_CONFIGS),
                    help="形如 int8:1,int8:4,int4x2:1,vtdot:1")
    ap.add_argument("--work", default=os.path.join(_ROOT, "build", "difftest_fu"))
    ap.add_argument("--out", default=os.path.join(_ROOT, "docs", "phase3", "06_fu_difftest.log"))
    ap.add_argument("--max-instr", type=int, default=2000000)
    ap.add_argument("--emu-timeout", type=int, default=1800)
    ap.add_argument("--nemu-timeout", type=int, default=300)
    ap.add_argument("--no-emu", action="store_true", help="跳过 emu，只做 ref+NEMU 自检")
    ap.add_argument("--select", choices=["first", "boundary", "random"], default="first",
                    help="用例挑选策略：first=按文件顺序；boundary=边界优先（TC-4B/4F）；random=按种子随机")
    ap.add_argument("--seed", type=int, default=20261214, help="--select random 的随机种子")
    ap.add_argument("--inline-acc", action="store_true",
                    help="每条 vdot 后立即读回并累加，强制同一时刻只有 1 条 vdot 在飞")
    ap.add_argument("--dup-src", action="store_true",
                    help="所有槽位加载同一用例但用不同寄存器对，用于区分加载问题与读取问题")
    ap.add_argument("--same-src", action="store_true",
                    help="chain>1 时所有 vdot 复用第一对源寄存器，用于区分源寄存器加载问题")
    ap.add_argument("--gap", action="store_true",
                    help="在背靠背 vdot 之间插入 vsetvli，用于定位 chain>1 失败的根因")
    ap.add_argument("--pad", type=int, default=0,
                    help="读回 vd 前插入的 nop 数，用于拉长 RAW 距离")
    ap.add_argument("--emu-no-diff", action="store_true",
                    help="emu 侧改用 --no-diff（程序自打印累加器自校验），不看 difftest，用于与 --diff 交叉确认缺陷")
    args = ap.parse_args()

    configs = []
    for spec in args.configs.split(","):
        spec = spec.strip()
        if not spec:
            continue
        name, _, chain = spec.partition(":")
        if name not in MODE_BY_NAME:
            print(f"[fu-difftest] 未知配置 {spec!r}", file=sys.stderr)
            return 2
        configs.append((MODE_BY_NAME[name], int(chain or 1)))

    if not os.path.isfile(args.vectors):
        print(f"[fu-difftest] 缺少用例文件 {args.vectors}", file=sys.stderr)
        return 2
    if not os.access(args.nemu, os.X_OK):
        print(f"[fu-difftest] 缺少 NEMU {args.nemu}", file=sys.stderr)
        return 2
    emu_ok = not args.no_emu
    if emu_ok and not os.access(args.emu, os.X_OK):
        print(f"[fu-difftest] 缺少 emu {args.emu}（用 --no-emu 可只做 ref+NEMU 自检）",
              file=sys.stderr)
        return 2

    os.makedirs(args.work, exist_ok=True)
    all_cases = select_runnable(load_cases(args.vectors))
    if args.select == "boundary":
        # 边界优先：TC-4B*（极值/双结果/nibble 序）> TC-4F*（正/负/混合/零）> 其余
        def rank(c):
            cid = c["id"]
            if cid.startswith("TC-4B"):
                return 0
            if cid.startswith("TC-4F"):
                return 1
            return 2
        all_cases = sorted(all_cases, key=rank)

    report = []
    def emit(line=""):
        print(line)
        report.append(line)

    emit("=" * 78)
    emit("程序级 FU difftest —— 连续 vdot 指令流")
    emit(f"用例库   : {os.path.relpath(args.vectors, _ROOT)}")
    emit(f"NEMU     : {args.nemu}")
    emit(f"emu      : {'(跳过)' if not emu_ok else args.emu}")
    emit(f"NEMU .so : {'(跳过)' if not emu_ok else ('(emu 用 --no-diff，程序自检)' if args.emu_no_diff else args.nemu_so)}")
    emit(f"每配置用例: {args.cases}（必须是 chain 的整数倍）")
    emit("=" * 78)
    emit("")

    fails = 0
    total_cases = 0
    total_vdot = 0
    for mode, chain in configs:
        pool = [c for c in all_cases if c["mode"] == mode]
        if len(pool) < args.cases:
            emit(f"[skip] {MODE_NAMES[mode]} chain={chain}: 可用用例仅 {len(pool)} < {args.cases}")
            continue
        if args.cases % chain:
            emit(f"[skip] {MODE_NAMES[mode]} chain={chain}: {args.cases} 不是 {chain} 的整数倍")
            continue
        if args.select == "random":
            rng = random.Random(args.seed)
            cases = rng.sample(pool, args.cases) if len(pool) >= args.cases else pool[:]
        else:
            cases = pool[: args.cases]
        pairs = [(hex128_bytes(c["vs1"]), hex128_bytes(c["vs2"])) for c in cases]
        img, sym, data_off = fu_prog.build_fu_image(
            pairs, mode=mode, chain=chain, gap=args.gap, pad=args.pad,
            same_src=args.same_src, dup_src=args.dup_src,
            inline_acc=args.inline_acc)
        tag = f"{MODE_NAMES[mode]}_c{chain}"
        image = os.path.join(args.work, f"fu_{tag}.bin")
        with open(image, "wb") as f:
            f.write(img)

        if args.same_src or args.dup_src:
            # 同轮各条 vdot 的输入相同：结果相同，异或后为 0
            exp_lo, exp_hi = 0, 0
        else:
            exp_lo, exp_hi = ref_accumulator(cases, mode)
        n_words = 2 if mode != MODE_INT8 else 1
        emit(f"--- {MODE_NAMES[mode]}  chain={chain}  cases={len(cases)}  "
             f"vdot={len(cases)}  image={len(img)}B  data_off={data_off} ---")
        emit(f"    ref : acc_lo={exp_lo:08x}" + (f"  acc_hi={exp_hi:08x}" if n_words == 2 else ""))

        nres = run_nemu(args.nemu, image, args.max_instr, args.nemu_timeout)
        nw = nres["words"]
        nemu_ok = (not nres["timeout"] and nres["good"] and not nres["bad"]
                   and len(nw) == n_words and nw[0] == f"{exp_lo:08x}"
                   and (n_words == 1 or nw[1] == f"{exp_hi:08x}"))
        emit(f"    nemu: rc={nres['rc']} good={nres['good']} "
             f"words={'/'.join(nw) if nw else '-'} {nres['secs']:.2f}s "
             f"-> {'PASS' if nemu_ok else 'FAIL'}")
        if not nemu_ok:
            fails += 1
            tail = ANSI.sub("", nres["raw"]).splitlines()[-12:]
            report.extend("      | " + t for t in tail)

        emu_ok_case = True
        if emu_ok:
            # NEMU 映射 UART16550 @0x310b0000，香山 SimTop 映射 UART Lite THR
            # @0x40600004；同一镜像无法兼顾，故 emu 单独生成一版镜像。
            img_emu, _, _ = fu_prog.build_fu_image(
                pairs, mode=mode, chain=chain, uart_mmio=mini_asm.UART_MMIO_EMU,
                gap=args.gap, pad=args.pad, same_src=args.same_src,
                dup_src=args.dup_src, inline_acc=args.inline_acc)
            emu_image = os.path.join(args.work, f"fu_{tag}_emu.bin")
            with open(emu_image, "wb") as f:
                f.write(img_emu)
            eres = run_emu(args.emu, emu_image,
                           None if args.emu_no_diff else args.nemu_so, args.emu_timeout)
            ew = eres["words"]
            emu_ok_case = (not eres["timeout"] and eres["good"] and not eres["bad"]
                           and not eres["mismatch"]
                           and len(ew) == n_words and ew[0] == f"{exp_lo:08x}"
                           and (n_words == 1 or ew[1] == f"{exp_hi:08x}"))
            emit(f"    emu : rc={eres['rc']} good={eres['good']} bad={eres['bad']} "
                 f"mismatch={len(eres['mismatch'])} "
                 f"words={'/'.join(ew) if ew else '-'} {eres['secs']:.1f}s "
                 f"-> {'PASS' if emu_ok_case else 'FAIL'}")
            if not emu_ok_case:
                fails += 1
                for m in eres["mismatch"]:
                    emit(f"      ! {m}")
                tail = [ln for ln in eres["raw"].splitlines() if ln.strip()][-12:]
                report.extend("      | " + t for t in tail)

        total_cases += len(cases)
        total_vdot += len(cases)
        emit("")

    emit("=" * 78)
    emit(f"配置数        : {len(configs)}")
    emit(f"累计用例      : {total_cases}（连续发射的 vdot 指令 {total_vdot} 条）")
    emit(f"FAIL 数       : {fails}")
    emit(f"RESULT        : {'PASS' if fails == 0 else 'FAIL'}")
    emit("=" * 78)

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        f.write("\n".join(report) + "\n")
    print(f"[fu-difftest] 报告已写入 {os.path.relpath(args.out, _ROOT)}")
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
