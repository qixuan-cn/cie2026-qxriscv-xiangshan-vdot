#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成《整体设计答辩_前后端全流程.pptx》。

用法：python3 scripts/make_overall_deck.py
输出：submission_bundle/04_其他材料附件/整体设计答辩_前后端全流程.pptx
"""

import os

from pptx import Presentation
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN
from pptx.util import Inches, Pt

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "submission_bundle", "04_其他材料附件",
                   "整体设计答辩_前后端全流程.pptx")

NAVY = RGBColor(0x17, 0x30, 0x52)
ORANGE = RGBColor(0xD6, 0x84, 0x3C)
DARK = RGBColor(0x20, 0x28, 0x38)
GREY = RGBColor(0x5A, 0x66, 0x78)
WHITE = RGBColor(0xFF, 0xFF, 0xFF)
LIGHT = RGBColor(0xF4, 0xF7, 0xFB)
GREEN = RGBColor(0x1F, 0x7A, 0x46)
FONT = "Microsoft YaHei"


def set_text(tf, text, size=18, color=DARK, bold=False, align=PP_ALIGN.LEFT):
    tf.clear()
    p = tf.paragraphs[0]
    p.alignment = align
    run = p.add_run()
    run.text = text
    run.font.size = Pt(size)
    run.font.bold = bold
    run.font.color.rgb = color
    run.font.name = FONT


def add_title(prs, title, subtitle=""):
    slide = prs.slides.add_slide(prs.slide_layouts[6])
    bg = slide.shapes.add_shape(1, 0, 0, prs.slide_width, Inches(1.55))
    bg.fill.solid()
    bg.fill.fore_color.rgb = NAVY
    bg.line.fill.background()
    tb = slide.shapes.add_textbox(Inches(0.55), Inches(0.28), Inches(12.2), Inches(0.8))
    set_text(tb.text_frame, title, 28, WHITE, True)
    if subtitle:
        tb2 = slide.shapes.add_textbox(Inches(0.57), Inches(1.02), Inches(12.0), Inches(0.45))
        set_text(tb2.text_frame, subtitle, 13, RGBColor(0xC8, 0xD6, 0xEA))
    return slide


def add_bullets(slide, items, left=0.65, top=1.85, width=12.0, size=18, gap=0.12):
    tb = slide.shapes.add_textbox(Inches(left), Inches(top), Inches(width), Inches(5.2))
    tf = tb.text_frame
    tf.word_wrap = True
    tf.clear()
    for i, item in enumerate(items):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph()
        p.space_after = Pt(gap * 72)
        p.level = 0
        run = p.add_run()
        run.text = "• " + item
        run.font.size = Pt(size)
        run.font.color.rgb = DARK
        run.font.name = FONT


def add_table(slide, rows, left=0.65, top=1.85, width=12.0, height=4.9,
              col_widths=None, font_size=13):
    nrows, ncols = len(rows), len(rows[0])
    shape = slide.shapes.add_table(nrows, ncols, Inches(left), Inches(top),
                                   Inches(width), Inches(height))
    table = shape.table
    if col_widths:
        for i, w in enumerate(col_widths):
            table.columns[i].width = Inches(w)
    for r, row in enumerate(rows):
        for c, val in enumerate(row):
            cell = table.cell(r, c)
            cell.text = str(val)
            cell.margin_left = Inches(0.06)
            cell.margin_right = Inches(0.06)
            cell.margin_top = Inches(0.03)
            cell.margin_bottom = Inches(0.03)
            for p in cell.text_frame.paragraphs:
                for run in p.runs:
                    run.font.size = Pt(font_size)
                    run.font.name = FONT
                    run.font.color.rgb = WHITE if r == 0 else DARK
                    run.font.bold = (r == 0)
            cell.fill.solid()
            cell.fill.fore_color.rgb = NAVY if r == 0 else (
                RGBColor(0xF7, 0xF9, 0xFC) if r % 2 == 0 else WHITE)
    return table


def add_note(slide, text, top=6.95):
    tb = slide.shapes.add_textbox(Inches(0.65), Inches(top), Inches(12.0), Inches(0.4))
    set_text(tb.text_frame, text, 11, GREY)


def main():
    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)

    # 1 封面
    slide = prs.slides.add_slide(prs.slide_layouts[6])
    bg = slide.shapes.add_shape(1, 0, 0, prs.slide_width, prs.slide_height)
    bg.fill.solid()
    bg.fill.fore_color.rgb = NAVY
    bg.line.fill.background()
    bar = slide.shapes.add_shape(1, 0, Inches(2.9), prs.slide_width, Inches(0.06))
    bar.fill.solid()
    bar.fill.fore_color.rgb = ORANGE
    bar.line.fill.background()
    tb = slide.shapes.add_textbox(Inches(0.8), Inches(1.0), Inches(11.8), Inches(0.5))
    set_text(tb.text_frame, "2026 CIE · 启煊Vdot · 技术答辩", 15, RGBColor(0xC8, 0xD6, 0xEA))
    tb = slide.shapes.add_textbox(Inches(0.8), Inches(1.55), Inches(11.8), Inches(1.2))
    set_text(tb.text_frame, "从一条指令到 RTL-to-GDS", 40, WHITE, True)
    tb = slide.shapes.add_textbox(Inches(0.8), Inches(3.2), Inches(11.8), Inches(1.2))
    set_text(tb.text_frame, "vdot 前端验证 · RiscvTpu 系统 · VDOT-LLM 应用 · 后端物理实现", 20,
             RGBColor(0xD8, 0xE4, 0xF4))
    tb = slide.shapes.add_textbox(Inches(0.8), Inches(5.9), Inches(11.8), Inches(0.6))
    set_text(tb.text_frame, "2026-12-26  |  香山昆明湖 V2（VLEN=128）  |  55nm ICS55", 14,
             RGBColor(0xA8, 0xBC, 0xD8))

    # 2 整体架构
    slide = add_title(prs, "整体架构：四层计算塔", "指令 → 核内集成 → tile 系统 → 应用")
    rows = [
        ["层级", "组件", "关键能力", "证据"],
        ["L4 应用", "VDOT-LLM", "Qwen2.5-0.5B 线性层映射到 vdot 三模式", "169 层 max_abs_diff=0"],
        ["L3 系统", "RiscvTpu V1/V1.5/V2", "4 tile · NoC · L2 · DMA · PCIe · HBM2e", "87/87 · 37 lint"],
        ["L2 集成", "香山 VFEX0", "FuType.vdot · VecDecoder · VDotUnit", "emu 定向 7/7 · 非法 5/5"],
        ["L1 指令", "vdot 三指令", "8/16/16 MAC/cycle · 3 cycle · 1 inst/cycle", "3047/3047 · 形式化 7 性质"],
    ]
    add_table(slide, rows, col_widths=[1.6, 2.6, 4.6, 3.2], height=3.2)
    add_bullets(slide, [
        "前端：RTL（Verilog/Chisel）、形式化、单元/协同/系统级验证、工具链、FPGA 原型",
        "后端：VDot 模块 21 步 RTL-to-GDS，产出 DRC/LVS 清洁的 GDS",
    ], top=5.35, size=16)
    add_note(slide, "口径：后端 GDS 为 VDot 模块级；FPGA 为安路 EG4S20 模块级/小模型原型。")

    # 3 指令族
    slide = add_title(prs, "vdot 指令族：三条指令、统一约束", "SEW=8 · LMUL=1 · vm=1 · vstart=0")
    rows = [
        ["指令", "funct6", "编码", "语义", "结果"],
        ["vdot.vv", "111111", "0xFE2081D7", "8 × int8 点积", "vd[31:0]"],
        ["vdot4x2.vv", "111110", "0xFA2081D7", "16 × int4（nibble）", "r0 + r1"],
        ["vtdot.vv", "111101", "0xF62081D7", "16 × 三值（2-bit）", "r0 + r1"],
    ]
    add_table(slide, rows, col_widths=[1.8, 1.3, 2.2, 4.0, 2.7], height=2.6)
    add_bullets(slide, [
        "INT8 20-bit 累加；INT4/三值共享 EX2 两棵 12-bit 归约树",
        "三值模式只做选择/取反/清零，不使用乘法器；16 权重 = 32 bit（相对 INT8 4× 压缩）",
        "3 cycle 延迟、1.0 inst/cycle 吞吐；MAC/cycle = 8:16:16",
        "其他 SEW/LMUL/vm 配置触发非法指令",
    ], top=4.65, size=16)

    # 4 前端验证
    slide = add_title(prs, "前端验证矩阵：从单元到系统", "全部为可复跑日志")
    rows = [
        ["验证层次", "套件", "结果"],
        ["单元级", "三模式向量 / 覆盖率 / Chisel 等价", "3047/3047 · 55/55 · 3047/3047"],
        ["协同级", "NEMU 自测 / RTL↔NEMU / RVV 基线", "3032·4551 字 · 0 mismatch · 1513/1513"],
        ["系统级", "香山 emu 定向 / 非法 / 双结果", "7/7 · 5/5 · DUAL fails=0"],
        ["程序级", "FU difftest（chain=1/4）", "3 配置 × 16 × 2 全 PASS"],
        ["压力", "随机连续 vdot", "1,050,000 条 / 0 fail"],
        ["形式化", "Yosys SAT 时间归纳", "7 条性质 / 无界证明"],
        ["工具链", "GNU as / spike / LLVM / Clang", "全部 PASS"],
        ["语言层", "vdotlang（spike/ref/llvm/tpu）", "28/28 · 27/27 · 27/27 · 7/7"],
    ]
    add_table(slide, rows, col_widths=[1.8, 6.4, 3.8], height=4.9, font_size=12)

    # 5 形式化与工具链
    slide = add_title(prs, "形式化验证与工具链", "把“验证”与“可用性”同时补齐")
    add_bullets(slide, [
        "形式化：7 条性质（写回正确性三模式、valid/illegal 对齐、互斥、dirty、高位清零、vl=0 不写回）",
        "Yosys sat 时间归纳在 induction length 3 收敛 → 无界证明；变异测试 12 秒报 FAIL（非空真）",
        "GNU as/objdump、spike、LLVM MC/IR intrinsic、Clang RVV builtin 四份补丁全部实测通过",
        "C intrinsic（include/riscv_vdot.h）零依赖；vdotlang 支持 spike/NEMU/numpy/LLVM 四后端",
        "vdotlang：运行期循环、动态形状、quantize 降级、批量回读、tile 级 SPMD",
        "边界：形式化仅模块级 VDot.v；不含香山集成层、Chisel 包装与异常路径",
    ], top=1.9, size=18, gap=0.18)

    # 6 香山集成与性能
    slide = add_title(prs, "香山集成与实测性能", "昆明湖 V2 · emu + difftest")
    rows = [
        ["项目", "结果"],
        ["香山 Scala 编译", "mill -i xiangshan.compile：573 任务 0 error"],
        ["INT8 定向 / 非法", "7/7 difftest 0 mismatch / 5/5"],
        ["INT4 + 三值双结果", "DUAL fails=00000000（D0–D5 / T0–T5）"],
        ["加速比（INT8）", "9.8×（对标量 8-lane）/ 11.8×（对 RVV 16-lane，上界）"],
        ["加速比（INT4/三值）", "9.9× / 12.0×"],
        ["测量口径", "NITER=2000，3 次重复极差 0；单条在飞"],
        ["关键修复", "INT8 20-bit 累加；FU pipeReg 修复多条在飞写回竞争"],
    ]
    add_table(slide, rows, col_widths=[3.2, 8.8], height=4.0, font_size=14)
    add_note(slide, "不得把单元级 1.0 inst/cycle 外推为系统级吞吐；加速比为 emu 实测口径。")

    # 7 RiscvTpu
    slide = add_title(prs, "RiscvTpu：从 tile 到系统", "V1 / V1.5 / V2.0 · T3a/T3b · Yosys")
    add_bullets(slide, [
        "V1：8 个 SV 模块、41/41 tile、495,448 条 fp32 逐位、设备级 difftest 28/28",
        "V1.5：SQ/CQ ×4、doorbell、SG-DMA ×4、4 MiB ECC L2、MSI-X、PCIe EP、内核驱动",
        "V2.0：4 tile + 简化 NoC + 调度/同步 + HBM2e 数字接口 + L2 缓存 + int4 group/fp8/bf16/2:4 稀疏",
        "回归 87/87；lint 37 目标零告警；V1.5 14/14；V2 7/7；V2 峰值约 9.6 TOPS",
        "T3a：emu 挂载 TPU 设备，寄存器级 + COPY 描述符链 PASS",
        "T3b：emu 的 TPU 设备 = Verilated tpu_top RTL；寄存器级 + 描述符级均 PASS",
        "Yosys：tpu_top 218,735 单元；tpu_mxu synth_anlogic 102,091 单元",
        "边界：tpu_top 的 synth_anlogic 仍卡 memory_libmap；V2 为仿真级",
    ], top=1.9, size=17, gap=0.16)

    # 8 VDOT-LLM + QAT
    slide = add_title(prs, "VDOT-LLM 与 QAT 三值化", "Qwen2.5-0.5B-Instruct 端侧推理验证")
    rows = [
        ["项目", "结果"],
        ["端到端生成（NumPy / INT8）", "17 token 连贯中文；8 token 模拟体验"],
        ["NEMU 真实权重逐位", "169 个线性层；三模式 max_abs_diff=0"],
        ["指令映射", "vdot.vv / vdot4x2.vv / vtdot.vv（0xFE/F A/F6…）"],
        ["解码步 NEMU", "2 token 与 NumPy 一致；约 63 s/token（进程开销）"],
        ["QAT 小实验", "float 0.881 / PTQ 0.590 / QAT 0.687；vtdot 逐位一致"],
        ["诚实边界", "权重 943 MiB，不能驻留 NEMU 8 MiB；三值化需 QAT"],
    ]
    add_table(slide, rows, col_widths=[4.0, 8.0], height=4.0, font_size=14)

    # 9 FPGA
    slide = add_title(prs, "安路 FPGA 实物验证", "PotatoPie V4.3 · EG4S20NG88 · TD 5.6.4")
    rows = [
        ["阶段", "内容", "TD 实测", "实物结果"],
        ["A", "VDot 三模式自检", "1,864 LUT / 13 DSP / 11.575 ns", "24/24 + 白灯"],
        ["A+", "交互串口控制台", "1,910 LUT / 1,499 REG / 15.771 ns", "--demo 24/24 + 手动命令"],
        ["B", "迷你 RISC-V 核", "17,611 LUT / 3,791 FF / 28.805 ns", "273 条 trace，12,436 B，FAIL=0"],
        ["C", "2 层 int8 MLP", "1,912 LUT / 12 DSP / 13.791 ns", "76 B 与 numpy 逐位一致"],
        ["Flash", "SPI Flash 常驻", "Puya P25Q16H（2 MB）", "烧录/回读/断电重启一致"],
    ]
    add_table(slide, rows, col_widths=[0.9, 3.2, 4.2, 3.7], height=3.6, font_size=12)
    add_note(slide, "FPGA 为模块级自检、迷你核与小 MLP；不是完整 RiscvTpu 或 0.5B 模型上板。")

    # 10 后端
    slide = add_title(prs, "后端 RTL-to-GDS：21/21 步成功", "ECOS Studio + ECC · ICS55 · 100 MHz")
    rows = [
        ["指标", "结果", "指标", "结果"],
        ["流程", "21/21 Success", "总运行", "44m48s"],
        ["Die / Core", "42,683.4 / 41,046.6 µm²", "标准单元面积", "17,666.88 µm²"],
        ["Setup WNS", "+2.448 ns / TNS 0", "Hold WNS", "+0.100 ns / TNS 0"],
        ["实现 Fmax", "132 MHz", "关键路径", "7.55 ns"],
        ["DRC", "CLEAN（0）", "LVS", "MATCHED"],
        ["后布线 LEC", "IDENTICAL", "Total Power", "0.7405 mW"],
        ["GDS", "15.4 MB", "签核清单", "65 pass / 0 blocked"],
    ]
    add_table(slide, rows, col_widths=[2.4, 3.6, 2.4, 3.6], height=4.2, font_size=13)
    add_note(slide, "4 个 advisory warning（天线规则缺失、EMIR 占位工艺）+ 1 unavailable；无阻塞项。")

    # 11 GDS 版图
    slide = add_title(prs, "最终 GDS 版图", "VDot_harden.gds · KLayout 可读")
    img = os.path.join(ROOT, "docs", "submission", "images", "backend_klayout_gds.png")
    if os.path.exists(img):
        slide.shapes.add_picture(img, Inches(0.65), Inches(1.85), width=Inches(7.4))
    add_bullets(slide, [
        "GDS：VDot_harden.gds（15,423,092 B）",
        "LEF / LIB / PNG 随包",
        "DRC 0；LVS MATCHED；LEC IDENTICAL",
        "Setup +2.448 ns；Hold +0.100 ns",
        "Fmax 132 MHz；Power 0.7405 mW",
        "对象：VDot 模块级，不是整颗 SoC",
        "未做 IO pad、封装、模拟 IP、流片",
    ], left=8.35, top=1.9, width=4.3, size=14, gap=0.12)

    # 12 结论与边界
    slide = add_title(prs, "结论与边界", "从一条指令到一个完整的工程闭环")
    add_bullets(slide, [
        "前端：指令语义、RTL、形式化、单元/协同/系统级验证、工具链、系统、应用、FPGA 全部闭环",
        "后端：VDot 模块级 RTL-to-GDS，21/21，DRC/LVS/LEC 通过，GDS 已生成并可读",
        "系统：RiscvTpu V1/V1.5/V2 + T3a/T3b；应用：VDOT-LLM 三模式逐位验证",
        "边界：GDS 不是整颗 SoC、未流片；天线/EMIR 为 advisory；FPGA 为模块级/小模型",
        "所有数字可复跑，证据随包提交",
    ], top=2.0, size=19, gap=0.22)
    add_note(slide, "启煊Vdot · 2026 CIE · 感谢评审", top=6.6)

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    prs.save(OUT)
    print("OK", OUT, "slides=", len(prs.slides))


if __name__ == "__main__":
    main()
