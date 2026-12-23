#!/usr/bin/env python3
"""gen_td_project.py —— 生成安路 TD 可直接综合的工程（build/td_anlogic/ 或 build/td_anlogic_mlp/）。

背景：rtl/verilog/VDot.v 是 SystemVerilog，TD（实测 5.6.4）直接综合有 3 个坑：
  1) .v 默认按 Verilog-2000 解析 → SV 语法报错。解决：副本改名 VDot.sv，
     工程模板里按 System_Verilog 分组加入。
  2) TD 的 SV 前端在 `default_nettype none` 下要求输入端口显式 net 类型：
     `input logic` 报 "net type must be explicitly specified"。解决：副本中
     把输入端口的 `input logic` 改为 `input wire`（仅端口声明，语义不变）。
  3) ADC 把 led_rgb[0] 放在 P67，而 P67 默认是 PROGRAM_B 专用引脚。解决：
     工程模板 Device_Settings 里设 program_b=gpio（与板卡例程 test.al 一致）。

两个变体（--variant）：
  vdot（默认）  vdot_anlogic_top：24 条向量自检（Phase A，已上板通过）
  mlp           vdot_mlp_top   ：2 层 MLP 推理（Phase C）
  console       vdot_console_top：交互式串口调试控制台（终端里喂向量调 vdot）
  core          vdot_soc_top    ：Phase B 迷你 RISC-V 核执行 vdot 程序（取指-译码-执行）

本脚本只做「生成副本 + 摆好工程」，不改仓库内任何源文件：
  - 从 rtl/verilog/VDot.v 生成 TD 版 VDot.sv（仅输入端口 logic→wire）
  - 复制 fpga/anlogic 的顶层/ROM/UART/约束/工程模板/flow 脚本到构建目录
  - 把工程模板 .al 的 Path 属性改写为实际构建目录
  - 把 build_td.tcl / download_td.tcl 里的工程名换成该变体的

用法：
  python3 fpga/anlogic/gen_td_project.py [--variant vdot|mlp|console|core] [输出目录]
  # 默认输出 <repo>/build/td_anlogic（或 build/td_anlogic_mlp）

随后（Windows，TD 5.6 为例）：
  cd build/td_anlogic
  "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl
  # 产出 vdot_td_Runs/phy_1/vdot_td.bit + 面积/时序报告
"""
import re
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent          # fpga/anlogic
REPO = HERE.parents[1]                          # 仓库根
VDOT_RTL = REPO / "rtl" / "verilog" / "VDot.v"

VARIANTS = {
    "vdot": {
        "al": "vdot_td.al",
        "proj": "vdot_td",
        "out": "td_anlogic",
        "files": [
            "vdot_rom.v", "uart_tx.v", "vdot_anlogic_top.v",
            "vdot_anlogic.adc", "vdot_anlogic.sdc",
            "build_td.tcl", "download_td.tcl", "flash_td.tcl", "capture_uart.py",
        ],
        "expect": "VDOT 24/24 OK",
    },
    "core": {
        "al": "core_td.al",
        "proj": "core_td",
        "out": "td_anlogic_core",
        "files": [
            "vdot_prog_rom.v", "uart_tx.v", "vdot_core.v", "vdot_soc_top.v",
            "vdot_anlogic.adc", "vdot_anlogic.sdc",
            "build_td.tcl", "download_td.tcl", "flash_td.tcl", "capture_uart.py",
        ],
        "expect": "OK",
    },
    "console": {
        "al": "console_td.al",
        "proj": "console_td",
        "out": "td_anlogic_console",
        "files": [
            "uart_rx.v", "uart_tx.v", "vdot_console_top.v",
            "vdot_console.adc", "vdot_anlogic.sdc",
            "build_td.tcl", "download_td.tcl", "flash_td.tcl", "capture_uart.py", "console_send.py",
        ],
        "expect": "R ",
    },
    "mlp": {
        "al": "mlp_td.al",
        "proj": "mlp_td",
        "out": "td_anlogic_mlp",
        "files": [
            "mlp_rom.v", "uart_tx.v", "vdot_mlp_top.v",
            "vdot_anlogic.adc", "vdot_anlogic.sdc",
            "build_td.tcl", "download_td.tcl", "flash_td.tcl", "capture_uart.py",
        ],
        "expect": "MLP ",
    },
}


def fix_input_ports(src: str):
    """把端口声明里的 `input logic` 改成 `input wire`（保持列宽）。

    只动输入端口；模块内部 logic/always_ff 等 SV 语法 TD 5.6 均接受。
    返回 (新文本, 替换处数)。
    """
    n = 0

    def repl(m):
        nonlocal n
        n += 1
        return m.group(0).replace("logic", "wire ")

    out = re.sub(r"\binput\s+logic\b", repl, src)
    return out, n


def main():
    argv = sys.argv[1:]
    variant = "vdot"
    if "--variant" in argv:
        i = argv.index("--variant")
        variant = argv[i + 1]
        del argv[i:i + 2]
    if variant not in VARIANTS:
        sys.exit(f"未知 variant: {variant}（可选 {', '.join(VARIANTS)}）")
    v = VARIANTS[variant]

    out_dir = Path(argv[0]).resolve() if argv else REPO / "build" / v["out"]
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1) TD 版 VDot.sv
    src = VDOT_RTL.read_text(encoding="utf-8")
    fixed, n = fix_input_ports(src)
    if n == 0:
        sys.exit("错误：VDot.v 中未找到 `input logic` 端口声明，请检查上游 RTL 是否已改动")
    (out_dir / "VDot.sv").write_text(fixed, encoding="utf-8", newline="\n")
    print(f"[1/4] VDot.sv 已生成（输入端口 logic→wire 共 {n} 处）")

    # 2) 复制文件（.tcl 里的工程名换成该变体的）
    for name in v["files"]:
        dst = out_dir / name
        if name.endswith(".tcl"):
            txt = (HERE / name).read_text(encoding="utf-8")
            txt = txt.replace("vdot_td", v["proj"])
            dst.write_text(txt, encoding="utf-8", newline="\n")
        else:
            shutil.copy2(HERE / name, dst)
    print(f"[2/4] 已复制 {len(v['files'])} 个文件（顶层/ROM/UART/约束/flow 脚本）")

    # 3) 工程模板 .al：Path + 工程名
    al = out_dir / v["al"]
    shutil.copy2(HERE / v["al"], al)
    txt = al.read_text(encoding="utf-8")
    txt = re.sub(r'Path="[^"]*"', f'Path="{out_dir.as_posix()}"', txt, count=1)
    al.write_text(txt, encoding="utf-8", newline="\n")
    print(f"[3/4] {v['al']} Path 已指向 {out_dir.as_posix()}")

    # 4) 变体信息
    tops = {"vdot": "vdot_anlogic_top", "mlp": "vdot_mlp_top", "console": "vdot_console_top",
          "core": "vdot_soc_top"}
    print(f"[4/4] variant={variant}  top={tops[variant]}  "
          f"proj={v['proj']}  期望串口: {v['expect']}")

    print()
    print("下一步（TD 5.6，Windows 示例）：")
    print(f"  cd {out_dir}")
    print('  "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl')
    print(f"产出：{v['proj']}_Runs/phy_1/{v['proj']}.bit（比特流）+ 面积/时序报告")
    print("上板：接好 AL-Link 与板卡 USB（CH340）后：")
    print('  "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" download_td.tcl')
    print(f"  python capture_uart.py 300 30  # 抓串口，期望 {v['expect']}")


if __name__ == "__main__":
    main()
