#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成合并版高质量答辩 PPT。

合并并深化：
  - 答辩PPT_启煊Vdot_RiscvTpu_17页.pptx
  - 整体设计答辩_前后端全流程.pptx
  - RiscvTpu_V1.5_V2_补充答辩.pptx 中的有效内容

输出：submission_bundle/04_其他材料附件/答辩PPT_启煊Vdot_整体设计与全流程_32页.pptx
依赖：python-pptx、Pillow（版面约束自检）
"""

import os
from pathlib import Path

from PIL import ImageFont
from pptx import Presentation
from pptx.chart.data import CategoryChartData
from pptx.dml.color import RGBColor
from pptx.enum.chart import XL_CHART_TYPE, XL_DATA_LABEL_POSITION, XL_LEGEND_POSITION
from pptx.enum.shapes import MSO_CONNECTOR, MSO_SHAPE
from pptx.enum.text import MSO_ANCHOR, PP_ALIGN
from pptx.util import Emu, Inches, Pt

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "submission_bundle/04_其他材料附件/答辩PPT_启煊Vdot_整体设计与全流程_32页.pptx"
REPORT = ROOT / "build/final_defense_layout.txt"
TOTAL = 32

# 统一视觉：深海军蓝 + 青绿（前端）+ 琥珀（后端）
NAVY = RGBColor(0x0B, 0x25, 0x45)
NAVY2 = RGBColor(0x13, 0x38, 0x5E)
TEAL = RGBColor(0x0E, 0x7C, 0x86)
CYAN = RGBColor(0x2B, 0x9D, 0xB5)
ORANGE = RGBColor(0xC4, 0x74, 0x1B)
GREEN = RGBColor(0x2B, 0x7A, 0x5B)
RED = RGBColor(0xB3, 0x4A, 0x4A)
INK = RGBColor(0x16, 0x2B, 0x42)
GREY = RGBColor(0x5B, 0x6B, 0x7C)
MID = RGBColor(0x8B, 0x9A, 0xAA)
LINE = RGBColor(0xD9, 0xE2, 0xEA)
LIGHT = RGBColor(0xF3, 0xF7, 0xF9)
PALE_TEAL = RGBColor(0xE9, 0xF5, 0xF5)
PALE_ORANGE = RGBColor(0xFC, 0xF3, 0xE7)
PALE_BLUE = RGBColor(0xEC, 0xF2, 0xF9)
WHITE = RGBColor(0xFF, 0xFF, 0xFF)
CJK = "Noto Sans CJK SC"
MONO = "DejaVu Sans Mono"
W, H = 13.333, 7.5
M = 0.66
CW = W - 2 * M

prs = Presentation()
prs.slide_width = Inches(W)
prs.slide_height = Inches(H)
layout_checks = []


def I(v):
    return Inches(v)


def box(slide, x, y, w, h, fill=WHITE, line=LINE, rounded=False, radius=0.06):
    shp = slide.shapes.add_shape(
        MSO_SHAPE.ROUNDED_RECTANGLE if rounded else MSO_SHAPE.RECTANGLE,
        I(x), I(y), I(w), I(h))
    if fill is None:
        shp.fill.background()
    else:
        shp.fill.solid()
        shp.fill.fore_color.rgb = fill
    if line is None:
        shp.line.fill.background()
    else:
        shp.line.color.rgb = line
        shp.line.width = Pt(0.7)
    shp.shadow.inherit = False
    if rounded:
        try:
            shp.adjustments[0] = radius
        except Exception:
            pass
    return shp


def text(slide, x, y, w, h, value, size=12, color=INK, bold=False,
         font=CJK, align=PP_ALIGN.LEFT, valign=MSO_ANCHOR.TOP,
         margin=0.0, check=True, line_spacing=1.05):
    shp = slide.shapes.add_textbox(I(x), I(y), I(w), I(h))
    tf = shp.text_frame
    tf.clear()
    tf.word_wrap = True
    tf.margin_left = tf.margin_right = I(margin)
    tf.margin_top = tf.margin_bottom = I(margin)
    tf.vertical_anchor = valign
    for i, ln in enumerate(str(value).split("\n")):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph()
        p.alignment = align
        p.space_before = p.space_after = Pt(0)
        p.line_spacing = line_spacing
        r = p.add_run()
        r.text = ln
        r.font.name = font
        r.font.size = Pt(size)
        r.font.bold = bold
        r.font.color.rgb = color
    if check:
        layout_checks.append((len(prs.slides), str(value), x, y, w, h, size, font))
    return shp


def line(slide, x1, y1, x2, y2, color=LINE, width=1.2):
    shp = slide.shapes.add_connector(MSO_CONNECTOR.STRAIGHT, I(x1), I(y1), I(x2), I(y2))
    shp.line.color.rgb = color
    shp.line.width = Pt(width)
    return shp


def arrow(slide, x, y, w=0.40, color=TEAL):
    shp = slide.shapes.add_shape(MSO_SHAPE.RIGHT_ARROW, I(x), I(y), I(w), I(0.28))
    shp.fill.solid()
    shp.fill.fore_color.rgb = color
    shp.line.fill.background()
    return shp


def new_slide(section, title, subtitle="", dark=False):
    slide = prs.slides.add_slide(prs.slide_layouts[6])
    if dark:
        box(slide, 0, 0, W, H, NAVY, None)
        return slide
    box(slide, 0, 0, W, H, WHITE, None)
    box(slide, 0, 0, 0.09, H, TEAL if not section.startswith("05") else ORANGE, None)
    text(slide, M, 0.28, 2.9, 0.25, section, 9.5, TEAL, True, MONO, check=False)
    text(slide, M, 0.60, CW, 0.52, title, 24, NAVY, True, check=False)
    if subtitle:
        text(slide, M, 1.18, CW, 0.34, subtitle, 10.8, GREY, check=False)
    line(slide, M, 1.62, W - M, 1.62, LINE, 0.8)
    return slide


def finish(slide, evidence="", notes=""):
    if evidence:
        text(slide, M, 7.05, CW - 1.0, 0.20, "证据｜" + evidence, 7.2, MID, check=False)
    text(slide, W - M - 0.75, 7.01, 0.75, 0.24,
         f"{len(prs.slides):02d} / {TOTAL}", 8.5, TEAL, True, MONO,
         align=PP_ALIGN.RIGHT, check=False)
    if notes:
        slide.notes_slide.notes_text_frame.text = notes


def metric_cards(slide, items, y=1.92, h=1.22, gap=0.14, accent=TEAL,
                 num_size=24, label_size=9.4):
    n = len(items)
    w = (CW - gap * (n - 1)) / n
    for i, (num, label) in enumerate(items):
        x = M + i * (w + gap)
        box(slide, x, y, w, h, WHITE, LINE, True)
        box(slide, x, y, 0.055, h, accent, None)
        text(slide, x + 0.16, y + 0.14, w - 0.30, 0.48, num, num_size, NAVY, True,
             MONO if num[:1].isascii() else CJK, check=False)
        text(slide, x + 0.16, y + 0.76, w - 0.30, h - 0.82, label, label_size, GREY,
             check=False)


def chip(slide, x, y, w, label, fill=PALE_TEAL, color=TEAL, size=9.5):
    box(slide, x, y, w, 0.34, fill, None, True)
    text(slide, x + 0.08, y + 0.055, w - 0.16, 0.22, label, size, color, True,
         align=PP_ALIGN.CENTER, check=False)


def takeaway(slide, value, y=6.38, color=TEAL):
    box(slide, M, y, CW, 0.46, LIGHT, LINE, True)
    box(slide, M, y, 0.055, 0.46, color, None)
    text(slide, M + 0.18, y + 0.105, CW - 0.34, 0.26, value, 10.2, NAVY, True,
         check=False)


def bullets(slide, items, x=M, y=1.94, w=CW, size=11.2, color=GREY,
            accent=TEAL, max_bottom=6.20, gap=0.10):
    """自适应行高的要点列表，返回最后的 y。"""
    fp = ImageFont.truetype("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
                            max(8, round(size * 96 / 72)), index=2)
    yy = y
    for item in items:
        max_px = (w - 0.26) * 96
        lines = 1
        cur = ""
        for ch in item:
            if fp.getlength(cur + ch) > max_px and cur:
                lines += 1
                cur = ch
            else:
                cur += ch
        hh = max(0.34, lines * size * 1.34 / 72 + 0.08)
        box(slide, x, yy + 0.10, 0.045, 0.16, accent, None)
        text(slide, x + 0.18, yy, w - 0.18, hh, item, size, color, check=True)
        yy += hh + gap
    if yy > max_bottom:
        layout_checks.append((len(prs.slides), "BULLET BLOCK OVERFLOW", x, y, w,
                              yy - y, size, CJK))
    return yy


def table(slide, headers, rows, x=M, y=1.94, w=CW, col=None, size=10.2,
          row_h=0.38, head_h=0.40, header_fill=NAVY):
    shape = slide.shapes.add_table(len(rows) + 1, len(headers), I(x), I(y), I(w),
                                   I(head_h + row_h * len(rows)))
    tb = shape.table
    if col:
        total = sum(col)
        for i, c in enumerate(col):
            tb.columns[i].width = Emu(int(I(w) * c / total))
    tb.rows[0].height = I(head_h)
    for i in range(len(rows)):
        tb.rows[i + 1].height = I(row_h)
    for j, val in enumerate(headers):
        cell = tb.cell(0, j)
        cell.fill.solid(); cell.fill.fore_color.rgb = header_fill
        cell.margin_left = cell.margin_right = I(0.07)
        cell.margin_top = cell.margin_bottom = I(0.02)
        cell.vertical_anchor = MSO_ANCHOR.MIDDLE
        p = cell.text_frame.paragraphs[0]
        r = p.add_run(); r.text = str(val)
        r.font.name = CJK; r.font.size = Pt(size); r.font.bold = True; r.font.color.rgb = WHITE
    for i, row in enumerate(rows):
        for j, val in enumerate(row):
            cell = tb.cell(i + 1, j)
            cell.fill.solid(); cell.fill.fore_color.rgb = WHITE if i % 2 == 0 else LIGHT
            cell.margin_left = cell.margin_right = I(0.07)
            cell.margin_top = cell.margin_bottom = I(0.02)
            cell.vertical_anchor = MSO_ANCHOR.MIDDLE
            p = cell.text_frame.paragraphs[0]
            p.line_spacing = 1.0
            r = p.add_run(); r.text = str(val)
            r.font.name = CJK; r.font.size = Pt(size); r.font.color.rgb = INK
    return tb


def flow(slide, items, x=M, y=2.0, w=CW, h=1.12, accent=TEAL, size=10.0):
    n = len(items)
    aw = 0.32
    bw = (w - (n - 1) * aw) / n
    for i, (title, desc) in enumerate(items):
        xx = x + i * (bw + aw)
        box(slide, xx, y, bw, h, WHITE, LINE, True)
        box(slide, xx, y, bw, 0.055, accent, None)
        text(slide, xx + 0.12, y + 0.16, bw - 0.24, 0.30, title, 11.2, accent, True,
             align=PP_ALIGN.CENTER, check=False)
        text(slide, xx + 0.12, y + 0.52, bw - 0.24, h - 0.58, desc, size, GREY,
             align=PP_ALIGN.CENTER, check=False)
        if i < n - 1:
            arrow(slide, xx + bw + 0.04, y + h / 2 - 0.14, aw - 0.08, accent)


def labeled_box(slide, x, y, w, h, title, body, fill=LIGHT, accent=TEAL,
                title_size=12, body_size=10.0):
    box(slide, x, y, w, h, fill, LINE, True)
    box(slide, x, y, 0.055, h, accent, None)
    text(slide, x + 0.16, y + 0.13, w - 0.30, 0.32, title, title_size, accent, True,
         check=False)
    text(slide, x + 0.16, y + 0.53, w - 0.30, h - 0.62, body, body_size, INK,
         check=True)


def add_picture(slide, path, x, y, w=None, h=None, border=True):
    path = Path(path)
    if not path.is_absolute():
        path = ROOT / path
    if not path.exists():
        raise FileNotFoundError(path)
    pic = slide.shapes.add_picture(str(path), I(x), I(y),
                                   width=I(w) if w else None,
                                   height=I(h) if h else None)
    if border:
        pic.line.color.rgb = LINE
        pic.line.width = Pt(0.8)
    return pic


def bar_chart(slide, categories, values, x, y, w, h, max_value=None,
              horizontal=False, color=TEAL, number_format="0.00", font_size=10):
    data = CategoryChartData()
    data.categories = categories
    data.add_series("结果", values)
    kind = XL_CHART_TYPE.BAR_CLUSTERED if horizontal else XL_CHART_TYPE.COLUMN_CLUSTERED
    chart = slide.shapes.add_chart(kind, I(x), I(y), I(w), I(h), data).chart
    chart.has_legend = False
    chart.has_title = False
    chart.chart_style = 10
    chart.value_axis.has_major_gridlines = True
    chart.value_axis.major_gridlines.format.line.color.rgb = LINE
    chart.value_axis.tick_labels.font.size = Pt(font_size)
    chart.value_axis.tick_labels.font.name = MONO
    chart.category_axis.tick_labels.font.size = Pt(font_size)
    chart.category_axis.tick_labels.font.name = CJK
    if max_value is not None:
        chart.value_axis.maximum_scale = max_value
    chart.value_axis.minimum_scale = 0
    plot = chart.plots[0]
    plot.gap_width = 55
    plot.has_data_labels = True
    plot.data_labels.number_format = number_format
    plot.data_labels.number_format_is_linked = False
    plot.data_labels.position = XL_DATA_LABEL_POSITION.OUTSIDE_END
    plot.data_labels.font.size = Pt(font_size)
    plot.data_labels.font.name = MONO
    series = chart.series[0]
    series.format.fill.solid(); series.format.fill.fore_color.rgb = color
    series.format.line.color.rgb = color
    return chart


# 01 封面 -------------------------------------------------------------------
s = new_slide("", "", dark=True)
box(s, 0, 0, W, 0.10, TEAL, None)
text(s, M, 0.72, CW, 0.30, "2026 CIE · RISC-V 自定义指令赛 · 香山昆明湖 V2",
     11, RGBColor(0xA8, 0xD4, 0xD8), True, MONO, check=False)
text(s, M, 1.30, CW, 1.20, "从 vdot 指令族到 GDS\n端侧 LLM 推理的全栈协同设计",
     34, WHITE, True, line_spacing=1.12, check=False)
box(s, M, 2.85, 2.05, 0.045, ORANGE, None)
text(s, M, 3.08, CW, 0.52,
     "指令语义 · RTL 微架构 · 形式化与系统验证 · 工具链 · RiscvTpu · VDOT-LLM · FPGA · RTL-to-GDS",
     12.5, RGBColor(0xC9, 0xD9, 0xE9), check=False)
for i, (a, b) in enumerate([
        ("vdot.vv", "INT8 · 8 MAC/cycle"),
        ("vdot4x2.vv", "INT4 · 16 MAC · 双结果"),
        ("vtdot.vv", "三值 · 16 MAC · 零乘法器")]):
    x = M + i * 3.36
    box(s, x, 4.10, 3.16, 0.96, NAVY2, RGBColor(0x2C, 0x52, 0x77), True)
    text(s, x + 0.16, 4.26, 2.86, 0.28, a, 13, RGBColor(0x72, 0xD5, 0xDB), True, MONO, check=False)
    text(s, x + 0.16, 4.65, 2.86, 0.24, b, 9.2, RGBColor(0xC9, 0xD9, 0xE9), check=False)
box(s, 10.98, 4.10, 1.70, 0.96, ORANGE, None, True)
text(s, 11.10, 4.27, 1.46, 0.30, "GDS", 18, WHITE, True, MONO, align=PP_ALIGN.CENTER, check=False)
text(s, 11.10, 4.65, 1.46, 0.24, "55 nm · 21/21", 8.8, WHITE, align=PP_ALIGN.CENTER, check=False)
text(s, M, 5.72, CW, 0.30,
     "3047/3047 单元  ·  3032 协同  ·  105 万随机  ·  INT8 emu 9.8×  ·  87/87 系统回归  ·  DRC 0 / LVS MATCHED",
     11.5, RGBColor(0xA8, 0xD4, 0xD8), True, check=False)
text(s, M, 6.52, CW, 0.28, "启煊Vdot · 深圳市启煊软件有限公司 · 2026-12-26",
     10.5, RGBColor(0x91, 0xA9, 0xC2), check=False)
finish(s, notes="开场不要逐条念指标。先说明本项目不是只定义一条指令，而是把指令从语义、RTL、香山集成、工具链、系统与应用一直推进到 FPGA 和 GDS。后续按证据链展开。")

# 02 一页结论 ---------------------------------------------------------------
s = new_slide("00 / EXECUTIVE SUMMARY", "一页看懂：一条核心主线，两条独立支线，两类物理证据",
              "核心指令在香山闭环；应用与系统分别验证；FPGA 与 GDS 均限定为 VDot / 小设计口径")
# 左：主线与支线，避免暗示 LLM 已经依次贯穿所有层
labeled_box(s, M, 1.94, 7.25, 1.02, "核心主线｜vdot → 香山 emu",
            "INT8 / INT4 / 三值 · 微架构 · 形式化 · difftest · 实测性能",
            PALE_TEAL, TEAL, 11.5, 10.0)
labeled_box(s, M, 3.13, 7.25, 0.92, "应用支线｜VDOT-LLM",
            "NumPy 控制流 + NEMU 裸机 vdot 内核；真实权重代表层逐位验证",
            PALE_BLUE, CYAN, 11.5, 10.0)
labeled_box(s, M, 4.22, 7.25, 0.92, "系统支线｜RiscvTpu",
            "V1 / V1.5 / V2.0；Verilator 回归 + emu 寄存器/COPY 探针",
            PALE_BLUE, CYAN, 11.5, 10.0)
labeled_box(s, M, 5.31, 7.25, 0.82, "物理证据｜FPGA + VDot GDS",
            "安路 A/A+/B/C + Flash；55 nm 后端 21/21，最终 GDS 15.4 MB",
            PALE_ORANGE, ORANGE, 11.5, 9.8)
# 右：两类闭环
labeled_box(s, 8.20, 1.94, 4.47, 1.72, "功能闭环",
            "3047 单元 · 3032 协同 · 香山 emu\n形式化 7 性质 · 105 万随机 0 fail",
            PALE_TEAL, TEAL, 13, 10.5)
labeled_box(s, 8.20, 3.86, 4.47, 1.72, "工程闭环",
            "工具链与 vdotlang · 系统与应用验证\nFPGA 实物 · VDot 模块级 GDS",
            PALE_ORANGE, ORANGE, 13, 10.5)
takeaway(s, "核心贡献不是“多一条指令”，而是让指令创新在各自明确边界内做到可验证、可编程、可集成、可物理实现。")
finish(s, "整体设计与交付总览；各专题原始日志", "这一页给评委建立全局，并主动区分主线与支线。VDOT-LLM 没有经过 RiscvTpu 完整运行；GDS 是 VDot 模块级，不是整颗香山。")

# 03 汇报地图 ---------------------------------------------------------------
s = new_slide("00 / ROADMAP", "汇报结构：从为什么做，到如何证明做成",
              "主线聚焦 vdot；系统、应用与后端是对主线价值的进一步证明")
chapters = [
    ("01", "需求与指令", "问题、约束、编码、共享流水、双结果、BitNet、位宽", TEAL),
    ("02", "集成与验证", "香山、实测性能、综合、验证矩阵、形式化、工具链", CYAN),
    ("03", "系统演进", "RiscvTpu V1 / V1.5 / V2.0、emu 集成与综合", TEAL),
    ("04", "应用与原型", "VDOT-LLM、QAT、安路 FPGA 与 SPI Flash", CYAN),
    ("05", "后端与交付", "RTL-to-GDS、PPA、多角 STA、DRC/LVS/LEC、证据包", ORANGE),
]
for i, (no, title, body, accent) in enumerate(chapters):
    y = 1.94 + i * 0.83
    text(s, M, y + 0.08, 0.55, 0.35, no, 16, accent, True, MONO, check=False)
    text(s, M + 0.72, y + 0.04, 1.85, 0.35, title, 13, NAVY, True, check=False)
    text(s, M + 2.65, y + 0.07, 8.90, 0.32, body, 11, GREY, check=False)
    line(s, M, y + 0.62, W - M, y + 0.62, LINE, 0.6)
takeaway(s, "阅读顺序建议：先看指令创新，再看验证深度，最后看系统价值与物理实现。")
finish(s, "00_材料清单.pdf；03_项目演示视频/", "如果答辩时间有限，可重点讲第 1、2、5 部分；RiscvTpu 和 VDOT-LLM 用于回答创新如何扩展到系统与真实应用。")

# 04 基线与阶段一 -----------------------------------------------------------
s = new_slide("01 / 基线与阶段一", "真实香山环境先跑通，再进入自定义指令设计",
              "基线：XiangShan 16ae9dd · 昆明湖 V2 · DefaultConfig · VLEN=128")
metric_cards(s, [("EXIT=0", "香山 emu 从源码构建完成"),
                 ("295 inst", "hello 真实运行，GOOD TRAP"),
                 ("10,819", "hello cycleCnt"),
                 ("18 inst", "vadd 用例与波形采集")], y=1.92, h=1.12)
add_picture(s, "submission_bundle/02_相关证明材料/01_阶段一_环境与波形/gtkwave_vadd_pipeline.png",
            M, 3.20, w=5.35, h=2.90)
labeled_box(s, 6.20, 3.20, 6.47, 2.90, "hello 与 vadd 的原始证据",
            "hello xiangshan, I am qxriscv\nIP address: 192.168.0.168\n\nHIT GOOD TRAP at pc = 0x80000020\nvadd：8200–8360 波形逐 cycle 分析",
            PALE_BLUE, CYAN, 12, 10.3)
takeaway(s, "阶段一不是环境截图：emu、真实 UART、vadd 波形与逐 cycle 分析均已入库。")
finish(s, "docs/phase1/logs/01–04；docs/phase1/vadd_wave.md", "说明基线版本固定、构建可复现。hello 和 vadd 用来证明后续改动发生在真实香山执行环境，而不是孤立的 RTL 测试台。")

# 05 问题定义 ---------------------------------------------------------------
s = new_slide("01 / 问题定义", "端侧点积的代价，不只是乘法器数量",
              "通用 RVV 能表达点积，但数据通路被展开、归约与中间结果放大")
metric_cards(s, [("6 → 1", "每 8 元素点积的数据通路指令数"),
                 ("4×", "三值权重相对 INT8 的等效压缩"),
                 ("8 / 16", "INT8 与 INT4/三值单指令 MAC 数"),
                 ("9.8×", "香山 emu 对标量点积实测加速")], y=1.92, h=1.22)
flow(s, [("加载", "vle8 读入激活与权重"),
         ("展开", "vsext ×4\n8 bit → 32 bit"),
         ("乘与归约", "vmul + vredsum\n多条数据通路指令"),
         ("vdot", "一条 uop\n点积结果直接写回")], y=3.48, h=1.30)
bullets(s, [
    "端侧 LLM 同时受计算与带宽约束：INT4 / BitNet 的收益必须落实到数据通路，不能只停留在权重文件格式。",
    "设计目标：压缩指令数与中间结果，保持香山既有发射/写回框架不变，并让三种数值模式共享同一编码与流水。",
], y=5.08, size=12.0, gap=0.06)
takeaway(s, "把“读权重—展开—乘—归约”压进一条 uop，是本设计最直接的结构性收益。")
finish(s, "docs/phase3/perf_analysis.md §1–§2；cosim_report.md", "6 到 1 是结构事实；9.8 倍是香山 emu 实测，两个数字口径不同。不要混为“指令少 6 倍所以快 6 倍”。")

# 06 约束与创新 -------------------------------------------------------------
s = new_slide("01 / 设计约束与创新", "约束先行：编码、寄存器与调度框架都不重造",
              "差异化落在数据通路内部：双结果、三值融合、共享归约")
for i, (title, body, accent) in enumerate([
    ("双结果双累加流", "INT4 与三值把 16 路拆成两组 8 路，一次写回 r0/r1；软件侧可接两条独立累加链。", TEAL),
    ("BitNet 免乘法", "权重 2 bit 定长编码，EX1 只做 +a / −a / 0 选择；16 个权重仅 32 bit。", CYAN),
    ("低侵入集成", "复用香山 VFu 发射/写回与既有流水时序；不新增调度器 bypass，不发明第二套指令系统。", ORANGE),
]):
    labeled_box(s, M + i * 4.08, 1.94, 3.84, 2.02, title, body,
                PALE_TEAL if i == 0 else (PALE_BLUE if i == 1 else PALE_ORANGE), accent, 13, 10.5)
table(s, ["设计约束", "处理方式", "验证点"], [
    ["SEW=8 / LMUL=1 / vm=1", "其他配置判非法", "非法脉冲、不写回"],
    ["vstart≠0 / vl=0", "vstart≠0 判非法；vl=0 正常退休", "非法脉冲 / 哨兵保持、无 dirty"],
    ["128 bit vd", "单结果高 96 位清零；双结果高 64 位清零", "完整 128 bit 比对"],
    ["固定 3 cycle", "与既有 VFu 延迟对齐", "程序级 chain=1/4 difftest"],
], y=4.24, row_h=0.38, col=[1.45, 2.15, 1.55], size=10.6)
takeaway(s, "不是“更宽的单结果”，而是“同宽双结果 + 三值免乘法 + 低侵入集成”。")
finish(s, "docs/phase2/design.md；ipd/01 设计规格书", "这一页回答差异化。特别说明双结果不是简单多写一个寄存器，而是配合数据通路和软件累加链设计。")

# 07 指令编码 ---------------------------------------------------------------
s = new_slide("01 / 指令编码", "三条指令，一套编码，三种数据解释",
              "opcode 0x57 · funct3=000（OPIVV）· vm=1 · funct6 区分模式")
table(s, ["指令", "funct6", "编码示例", "单 uop 语义", "写回布局"], [
    ["vdot.vv", "111111", "0xFE2081D7", "8 × int8 有符号点积", "vd[31:0]，高位清零"],
    ["vdot4x2.vv", "111110", "0xFA2081D7", "16 × int4，nibble 打包", "r0=vd[31:0]，r1=vd[63:32]"],
    ["vtdot.vv", "111101", "0xF62081D7", "16 × 三值，激活 int8", "同双结果布局"],
], y=1.94, row_h=0.54, col=[1.25, 0.75, 1.35, 2.0, 2.05], size=10.5)
labeled_box(s, M, 4.16, 5.70, 1.48, "编码字段保持 RISC-V 语义",
            "insn = funct6<<26 | vm<<25 | vs2<<20 | vs1<<15 | vd<<7 | 0x57\nvs1=激活；vs2=权重；不重定义任何既有字段。",
            PALE_BLUE, CYAN, 11.5, 10.0)
labeled_box(s, 6.58, 4.16, 6.09, 1.48, "工具链可直接使用",
            "GNU as / LLVM MC 可汇编与反汇编；Clang 提供三条 RVV builtin；\n零依赖路径可用 include/riscv_vdot.h 与汇编宏。",
            PALE_TEAL, TEAL, 11.5, 10.0)
takeaway(s, "软件侧按同一寄存器模型切换模式；硬件侧译码只增加 funct6 分支。")
finish(s, "docs/toolchain.md §1/§5/§6；patches/", "以 vdot.vv v3,v1,v2 = 0xFE2081D7 为例说明字段位置。编码冲突和非法配置均在工具链与 RTL 侧显式检查。")

# 08 微架构 -----------------------------------------------------------------
s = new_slide("01 / 微架构", "三级共享流水：EX1 按模式分叉，EX2 分组归约，WB 统一格式化",
              "INT8 走 8×8 乘法与 20-bit 单树；INT4/三值走 16 lane 与双 12-bit 树")
# 三级流水图
for x, title, body, accent in [
    (M, "EX1 · 乘/选", "INT8：8 个 8×8 → 16 bit\nINT4：16 个 4×4 → 8 bit\n三值：16 条 ±a/0 → 9 bit", TEAL),
    (4.68, "EX2 · 归约", "INT8：独立 20-bit 归约树\nINT4/三值：共享双 12-bit 树\nr0 / r1 两组各 8 路", CYAN),
    (8.70, "WB · 写回", "按 fuOpType 选择布局\n单结果高 96 位清零\n双结果高 64 位清零", ORANGE),
]:
    labeled_box(s, x, 2.08, 3.54, 2.15, title, body,
                PALE_TEAL if accent == TEAL else (PALE_BLUE if accent == CYAN else PALE_ORANGE),
                accent, 14, 10.8)
arrow(s, 4.26, 3.00, 0.34, TEAL)
arrow(s, 8.28, 3.00, 0.34, CYAN)
metric_cards(s, [("3 cycle", "固定延迟，与既有 VFu 对齐"),
                 ("1.0 inst/cycle", "单元级背靠背吞吐"),
                 ("8:16:16", "INT8 / INT4 / 三值 MAC/cycle")], y=4.58, h=1.12)
takeaway(s, "INT4/三值共享 EX2 双归约树，INT8 保留独立 20-bit 树；WB 统一格式化。")
finish(s, "docs/phase2/design.md §3；logs/03_unit_test.log", "吞吐 1.0 inst/cycle 是模块级测试台结果，不要外推成整机持续吞吐。香山集成保持固定三拍，实际程序性能在下一节单独测量。")

# 09 INT4 双结果 -------------------------------------------------------------
s = new_slide("01 / INT4 数据通路", "INT4 的价值不止“位宽减半”：一次产出两个部分和",
              "每字节拆成两个 nibble；16 个 4×4 乘法；两个独立 8 路归约")
flow(s, [("128 bit vs1/vs2", "16 组打包 nibble\n权重与激活一一对应"),
         ("16 × 4×4", "有符号乘法\n每组乘积 8 bit"),
         ("双 8 路归约", "r0 = lane 0…7\nr1 = lane 8…15"),
         ("64 bit 有效写回", "r0/r1 各 32 bit\nvd[127:64] 清零")], y=1.98, h=1.42)
labeled_box(s, M, 3.72, 5.80, 1.64, "为什么做双结果",
            "单累加器会形成串行依赖；双部分和可映射到软件两条累加链，\n同时保持寄存器写回位宽不变。",
            PALE_TEAL, TEAL, 12.5, 10.6)
labeled_box(s, 6.66, 3.72, 6.01, 1.64, "位宽与验证",
            "每组上界 ∈ [−448, 512]，12 bit 足够；\n16/16 nibble 定位用例，逐位验证 r0/r1 与高位清零。",
            PALE_BLUE, CYAN, 12.5, 10.6)
takeaway(s, "双结果不是接口包装，而是把 16 路计算组织成两条可独立使用的归约流。")
finish(s, "docs/phase2/design.md §2；logs/03_unit_test.log", "INT4 指令本身是 INT4×INT4，不是单指令 W4A8。VDOT-LLM 中通过 ah/al 分解实现 W4A8，这一点在应用页说明。")

# 10 BitNet -----------------------------------------------------------------
s = new_slide("01 / BitNet 融合", "三值权重做进数据通路：零乘法器，4× 等效压缩",
              "W1.58A8：激活保持 INT8；权重 2-bit 定长；absmean 与 β·γ 在指令外完成")
# 左图
labeled_box(s, M, 1.96, 7.15, 3.70, "三值 lane：只做选择，不做乘法",
            "权重码：01 → +a    10 → −a    00 / 11 → 0\n\n16 个权重 × 2 bit = 32 bit\n16 路激活仍取完整 128 bit\n\n−128 取反需要 +128，因此 lane 必须取 9 bit\nEX2 与 INT4 共用两棵 12-bit 归约树",
            PALE_TEAL, TEAL, 13, 11.2)
box(s, 8.10, 1.96, 4.57, 3.70, PALE_ORANGE, LINE, True)
text(s, 8.32, 2.16, 4.12, 0.34, "为什么选择 2-bit 定长", 13, ORANGE, True, check=False)
text(s, 8.32, 2.68, 4.12, 2.58,
     "• 16 权重 = 32 bit，恰可打包进源寄存器\n\n• 理论 1.58-bit 变长打包在寄存器内无收益\n\n• 指令只保证整数部分逐位精确\n\n• 本实验中 Qwen 直接三值 PTQ 明显退化；QAT 效果需模型级验证",
     10.7, INK, check=True)
takeaway(s, "把权重格式、选择数据通路与量化边界一起设计，避免“只省存储、不省计算”。")
finish(s, "docs/phase2/design.md §3；docs/qat_ternary.md", "三值模式的 11 编码也归零，避免未初始化值被当成有效权重。4× 是相对 INT8 的等效存储压缩，不宣称模型精度不受影响。")

# 11 位宽与边界 -------------------------------------------------------------
s = new_slide("01 / 位宽与边界", "用推导而不是经验关闭三个“差一位”风险",
              "极值、保留编码、vl=0 与高位清零均进入单元回归和形式化")
table(s, ["风险点", "推导 / 语义", "实现与验证"], [
    ["INT8 最大正和", "8×128×128=131072；18 bit 上限仅 131071", "内部取 20 bit；极值向量覆盖"],
    ["三值 −128 取反", "−(−128)=+128，8 bit 无法表达", "lane 取 9 bit；边界用例覆盖"],
    ["INT4 / 三值组和", "INT4 [−448,512]；三值 [−1024,1024]", "双 12-bit 归约树"],
    ["非法配置", "vm=0、SEW/LMUL 非法、mode=3", "out_illegal；不写回、不污染 vd"],
    ["vl=0 / 高位", "vl=0 正常退休；单/双结果高位清零", "哨兵断言 + 形式化 P6/P7"],
], y=1.94, row_h=0.58, col=[1.20, 2.65, 2.10], size=10.1)
labeled_box(s, M, 5.22, CW, 0.88, "一个真实修复：香山 INT8 累加截断",
            "reduce(_+_) 曾推断为 16 bit，使 131072 截断为 0；改为 20-bit toWidth 折叠，重建 RTL/emu 后回归通过。",
            PALE_ORANGE, ORANGE, 11.5, 10.2)
takeaway(s, "位宽论证、边界向量与形式化性质三者相互印证，而不是依赖单点测试。")
finish(s, "docs/phase2/design.md；docs/PROGRESS.md T3.12", "这一页体现设计深度。可现场问评委：为什么 18 bit 不够？答案是有符号最大值 131071，而最大点积为 131072。")

# 12 香山集成 ---------------------------------------------------------------
s = new_slide("02 / 香山集成", "把自定义指令接入真实处理器流水，而不是停在模块仿真",
              "VFEX0 内新增 VDotUnit；复用向量译码、发射、流水与写回框架")
flow(s, [("指令进入", "OPIVV + funct6\nVecDecoder 识别三模式"),
         ("类型与配置", "FuType.vdot / VdotCfg\nSEW/LMUL/vm/vill 检查"),
         ("VDotUnit", "固定 3 cycle\n源操作数与模式同步流水"),
         ("提交与对拍", "向量写回 + difftest\nNEMU 作为参考")], y=2.02, h=1.48, size=11.0)
metric_cards(s, [("573", "香山 Scala 编译任务，0 error"),
                 ("7/7", "INT8 定向用例，0 mismatch"),
                 ("5/5", "非法配置程序内自检"),
                 ("DUAL=0", "INT4/三值双结果系统级用例")], y=3.88, h=1.30, label_size=10.2)
bullets(s, [
    "非法配置采用程序内自检：参考模型在陷阱提交时存在已知 CSR 滞后；该限制已记录，不用假 mismatch 掩盖设计问题。",
    "多条指令在飞曾暴露写回竞争；最小复现、pipeReg 修复与 chain=4 回归集中在第 17 页。",
], y=5.46, size=11.4, gap=0.02)
takeaway(s, "集成面集中在译码、FU 注册与 VDotUnit；系统级正确性由 emu + difftest 验证。")
finish(s, "patches/xiangshan-vdot.patch；docs/phase2/logs/xs_emu_*.log", "集成页只回答如何进入香山和系统级结果。写回缺陷不在此重复展开，留到形式化与缺陷闭环页。")

# 13 实测性能 ---------------------------------------------------------------
s = new_slide("02 / 实测性能", "0.5075 cycle/点积：实测 9.8×，11.8× 是 lane 不公平上界",
              "香山 emu · NITER=2000 · 三次重复极差 0 · per_iter=(C_kernel−C_empty)/2000")
bar_chart(s, ["vdot", "标量 8-lane", "RVV 16-lane"],
          [0.5075, 4.96, 6.00], M, 1.96, 7.10, 3.55,
          max_value=7.0, horizontal=True, color=TEAL, number_format="0.000")
text(s, M + 0.10, 5.45, 6.90, 0.26, "每迭代净周期（扣除 empty 内核，越低越好）",
     9.3, GREY, align=PP_ALIGN.CENTER, check=False)
for i, (num, label, accent) in enumerate([
        ("9.8×", "INT8 对标量 · 主结论", TEAL),
        ("11.8×", "INT8 对 RVV · 上界", CYAN),
        ("三模式", "系统级正确性已全部闭环", ORANGE)]):
    labeled_box(s, 8.04, 1.96 + i * 1.20, 4.63, 1.04, num, label,
                PALE_TEAL if i == 0 else (PALE_BLUE if i == 1 else PALE_ORANGE), accent,
                19, 10.2)
takeaway(s, "口径边界：单条在飞、仿真器实测；不得把该数字外推为整程序或整机持续吞吐。")
finish(s, "docs/phase2/logs/xs_emu_perf_*.log；perf_analysis.md §6", "先解释为什么有两个加速比。RVV 使用 16 lane，而 vdot 是 8 元素点积，因此 11.8 倍是上界，9.8 倍才是 lane 公平主结论。")

# 14 综合与面积 -------------------------------------------------------------
s = new_slide("02 / 前端综合", "三模式增加面积，但关键路径深度不变",
              "Yosys generic 用于同流程对照；55nm PDK 映射用于标准单元面积；二者都不是后端签核")
bar_chart(s, ["INT8 单模式", "三模式"], [4187, 7427], M, 1.96, 5.20, 2.92,
          max_value=8500, horizontal=False, color=TEAL, number_format="0")
text(s, M + 0.1, 4.96, 5.0, 0.25, "generic 通用单元数（同一综合口径）",
     9.2, GREY, align=PP_ALIGN.CENTER, check=False)
table(s, ["指标", "INT8 单模式", "三模式"], [
    ["通用单元", "4,187", "7,427"],
    ["触发器", "172", "356"],
    ["最长 R2R", "25 级", "25 级"],
    ["MAC/cycle", "8", "8 / 16 / 16"],
], x=6.18, y=1.96, w=6.49, row_h=0.43, col=[1.35, 1.1, 1.3], size=10.0)
metric_cards(s, [("+77.4%", "单元增量，新增 INT4/三值通路"),
                 ("15,653.52 µm²", "55nm PDK 逻辑综合面积"),
                 ("4,936 / 358", "PDK 映射单元 / FF；门级 3047/3047")], y=5.26, h=1.00, num_size=17, label_size=8.7)
takeaway(s, "面积换吞吐是量化取舍：三模式吞吐扩展落地，关键路径仍 25 级；PDK 时序需看后端报告。")
finish(s, "docs/phase4/05/06/07；scripts/synth_pdk55.sh", "generic 单元不是 GE，也不是平方微米。55nm 15,653.52 是逻辑综合面积，不含布线、线面积和 SRAM。后端标准单元面积另为 17,666.88。")

# 15 验证体系 ---------------------------------------------------------------
s = new_slide("02 / 验证体系", "从模块到系统：仿真、对拍、形式化与压力测试分层闭环",
              "每层回答不同问题；任何单层结果都不被外推到另一层")
rows = [
    ["单元级", "三模式向量 / Chisel / C 模型 / 行覆盖", "3047/3047 · 3047/3047 · 55/55"],
    ["协同级", "NEMU ↔ 金标准 ↔ RTL；RVV 基线", "3032 / 4551 字 · 0 mismatch · 1513/1513"],
    ["系统级", "香山 emu 定向 / 非法 / 双结果", "7/7 · 5/5 · DUAL fails=0"],
    ["程序级", "FU difftest chain=1/4", "3 配置 ×16 ×2 全 PASS"],
    ["压力", "三模式随机连续 vdot", "1,050,000 条 / 0 fail"],
    ["形式化", "VDot.v 模块级：SAT 时间归纳 + 变异测试", "7 条性质 / 无界证明"],
]
table(s, ["验证层", "方法", "实测结果"], rows, y=1.94, row_h=0.54,
      col=[0.85, 2.75, 2.55], size=11.0)
takeaway(s, "验证策略的核心是“同一语义、多层独立实现、逐位对拍”，并辅以无界性质证明。")
finish(s, "全量测试与验证报告 §0–§4", "55/55 是 Verilator 行覆盖率，不是完整功能覆盖率；形式化只针对模块级 VDot.v，系统集成由 emu 和程序级 difftest 覆盖。")

# 16 原始日志证据 -----------------------------------------------------------
s = new_slide("02 / 原始日志证据", "从结论回到原始输出：单元、协同与形式化均可直接核验",
              "以下摘录来自随包日志；复跑命令与完整文件同时提供")
for x, title, body, accent in [
    (M, "单元回归｜03_unit_test.log",
     "cases_total       : 3047\ncases_pass        : 3047\ncases_fail        : 0\nlatency_write     : 3 cycle\nthroughput        : 1 inst/cycle\nmac_per_cycle     : 8 / 16 / 16\nRESULT            : PASS", TEAL),
    (4.75, "NEMU 协同｜01_nemu_cosim.log",
     "cases_expected    : 3032\nword_expected     : 4551\nword_observed     : 4551\ncases_fail        : 0\nnemu_exit_code    : 0\nboundary_checks   : 三模式 PASS\nRESULT            : PASS", CYAN),
    (8.84, "形式化｜10_formal_vdot.log",
     "Induction step proven: SUCCESS!\nFORMAL VDot (induction): PASS\n\nMUTATION: PASS\n（改错参考模型 → 证明失败）\n\nFORMAL VDot: PASS", ORANGE),
]:
    box(s, x, 1.98, 3.82, 3.90, RGBColor(0x10,0x1D,0x31), None, True)
    text(s, x+0.16, 2.16, 3.50, 0.46, title, 11.2, accent, True, check=False)
    text(s, x+0.18, 2.82, 3.46, 2.70, body, 10.8, WHITE, font=MONO, check=True)
text(s, M, 6.00, CW, 0.30,
     "复跑：bash scripts/run_unit_tests.sh  ｜  python3 tests/run_nemu_cosim.py  ｜  bash scripts/formal_vdot.sh",
     11.3, NAVY, True, MONO, align=PP_ALIGN.CENTER, check=False)
takeaway(s, "页面数字与原始日志逐行对应；55/55 为 Verilator 行覆盖率，不改称功能覆盖率。")
finish(s, "02_相关证明材料/02、03、10；scripts/run_all.sh", "这一页不再增加新结论，而是让评委看到证据形态。可现场打开日志或执行三条复跑命令。")

# 17 形式化与缺陷闭环 -------------------------------------------------------
s = new_slide("02 / 形式化与缺陷闭环", "无界证明 + 变异测试 + 真实缺陷复现，构成可信度闭环",
              "证明非空真；发现的问题有最小复现、根因、修复和回归")
labeled_box(s, M, 1.94, 5.78, 3.82, "VDot.v 模块级：7 条性质",
            "P1 三模式写回正确性\nP2 valid 对齐 / P3 非法脉冲\nP4 互斥 / P5 dirty / P6 高位清零\nP7 vl=0 不写回\n\ninduction length 3 收敛 → 无界证明\n变异测试 12 秒报 FAIL\n不含香山集成、Chisel 包装与异常注入",
            PALE_TEAL, TEAL, 13, 11.0)
labeled_box(s, 6.70, 1.94, 5.97, 3.82, "真实缺陷：多条 vdot 在飞写回错误",
            "最小复现：2 条期望 78/10，实测 10/10；\n3 条期望 78/10/60，实测 78/60/60。\n\n排除：加载、延迟、测试程序、通用路径。\n根因：当前输入 vs1/vs2 与三拍后的 pdest 错位。\n修复：pipeReg 流水源操作数与模式。\n回归：chain=4，三模式 ×16 全 PASS。",
            PALE_ORANGE, ORANGE, 13, 11.0)
takeaway(s, "高质量验证不仅展示“全 PASS”，也展示曾如何发现真实问题并证明修复有效。")
finish(s, "docs/phase4/10_formal_vdot.log；docs/phase3/08_fu_difftest_chain4_fixed.log", "形式化的边界要说明：不包括香山集成层、Chisel 包装和异常注入；这些由其他层验证覆盖。")

# 18 工具链 -----------------------------------------------------------------
s = new_slide("02 / 工具链补丁与使用生态", "让指令真正“可写、可编、可跑”，同时保留零依赖使用路径",
              "GNU/Spike/LLVM/Clang 本地补丁 + C intrinsic + 汇编宏；正向、门控负向与端到端检查齐全")
table(s, ["组件", "交付内容", "验证结果"], [
    ["GNU as / objdump", "binutils 补丁，三条指令定义", "汇编/反汇编编码一致"],
    ["spike", "三条指令语义与编码注册", "3032 条向量 rc=0"],
    ["LLVM", "MC + IR intrinsic + Xcievdot gate", "llc / FileCheck / e2e 全 PASS"],
    ["Clang", "三条 RVV builtin", "正例 / 负例 / e2e 全 PASS"],
    ["零依赖路径", "riscv_vdot.h + vdot_macros.inc", "NEMU 实测 vdot=0x78"],
], y=1.94, row_h=0.51, col=[1.15, 2.75, 2.20], size=11.0)
labeled_box(s, M, 5.00, CW, 1.05, "端到端不是“能生成汇编”就结束",
            "C / LLVM IR → clang 或 llc → GNU as → ld → spike 实跑，结果 0x78；未启用 Xcievdot 时按预期拒绝。",
            PALE_BLUE, CYAN, 11.8, 10.4)
takeaway(s, "本地工具链补丁提升可用性；即使不采用补丁，也能通过 intrinsic 与宏使用指令。")
finish(s, "docs/phase3/09–17；patches/；include/", "LLVM 端到端还处理了类型 m1/m2、code model 和 vtype 包装等真实问题，说明工具链不是纸面声明。")

# 19 vdotlang ---------------------------------------------------------------
s = new_slide("02 / vdotlang", "用 Python kernel 语言表达 vdot：从 @ol.jit 到真实指令执行",
              "主链路保持简单；运行期循环、动态形状、quantize 与 SPMD 等细节见专题报告")
flow(s, [("@ol.jit", "Python kernel\n追踪并构建 IR"),
         ("IR / 编译器", "寄存器分配\n循环与地址生成"),
         ("汇编 / LLVM IR", "vdot 指令族\nllc / GNU as / ld"),
         ("spike / NEMU", "真实执行与读回\nnumpy 参考对拍")], y=2.02, h=1.52, size=11.2)
metric_cards(s, [("28/28", "spike 后端"),
                 ("27/27", "numpy 参考 / LLVM 后端"),
                 ("7/7", "tile 级 SPMD"),
                 ("4", "spike / NEMU / numpy / LLVM")], y=3.94, h=1.30, label_size=10.0)
labeled_box(s, M, 5.34, CW, 0.90, "能力边界",
            "tile 级 SPMD 是 NumPy 模型，不是 Verilator RTL；真 RTL 由 RiscvTpu 独立回归覆盖。",
            PALE_ORANGE, ORANGE, 11.4, 10.6)
takeaway(s, "价值：降低自定义指令的编程门槛，并复用同一数值语义；不把 Python 模型包装成 RTL 实测。")
finish(s, "docs/vdotlang.md；docs/phase3/18_vdotlang.log", "主线只讲编译链、四个后端和结果。语言特性清单留给专题报告或问答。")

# 20 RiscvTpu 演进 ----------------------------------------------------------
s = new_slide("03 / RiscvTpu 演进", "RiscvTpu 是独立系统扩展支线：复用 RISC-V 控制与描述符模型",
              "目标是验证 tile 数据通路、设备化和多 tile 扩展；不与 vdot 的 9.8× 实测混算")
for i, (ver, title, body, accent) in enumerate([
    ("V1", "tile 数据通路", "描述符驱动 GEMM/COPY/QUANT\n8 个 SV 模块\nint8 / int4 / 三值同流水", TEAL),
    ("V1.5", "数字设备外壳", "SQ/CQ、DMA、L2、MSI-X\nPCIe 数字 EP 与驱动接口\n主机命令与搬数路径", CYAN),
    ("V2.0", "多 tile 与多数值", "4 tile + 简化 NoC + L2\n调度 / 事件 / barrier\nfp8 / bf16 / group / 稀疏", ORANGE),
]):
    labeled_box(s, M + i * 4.08, 2.00, 3.84, 2.28, ver + " · " + title, body,
                PALE_TEAL if i == 0 else (PALE_BLUE if i == 1 else PALE_ORANGE), accent, 14, 11.4)
metric_cards(s, [("87/87", "RiscvTpu 总回归"),
                 ("41/41 + 28/28", "V1 tile 与设备级 difftest"),
                 ("14 + 7", "V1.5 / V2 专项脚本"),
                 ("37", "lint 目标零告警")], y=4.68, h=1.34, label_size=10.0)
takeaway(s, "验证方式：独立 RTL/Verilator 回归，加上香山 emu 的寄存器与 COPY 描述符设备探针。")
finish(s, "RiscvTpu/docs/01–09；RiscvTpu/tests/run_tpu_tests.py", "本页不做同一应用贯通 vdot、MXU 和 LLM 的宣称，也不展开 TOPS。后续三页分别说明系统外壳、集群与 emu/综合证据。")

# 21 V1.5 -------------------------------------------------------------------
s = new_slide("03 / V1.5 系统外壳", "在 RTL / 仿真中形成主机接口与数字设备外壳",
              "命令、搬数、片上存储、中断和驱动接口形成统一框架；未做真实链路训练或真卡实测")
flow(s, [("主机接口", "tpu_lib / 描述符生成器\nLinux 驱动可编译"),
         ("命令面", "BAR0 / SQ/CQ ×4 / doorbell\n64 B 描述符 / CQ 回写"),
         ("数据面", "SG-DMA ×4 / AXI4 512 bit\n4 MiB ECC L2 / tile adapter"),
         ("事件面", "MSI-X 4 队列 + 错误向量\n错误码与计数器")], y=2.00, h=1.54, size=11.0)
metric_cards(s, [("14/14", "V1.5 专项脚本"),
                 ("4 MiB", "带 SECDED 的片上 L2"),
                 ("4 + 1", "队列中断 + 错误向量")], y=3.92, h=1.30, label_size=10.2)
bullets(s, [
    "系统用例覆盖 DMA→L2→GEMM/COPY→DMA、非法精度、BAR0 越界、队列回绕与错误注入。",
    "驱动可编译；真卡后端在无卡环境诚实 SKIP。openCologne 是 Gen1 x1 协议栈验证，不是 Gen4 PHY。",
], y=5.48, size=11.2, gap=0.02)
takeaway(s, "V1.5 证明的是数字系统接口和仿真闭环；真实 PCIe PHY、链路训练与真卡运行不在当前证据内。")
finish(s, "RiscvTpu/scripts/v15_*.sh；RiscvTpu_V1.5_V2_特性说明.md", "本页保留系统框架和 14/14 结果，次级 ECC 数量与重叠周期放在专题文档。")

# 22 V2.0 -------------------------------------------------------------------
s = new_slide("03 / V2.0 集群与数值", "四个 tile 共享可调度、可隔离的数据通路",
              "NoC + 共享 L2 + 调度/事件/barrier + HBM2e 数字接口 + 多数值扩展")
bar_chart(s, ["int8 K=512", "int8 K=1024", "int8/fp8 K=2048"],
          [48.3, 94.6, 97.25], M, 1.96, 6.25, 3.55,
          max_value=110, horizontal=True, color=CYAN, number_format="0.00")
text(s, M + 0.10, 5.45, 6.05, 0.24, "int8 · WPB=2 · RD_LATENCY=0 · 组合读 · 利用率（%）", 9.2, GREY,
     align=PP_ALIGN.CENTER, check=False)
labeled_box(s, 7.22, 1.96, 5.45, 1.56, "集群与同步",
            "4 tile 并发；单 tile 故障隔离\n简化星型 NoC；64×64 work item\nOP_BAR / 跨 cluster barrier",
            PALE_TEAL, TEAL, 12.5, 10.4)
labeled_box(s, 7.22, 3.70, 5.45, 1.56, "存储与数值",
            "HBM2e 数字接口 + L2 缓存\nint4 group / fp8 / bf16 / 2:4 稀疏\nWPB=2：1024 MAC/tile/cycle",
            PALE_BLUE, CYAN, 12.5, 10.4)
takeaway(s, "开源 HBM 路径 A 已提供周期精准 DFI PHY 模型；真实 HBM2e PHY 与签核仍是后续项。")
finish(s, "RiscvTpu/scripts/v2_*.sh；integ_phy_test.sh", "97.25% 等数字来自仿真利用率，不是实测芯片利用率。HBM 周期样例仅用于自检与趋势分析。")

# 23 RiscvTpu 集成与综合 ----------------------------------------------------
s = new_slide("03 / emu 设备接入与综合", "Verilated tpu_top 已通；安路 tpu_top 综合仍未闭环",
              "T3a / T3b / T4 / Yosys 四条证据链分别覆盖设备、RTL、存储趋势与可综合性")
table(s, ["工作项", "方法", "结果"], [
    ["T3a 寄存器级", "emu 裸机访问 TPU MMIO", "TPU 52545650 00000027 00001234"],
    ["T3a 描述符级", "COPY D2D 描述符链", "PASS 0000000A 00000001"],
    ["T3b-lite / 完整版", "AXI-Lite 对拍 / Verilated tpu_top 作设备", "RTL vs REF PASS；寄存器+COPY 均 PASS"],
    ["T4 存储模型", "DRAM 监视器 + 参数扫描", "256B 交织 stall 降约 244×"],
    ["Yosys 通用综合", "完整 tpu_top / tpu_mxu_fp", "218,735 / 51,646 单元"],
    ["安路综合", "tpu_mxu synth_anlogic", "102,091 单元；tpu_top 仍卡 memory_libmap"],
], y=1.94, row_h=0.55, col=[1.20, 2.65, 2.75], size=10.6)
takeaway(s, "边界：通用综合单元数不是 FPGA 布局布线结果；tpu_top 的 synth_anlogic 尚未闭环。")
finish(s, "docs/phase4/49–57；RiscvTpu/sim/emu/", "T3b 完整版把 emu 的设备后端从 C 模型换成 Verilated tpu_top，这是系统集成的重要深化。存储模型只用于趋势评估。")

# 24 VDOT-LLM 架构 ----------------------------------------------------------
s = new_slide("04 / VDOT-LLM", "把指令放进真实小千问：线性层走 vdot，控制流留在宿主",
              "Qwen2.5-0.5B-Instruct · INT8 / INT4(W4A8 分解) / 三值三种量化口径")
flow(s, [("文本与 tokenizer", "真实 Qwen2.5 模型\n提示词与 token 序列"),
         ("Transformer 控制流", "NumPy：RMSNorm/RoPE/GQA\nSwiGLU/KV cache/lm_head"),
         ("QLinear", "权重按行 / 激活按向量量化\n线性层映射到 vdot 指令族"),
         ("执行与验证", "NumPy 端到端生成\nNEMU 裸机逐位对拍")], y=1.96, h=1.48)
table(s, ["量化口径", "指令", "整数算术"], [
    ["INT8 W8A8", "vdot.vv", "int8×int8 → int32"],
    ["INT4 W4A8", "vdot4x2.vv", "a=16·ah+al；两条指令复用权重"],
    ["三值", "vtdot.vv", "w∈{−1,0,1} 加减 + absmean scale"],
], y=3.76, row_h=0.46, col=[1.30, 1.35, 3.45], size=11.0)
labeled_box(s, M, 5.46, CW, 0.82, "重要边界",
            "完整权重 943 MiB，无法装入 NEMU 8 MiB 裸机 RAM；采用 NumPy 预填充 + 解码按步路由 NEMU。",
            PALE_ORANGE, ORANGE, 10.8, 9.8)
takeaway(s, "这是应用级正确性验证，不是“整模型一次性驻留 NEMU”，也不是硬件推理速度测量。")
finish(s, "docs/submission/VDOT_LLM端侧推理.md；vdot_llm/README.md", "vdot4x2 是 INT4×INT4，应用里通过 ah/al 无损分解实现 W4A8，代价是每 16 元素两条指令。不要说成单指令 W4A8。")

# 25 VDOT-LLM 结果与 QAT ----------------------------------------------------
s = new_slide("04 / 应用证据与 QAT", "每模式 5 个代表层逐位一致；QAT 在合成任务上较 PTQ 有所恢复",
              "应用证明三种指令可承载真实模型代表层的整数计算；QAT 效果仍需模型级验证")
labeled_box(s, M, 1.94, 5.20, 3.88, "VDOT-LLM 结果",
            "端到端：NumPy/INT8 宿主生成 17 token\n模拟体验：一条命令生成 8 token\n\n完整前向捕获 169 层；每模式选 5 个代表层逐位验证\nINT8 / INT4 / 三模式：max_abs_diff=0\nNEMU 解码 2 token 与 NumPy 一致\n\n内核反汇编可见 0xFE2081D7",
            PALE_TEAL, TEAL, 13, 10.7)
bar_chart(s, ["Float", "PTQ 三值", "QAT 三值"], [0.881, 0.590, 0.687],
          6.22, 1.94, 6.45, 3.58, max_value=1.0, horizontal=False,
          color=ORANGE, number_format="0.000")
text(s, 6.32, 5.47, 6.25, 0.26, "合成任务准确率：PTQ 掉点，QAT 回升 +0.097",
     9.5, GREY, align=PP_ALIGN.CENTER, check=False)
takeaway(s, "边界：QAT 是 64→64→8 的合成 MLP，不是 Qwen 三值化；vtdot 与 numpy 已逐位一致。")
finish(s, "vdot_llm/out/evidence；build/vdot_llm_demo_sim.log；qat_ternary_output.log", "NEMU 解码约 63 秒每 token，主要来自逐 matvec 启动进程，不代表硬件性能。QAT 实验只证明方向性。")

# 26 FPGA -------------------------------------------------------------------
s = new_slide("04 / 安路 FPGA 实物", "从仿真走向实物：自检、交互、取指执行、MLP 与掉电常驻",
              "PotatoPie V4.3 · EG4S20NG88 · TD 5.6.4 · AL-Link JTAG · CH340 UART")
table(s, ["阶段", "内容", "TD 实测资源 / 时序", "实物结果"], [
    ["A", "VDot 三模式 24 向量", "1,864 LUT / 13 DSP / 11.575 ns", "24/24 OK + RGB 白灯"],
    ["A+", "交互式串口控制台", "1,910 LUT / 1,499 REG / 15.771 ns", "demo 24/24 + 手动命令"],
    ["B", "迷你 RISC-V 核执行 vdot", "17,611 LUT / 3,791 FF / 28.805 ns", "273 条 trace，12,436 B，FAIL=0"],
    ["C", "2 层 int8 MLP", "1,912 LUT / 12 DSP / 13.791 ns", "76 B 与 numpy 逐位一致"],
    ["Flash", "P25Q16H SPI Flash 常驻", "烧录 + verify_spi 回读", "断电重启与 JTAG 版逐字节一致"],
], y=1.94, row_h=0.58, col=[0.55, 1.85, 2.45, 2.20], size=10.4)
labeled_box(s, M, 5.34, CW, 0.90, "上板调试也形成证据",
            "TD 曾把 1 KB 异步读 RAM 展开成 8,192 FF，导致 47,480 LUT 超限；缩减数据字并重跑后通过，全过程保留日志。",
            PALE_BLUE, CYAN, 10.8, 9.7)
takeaway(s, "边界：这是低端 FPGA 上的模块级、自检、迷你核与小 MLP；不是完整 RiscvTpu 或 0.5B 模型上板。")
finish(s, "docs/phase4/11–48；docs/fpga_anlogic.md", "Phase B 的意义是 vdot 真正作为指令被取指、译码和执行；Flash 常驻证明不是一次性的 JTAG 演示。")

# 27 后端流程 ---------------------------------------------------------------
s = new_slide("05 / 后端 RTL-to-GDS", "VDot 模块完成 21/21 步物理实现，最终 GDS 已生成",
              "ECOS Studio + ECC nightly · ICS55 55nm · 100 MHz（10 ns）· 自包含 VDot.v")
flow(s, [("01–04", "Yosys 综合\n预/后布局规划\n宏单元布局"),
         ("05–10", "Preplace / DreamPlace\nCTS / 合法化\nSizer 时序优化"),
         ("11–12", "布线\nFiller 填充"),
         ("13–20", "LVS / DRC / LEC\nRCX / STA / Power\nAntenna / EMIR"),
         ("21", "Harden\nGDS + LEF + LIB\n设计摘要与签核")], y=2.04, h=1.70, accent=ORANGE, size=10.6)
metric_cards(s, [("21 / 21", "全部步骤 Success"),
                 ("44m48s", "总墙钟时间"),
                 ("3,122.51 MB", "峰值内存"),
                 ("15.4 MB", "最终 GDS")], y=4.18, h=1.38, accent=ORANGE, label_size=10.0)
text(s, M, 5.82, CW, 0.34,
     "输入：rtl/verilog/VDot.v + 100 MHz 约束　｜　每步报告、日志与 checklist 随包提交",
     11.6, NAVY, True, align=PP_ALIGN.CENTER, check=False)
takeaway(s, "后端证据覆盖完整流程，不是只展示最终版图；UID 与 RCX 环境修复过程详见后端报告。", color=ORANGE)
finish(s, "ECOS ws_vdot_full；02_相关证明材料/09_后端物理实现证据", "主页面只讲流程和结果。工具环境修复作为工程细节放在后端报告第 8 章。")

# 28 后端 PPA 与时序 --------------------------------------------------------
s = new_slide("05 / 后端 PPA 与多角时序", "100 MHz 约束下 Setup/Hold 全收敛，实现 Fmax 132 MHz",
              "RCX 后、多 corner、布线后 STA；Setup/Hold TNS 均为 0")
metric_cards(s, [("42,683.4 µm²", "Die Area；Core 41,046.6 µm²"),
                 ("17,666.88 µm²", "最终标准单元面积"),
                 ("0.7405 mW", "Total Power @1.2 V"),
                 ("8,720", "placed cells；400 IO / 8,115 nets")], y=1.94, h=1.20, accent=ORANGE, num_size=20)
table(s, ["Corner", "Setup WNS", "Setup TNS", "Hold WNS", "Hold TNS", "状态"], [
    ["TYP_25 / TYPICAL", "+2.448 ns", "0", "+0.210 ns", "0", "PASS"],
    ["MIN_m40 / Cworst", "+2.90 ns", "0", "+0.11 ns", "0", "PASS"],
    ["MIN_m40 / RCworst", "+2.96 ns", "0", "+0.10 ns", "0", "PASS"],
    ["MIN_m40 / Cbest", "+2.97 ns", "0", "+0.10 ns", "0", "PASS"],
    ["MIN_m40 / RCbest", "+2.94 ns", "0", "+0.10 ns", "0", "PASS"],
], y=3.46, row_h=0.42, col=[1.75, 1.05, 0.75, 1.0, 0.75, 0.65], size=10.5,
          header_fill=ORANGE)
takeaway(s, "口径：132 MHz 仅为 VDot 模块当前实现 Fmax；不是整芯片保证频率。", color=ORANGE)
finish(s, "VDot_design_summary.txt；18_sta.rpt；19_power_analysis.rpt", "主结果 Setup WNS +2.448 ns、Hold WNS +0.100 ns，关键路径 7.55 ns。多角表显示五组均 PASS。早期 pre-layout 估算不在主答辩使用。")

# 29 GDS 与物理验证 ---------------------------------------------------------
s = new_slide("05 / 最终 GDS 与物理验证", "版图可读、连接一致、逻辑等价：DRC 0 / LVS MATCHED / LEC IDENTICAL",
              "GDS / LEF / LIB / PNG 与原始报告均随包提交")
add_picture(s, "docs/submission/images/backend_klayout_gds.png", M, 1.94, w=7.20, h=4.50)
labeled_box(s, 8.14, 1.94, 4.53, 1.08, "DRC",
            "CLEAN · 0 violations", PALE_ORANGE, ORANGE, 13, 12)
labeled_box(s, 8.14, 3.18, 4.53, 1.08, "LVS",
            "MATCHED · 0 open / 0 short", PALE_TEAL, TEAL, 13, 11)
labeled_box(s, 8.14, 4.42, 4.53, 1.08, "Post-route LEC",
            "Circuits are IDENTICAL", PALE_BLUE, CYAN, 13, 11)
text(s, 8.18, 5.76, 4.45, 0.62,
     "VDot_harden.gds\nSHA256 36c94d67…315038", 9.8, GREY, font=MONO, check=False)
takeaway(s, "边界：VDot 模块级 GDS，不含 IO pad、封装、模拟 IP 与全芯片电源网络；未流片。", color=ORANGE)
finish(s, "VDot_harden.gds；14_drc.rpt；13_lvs.rpt；16_post_route_lec.rpt", "LVS 报告 400 IO、21,893 instance、8,115 net 两边一致；LEC 由 Kepler Formal 给出 IDENTICAL。")

# 30 签核与可复现 -----------------------------------------------------------
s = new_slide("05 / 签核与复现", "65 项通过、0 项阻塞；关键结论可回到原始产物与复跑脚本",
              "签核状态与未覆盖项同页披露；材料索引与完整命令见 00_材料清单")
labeled_box(s, M, 2.00, 5.52, 3.72, "后端签核清单",
            "65 pass / 0 blocked\n4 advisory warning / 1 unavailable\n\nDRC / LVS / LEC / STA 已通过\nEMIR：87,949 项、0 violation\n\n天线规则缺失 → unavailable\nEMIR 占位工艺 → advisory",
            PALE_ORANGE, ORANGE, 14, 11.6)
labeled_box(s, 6.50, 2.00, 6.17, 3.72, "复现与交付",
            "bash scripts/run_all.sh\nbash scripts/formal_vdot.sh\ncd RiscvTpu && python3 tests/run_tpu_tests.py\nbash vdot_llm/tests/demo_sim.sh\n\n技术文档 / 原始日志 / 源码快照\nGDS / 各步报告 / 7 段解说视频\n均按 00_材料清单 统一索引",
            PALE_TEAL, TEAL, 14, 11.0)
takeaway(s, "21/21 是流程成功；65/0/4/1 是签核清单。两者不混用，advisory 也不包装成 foundry 签核。")
finish(s, "VDot_signoff_checklist.json；00_材料清单.pdf；scripts/", "保留签核与四条总入口。详细文件数量、目录和逐条命令由材料清单承担，避免本页过密。")

# 31 边界与路线 -------------------------------------------------------------
s = new_slide("06 / 边界与下一步", "已闭环的部分做透，未闭环的部分明确拆解",
              "所有性能、面积、频率与应用结论均限定在对应验证层级")
table(s, ["方向", "当前可宣称", "明确不宣称 / 下一步"], [
    ["指令与系统", "INT8 emu 9.8×；11.8×为 RVV 上界；三模式正确性全绿", "不外推整程序或整机吞吐"],
    ["后端", "VDot 模块 21/21；DRC/LVS/LEC；GDS", "不是整颗 SoC；未流片；天线/EMIR 非 foundry 签核"],
    ["FPGA", "A/A+/B/C 上板；Flash 常驻", "不是完整 RiscvTpu 或 0.5B 模型上板"],
    ["VDOT-LLM", "每模式 5 个代表层逐位一致；宿主端到端生成", "非整模型驻留 NEMU；QAT 仍需模型级验证"],
    ["RiscvTpu", "87/87；emu 集成；通用综合", "补 memory_libmap、真实 PHY、PDK 与规模扩展"],
], y=1.94, row_h=0.66, col=[1.0, 2.65, 2.85], size=10.6)
text(s, M, 5.90, CW, 0.32,
     "后续优先级：三值通路优化 → RiscvTpu 存储/综合闭环 → 真实 DDR4/HBM 表征 → 更完整应用与物理验证",
     10.2, CYAN, True, check=False)
takeaway(s, "工程判断：优先补接口、存储与签核短板，再扩大阵列规模；不以未验证指标包装完成度。")
finish(s, "整体设计总览 §7；RiscvTpu/TODO.md；docs/PROGRESS.md", "这页用于回答评委对边界的追问。每一项都能指出当前证据和后续工程动作。")

# 32 结束页 -----------------------------------------------------------------
s = new_slide("", "", dark=True)
box(s, 0, 0, W, 0.10, ORANGE, None)
text(s, M, 0.80, CW, 0.28, "启煊Vdot · 2026 CIE · 总结", 11,
     RGBColor(0xA8, 0xD4, 0xD8), True, MONO, check=False)
text(s, M, 1.44, CW, 0.98, "一组指令，核心前后端闭环，多层可信证据", 32, WHITE, True, check=False)
text(s, M, 2.62, CW, 0.56,
     "指令创新不是终点：可验证、可编程、可集成，并完成核心模块与小设计上板及 VDot GDS，才构成完整设计。",
     15, RGBColor(0xC9, 0xD9, 0xE9), check=False)
for i, (title, body) in enumerate([
    ("功能闭环", "3047 / 3032 / 105 万\n形式化 · 香山 emu · difftest"),
    ("系统与应用扩展", "RiscvTpu 87/87\nVDOT-LLM 每模式 5 代表层一致"),
    ("工程闭环", "FPGA A/A+/B/C + Flash\n55nm 21/21 · GDS · DRC/LVS"),
]):
    x = M + i * 4.08
    box(s, x, 3.72, 3.84, 1.46, NAVY2, RGBColor(0x2C, 0x52, 0x77), True)
    text(s, x + 0.18, 3.94, 3.48, 0.34, title, 14, RGBColor(0x72, 0xD5, 0xDB), True, check=False)
    text(s, x + 0.18, 4.43, 3.48, 0.54, body, 10.5, RGBColor(0xC9, 0xD9, 0xE9), check=False)
text(s, M, 5.94, CW, 0.52, "谢谢评审 · 欢迎提问", 24, WHITE, True, check=False)
text(s, M, 6.62, CW, 0.26,
     "仓库：https://github.com/qixuan-cn/cie2026-qxriscv-xiangshan-vdot",
     9.5, RGBColor(0x91, 0xA9, 0xC2), font=MONO, check=False)
finish(s, notes="结束时回到一句话：同一条编码空间承载三种数值模式，双结果和三值免乘法形成差异化；前后端和系统应用证据构成完整闭环。随后进入问答。")

# 文档属性、保存与结构校验 ---------------------------------------------------
prs.core_properties.title = "启煊Vdot：从 vdot 指令族到 GDS"
prs.core_properties.subject = "2026 CIE 答辩：指令、验证、系统、应用、FPGA 与后端"
prs.core_properties.author = "启煊Vdot"
prs.core_properties.keywords = "RISC-V, vdot, XiangShan, RiscvTpu, VDOT-LLM, FPGA, GDS"
prs.core_properties.comments = "合并版 32 页；关键数字均来自随包证据。"

assert len(prs.slides) == TOTAL, f"slide count {len(prs.slides)} != {TOTAL}"
OUT.parent.mkdir(parents=True, exist_ok=True)
prs.save(str(OUT))

# 重新打开检查：标题、讲稿、边界、图表数据、形状范围
check = Presentation(str(OUT))
issues = []
notes_count = 0
chart_count = 0
for idx, slide in enumerate(check.slides, 1):
    if slide.has_notes_slide and slide.notes_slide.notes_text_frame.text.strip():
        notes_count += 1
    for shape in slide.shapes:
        if shape.left < 0 or shape.top < 0 or shape.left + shape.width > check.slide_width + 1000 \
                or shape.top + shape.height > check.slide_height + 1000:
            issues.append(f"p{idx}: shape out of slide: {shape.name}")
        if shape.has_chart:
            chart_count += 1
            chart = shape.chart
            for series in chart.series:
                if len(series.values) == 0:
                    issues.append(f"p{idx}: empty chart series")

# 文本估算：使用 Noto Sans CJK / DejaVu Sans Mono 的真实字宽做保守检查
font_cjk_path = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
font_mono_path = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
font_cache = {}
overflow = []
for idx, value, x, y, w, h, size, family in layout_checks:
    if y + h > 6.98:
        overflow.append(f"p{idx}: text below footer: {value[:36]}")
        continue
    fp_key = (family, round(size * 96 / 72))
    if fp_key not in font_cache:
        path = font_mono_path if family == MONO else font_cjk_path
        font_cache[fp_key] = ImageFont.truetype(path, fp_key[1], index=0 if family == MONO else 2)
    fp = font_cache[fp_key]
    max_px = w * 96
    lines = 0
    for segment in value.split("\n"):
        cur = ""
        lines += 1
        for ch in segment:
            if fp.getlength(cur + ch) > max_px and cur:
                lines += 1
                cur = ch
            else:
                cur += ch
    required = lines * size * 1.28 / 72
    if required > h + 0.08:
        overflow.append(f"p{idx}: possible text overflow {required:.2f}>{h:.2f}in: {value[:46]}")

REPORT.parent.mkdir(parents=True, exist_ok=True)
with REPORT.open("w", encoding="utf-8") as f:
    f.write(f"file={OUT}\nslides={len(check.slides)}\nnotes={notes_count}\ncharts={chart_count}\n")
    f.write(f"layout_text_checks={len(layout_checks)}\n")
    f.write("structure_issues:\n" + ("\n".join(issues) if issues else "none") + "\n")
    f.write("possible_text_overflow:\n" + ("\n".join(overflow) if overflow else "none") + "\n")
print(f"saved {OUT}")
print(f"slides={len(check.slides)} notes={notes_count} charts={chart_count}")
print(f"structure_issues={len(issues)} possible_text_overflow={len(overflow)}")
print(f"report={REPORT}")
if issues:
    raise SystemExit(2)
