#!/usr/bin/env python3
"""build_core_prog.py —— 把 vdot_core_prog.S 汇编成 vdot_prog_rom.v（Phase B）。

流程：
  patched binutils as-new（-march=rv32iv）→ ld（-Ttext=0）→ objcopy -O binary
  → 生成 vdot_prog_rom.v（case 语句 ROM，256 字）
并打印黄金模型算出的期望输出（供 TB 比对）。

用法： python3 fpga/anlogic/build_core_prog.py
"""
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
AS = REPO / ".tools/src/binutils-gdb-gh/build/gas/as-new"
LD = REPO / ".tools/riscv/bin/riscv-none-elf-ld"
OBJCOPY = REPO / ".tools/riscv/bin/riscv-none-elf-objcopy"
BUILD = REPO / "build/anlogic"

sys.path.insert(0, str(REPO / "tests"))
import ref_vdot as R  # noqa: E402


def golden():
    x = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    w = [16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1]
    v1 = sum((b & 0xFF) << (8 * i) for i, b in enumerate(x))
    v2 = sum((b & 0xFF) << (8 * i) for i, b in enumerate(w))
    r0 = R.ref_vdot(x[:8], w[:8])            # vdot.vv（低 32 位）
    r1 = R.ref_vdot4x2(v1, v2)               # vdot4x2.vv
    r2 = R.ref_vtdot(v1, v2)                 # vtdot.vv
    return r0, r1, r2


def main():
    BUILD.mkdir(parents=True, exist_ok=True)
    src = HERE / "vdot_core_prog.S"
    obj = BUILD / "vdot_core_prog.o"
    elf = BUILD / "vdot_core_prog.elf"
    binp = BUILD / "vdot_core_prog.bin"

    subprocess.run([str(AS), "-march=rv32iv", "-mabi=ilp32", "-o", str(obj), str(src)], check=True)
    subprocess.run([str(LD), "-Ttext=0x0", "-e", "_start", "-o", str(elf), str(obj)], check=True)
    subprocess.run([str(OBJCOPY), "-O", "binary", str(elf), str(binp)], check=True)

    data = binp.read_bytes()
    words = [int.from_bytes(data[i:i + 4].ljust(4, b"\0"), "little")
             for i in range(0, len(data), 4)]
    lines = ["// 由 build_core_prog.py 从 vdot_core_prog.S 生成，请勿手改",
             "`default_nettype none", "",
             "module vdot_prog_rom (",
             "    input  wire [7:0]  addr,",
             "    output reg  [31:0] data",
             ");",
             "  always @(*) begin",
             "    case (addr)"]
    for i, w in enumerate(words):
        lines.append(f"      8'd{i}: data = 32'h{w:08x};")
    lines += ["      default: data = 32'h00000013;   // NOP (addi x0,x0,0)",
              "    endcase", "  end", "endmodule", "`default_nettype wire"]
    (HERE / "vdot_prog_rom.v").write_text("\n".join(lines) + "\n")
    print(f"program: {len(words)} words ({len(data)} bytes) -> vdot_prog_rom.v")

    r0, r1, r2 = golden()
    exp = (f"{r0:08X} {r1 & 0xFFFFFFFF:08X} {r2 & 0xFFFFFFFF:08X}\nOK\n")
    print("expected UART output:")
    print(exp, end="")
    (BUILD / "vdot_core_expected.txt").write_text(exp)


if __name__ == "__main__":
    main()
