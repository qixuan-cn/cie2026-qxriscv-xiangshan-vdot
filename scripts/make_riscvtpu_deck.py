#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 RiscvTpu V1.5 / V2.0 补充答辩 PPT（6 页，接在 12 页主答辩之后）。

用法：PYTHONPATH=/tmp/vidlib python3 scripts/make_riscvtpu_deck.py [输出路径]
依赖：python-pptx
"""
import sys
from pptx import Presentation
from pptx.util import Inches, Pt
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN, MSO_ANCHOR
from pptx.enum.shapes import MSO_SHAPE

NAVY = RGBColor(0x0B, 0x25, 0x45)
TEAL = RGBColor(0x0E, 0x7C, 0x86)
GREY = RGBColor(0x5B, 0x6B, 0x7C)
LINE = RGBColor(0xDC, 0xE3, 0xEA)
LIGHT = RGBColor(0xF3, 0xF7, 0xF9)
WHITE = RGBColor(0xFF, 0xFF, 0xFF)
AMBER = RGBColor(0xB4, 0x6A, 0x0B)
GREEN = RGBColor(0x1F, 0x7A, 0x3D)
CJK = "Microsoft YaHei"
MONO = "Consolas"
W, H = 13.333, 7.5
M = 0.72
CW = W - 2 * M

PRES = Presentation()
PRES.slide_width = Inches(W)
PRES.slide_height = Inches(H)


def tb(slide, x, y, w, h, anchor=MSO_ANCHOR.TOP):
    box = slide.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(h))
    tf = box.text_frame
    tf.word_wrap = True
    tf.vertical_anchor = anchor
    tf.margin_left = tf.margin_right = 0
    tf.margin_top = tf.margin_bottom = 0
    return tf


def txt(slide, x, y, w, h, s, size=12, bold=False, color=NAVY, font=CJK,
        align=PP_ALIGN.LEFT, spacing=1.05):
    tf = tb(slide, x, y, w, h)
    for i, ln in enumerate(s.split("\n")):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph()
        p.alignment = align
        p.line_spacing = spacing
        r = p.add_run()
        r.text = ln
        r.font.size = Pt(size)
        r.font.bold = bold
        r.font.name = font
        r.font.color.rgb = color
    return tf


def rect(slide, x, y, w, h, fill=WHITE, line=LINE, radius=0.06):
    shp = slide.shapes.add_shape(MSO_SHAPE.ROUNDED_RECTANGLE,
                                 Inches(x), Inches(y), Inches(w), Inches(h))
    shp.adjustments[0] = radius
    shp.fill.solid()
    shp.fill.fore_color.rgb = fill
    shp.line.color.rgb = line
    shp.line.width = Pt(1)
    shp.shadow.inherit = False
    return shp


def blank():
    return PRES.slides.add_slide(PRES.slide_layouts[6])


def head(slide, kicker, title):
    rect(slide, 0, 0, W, 0.10, fill=TEAL, line=TEAL, radius=0)
    txt(slide, M, 0.42, CW, 0.3, kicker, size=11, bold=True, color=TEAL)
    txt(slide, M, 0.70, CW, 0.6, title, size=26, bold=True, color=NAVY)
    rect(slide, M, 1.34, CW, 0.02, fill=LINE, line=LINE, radius=0)


def foot(slide, n):
    txt(slide, M, H - 0.45, CW, 0.3,
        f"启煊Vdot · RiscvTpu 演进（补充）  {n}/6", size=9, color=GREY,
        align=PP_ALIGN.RIGHT)


# ------------------------------------------------------------------ 1 封面
s = blank()
rect(s, 0, 0, W, H, fill=NAVY, line=NAVY, radius=0)
rect(s, 0, 0, 0.16, H, fill=TEAL, line=TEAL, radius=0)
txt(s, 1.0, 2.1, 11.4, 0.4, "2026 CIE · 补充材料", size=14, bold=True,
    color=RGBColor(0x7D, 0xD3, 0xFC))
txt(s, 1.0, 2.6, 11.4, 1.2, "RiscvTpu：从 V1.5 到 V2.0", size=40, bold=True,
    color=WHITE)
txt(s, 1.0, 3.8, 11.4, 1.0,
    "系统地基 · 算力扩展 · 数值扩展\n全部结论来自本机真实回归，非签核级宣称",
    size=18, color=RGBColor(0xCB, 0xD5, 0xE1), spacing=1.3)
txt(s, 1.0, 6.4, 11.4, 0.4, "s深圳市启煊软件有限公司 · 启煊Vdot",
    size=12, color=RGBColor(0x94, 0xA3, 0xB8))

# ------------------------------------------------------------------ 2 演进
s = blank()
head(s, "OVERVIEW", "三阶段演进：V1 数据通路 → V1.5 系统地基 → V2.0 算力与数值")
cols = [
    ("V1", "tile 数据通路", TEAL,
     ["vdot 组织为 tile 级 TPU", "8 模块 / 512 MAC", "int8 · int4 · 三值", "回归 41/41"]),
    ("V1.5", "系统地基", RGBColor(0x1F, 0x7A, 0x3D),
     ["PCIe 数字 EP + MSI-X ×5", "SQ/CQ ×4 + doorbell", "SG-DMA ×4 / AXI4 512b",
      "4 MiB ECC L2 (SECDED)", "描述符级预取重叠", "14 个专项脚本 PASS"]),
    ("V2.0", "算力与数值", AMBER,
     ["4 tile + 简化 NoC + 共享 L2", "调度器 / 事件 / barrier", "HBM2e 数字接口 + L2 缓存",
      "WPB=2 → 1024 MAC/cycle", "int4 group / fp8 / bf16 / 2:4 稀疏", "7 个专项脚本 PASS"]),
    ("INTEG", "开源 PHY / HBM", RGBColor(0x7C, 0x3A, 0xED),
     ["openCologne PCIe TLP 桥", "DFI 5.0 控制器 + 行为 PHY",
      "路径 A 周期精准 DFI PHY", "行缓冲 / 刷新 / 频率倒挂", "3 套集成仿真 PASS"]),
]
cw = (CW - 0.5 * (len(cols) - 1)) / len(cols)
for i, (ver, sub, col, items) in enumerate(cols):
    x = M + i * (cw + 0.25)
    rect(s, x, 1.65, cw, 4.85, fill=LIGHT, line=LINE)
    txt(s, x + 0.25, 1.85, cw - 0.5, 0.5, ver, size=24, bold=True, color=col)
    txt(s, x + 0.25, 2.35, cw - 0.5, 0.35, sub, size=12, bold=True, color=GREY)
    yy = 2.85
    for it in items:
        txt(s, x + 0.25, yy, cw - 0.5, 0.42, "· " + it, size=11, color=NAVY)
        yy += 0.46
foot(s, 2)

# ------------------------------------------------------------------ 3 V1.5
s = blank()
head(s, "V1.5 · SYSTEM FOUNDATION", "V1.5：把点积通路接成可被主机驱动的加速卡")
boxes = [
    ("PCIe 数字 EP", "MSI-X 5 向量；BAR0 配置空间；越界访问 SLVERR"),
    ("多队列", "SQ/CQ ×4 + doorbell；轮转调度；完成按 cookie/seq 回写"),
    ("SG-DMA ×4", "AXI4 512-bit；读 outstanding=4；DMA 与 tile 并行"),
    ("4 MiB ECC L2", "4 bank 行交错；SECDED 单纠双检；错误状态可读"),
    ("描述符级重叠", "预取下一条描述符并启动 DMA；CS_OVERLAP_CYC 实测 11"),
    ("软件栈", "内核驱动 + 用户态 runtime；真卡后端可切换"),
]
bw = (CW - 0.3) / 2
for i, (t, d) in enumerate(boxes):
    x = M + (i % 2) * (bw + 0.3)
    y = 1.65 + (i // 2) * 1.55
    rect(s, x, y, bw, 1.35, fill=WHITE, line=LINE)
    txt(s, x + 0.22, y + 0.16, bw - 0.44, 0.35, t, size=14, bold=True, color=TEAL)
    txt(s, x + 0.22, y + 0.58, bw - 0.44, 0.7, d, size=10.5, color=GREY, spacing=1.15)
txt(s, M, 6.5, CW, 0.4,
    "验证：14 个专项脚本全部 PASS；整系统含 SQ/CQ、doorbell、MSI-X、错误注入与计数器。",
    size=11, bold=True, color=GREEN)
foot(s, 3)

# ------------------------------------------------------------------ 4 V2.0
s = blank()
head(s, "V2.0 · SCALE & NUMERICS", "V2.0：四 tile 集群、NoC 与存储层次")
boxes = [
    ("4 tile 集群", "每 tile 512 MAC；WPB=2 后 1024 MAC/cycle；错误隔离到单 tile"),
    ("简化星型 NoC", "4 槽位 VC；64 B flit；共享段读写零失配；非法/未对齐上报"),
    ("调度与同步", "64×64 work item 轮转；64-bit 事件；OP_BAR 与跨 cluster barrier"),
    ("HBM2e 数字接口", "4 通道；64 B flit；256 B 交织；读优先；长短读写回计数一致"),
    ("L2 缓存", "4 分区直接映射；写回；顺序与跨步预取；命中计数可观测"),
    ("数值扩展", "int4 group(32/64/128)、fp8 E4M3/E5M2、bf16、2:4 稀疏"),
]
for i, (t, d) in enumerate(boxes):
    x = M + (i % 2) * (bw + 0.3)
    y = 1.65 + (i // 2) * 1.55
    rect(s, x, y, bw, 1.35, fill=WHITE, line=LINE)
    txt(s, x + 0.22, y + 0.16, bw - 0.44, 0.35, t, size=14, bold=True, color=AMBER)
    txt(s, x + 0.22, y + 0.58, bw - 0.44, 0.7, d, size=10.5, color=GREY, spacing=1.15)
txt(s, M, 6.5, CW, 0.4,
    "验证：7 个专项脚本全部 PASS；四 tile 并发、NoC、调度、同步、HBM、L2 缓存逐项对拍。",
    size=11, bold=True, color=GREEN)
foot(s, 4)

# ------------------------------------------------------------------ 5 验证矩阵
s = blank()
head(s, "VERIFICATION", "验证门禁：87/87 回归、37 目标零告警、21 个专项 + 3 套集成仿真")
rows = [
    ("总回归 run_tpu_tests.py", "87 / 87 通过"),
    ("严格 lint（37 目标）", "全部 clean，零告警"),
    ("V1.5 专项脚本（14 个）", "14 / 14 PASS"),
    ("V2.0 专项脚本（7 个）", "7 / 7 PASS"),
    ("开源集成（3 套）", "TLP 桥 / DFI 功能级 / DFI 周期级 PASS"),
    ("非法精度 prec=3", "RTL 报 E_DESC_FLAGS（本轮修正并复跑）"),
    ("四 tile 并发", "4 tile 结果一致；故障隔离到单 tile"),
    ("NoC / HBM / L2 缓存", "共享段零失配；预取与命中计数符合预期"),
]
y = 1.7
for i, (k, v) in enumerate(rows):
    fill = LIGHT if i % 2 == 0 else WHITE
    rect(s, M, y, CW, 0.62, fill=fill, line=LINE)
    txt(s, M + 0.25, y + 0.16, 6.0, 0.35, k, size=12.5, bold=True, color=NAVY)
    txt(s, M + 6.3, y + 0.16, CW - 6.5, 0.35, v, size=12, color=GREEN)
    y += 0.64
foot(s, 5)

# ------------------------------------------------------------------ 6 收敛与边界
s = blank()
head(s, "RESULTS", "收敛结果、面积优化与表述边界")
metrics = [
    ("int8 K=2048 利用率", "97.25% · 1,053 cycles"),
    ("int8 K=1024 利用率", "94.6% · 541 cycles"),
    ("int4/三值/稀疏", "4,189 cycles（48.9% of 512）"),
    ("面积 int8 单列", "145,241 → 86,360 门（−40%）"),
    ("epilogue 关键路径", "359 → 149 级"),
    ("寄存器", "≈4.0 → 5.7 kbit"),
]
bw2 = (CW - 0.3) / 2
for i, (k, v) in enumerate(metrics):
    x = M + (i % 2) * (bw2 + 0.3)
    y = 1.65 + (i // 2) * 0.95
    rect(s, x, y, bw2, 0.8, fill=LIGHT, line=LINE)
    txt(s, x + 0.22, y + 0.10, bw2 - 0.44, 0.3, k, size=11, bold=True, color=GREY)
    txt(s, x + 0.22, y + 0.40, bw2 - 0.44, 0.32, v, size=13, bold=True, color=NAVY)
rect(s, M, 4.65, CW, 1.55, fill=RGBColor(0xFF, 0xF7, 0xED), line=AMBER)
txt(s, M + 0.25, 4.80, CW - 0.5, 0.32, "表述边界", size=13, bold=True, color=AMBER)
txt(s, M + 0.25, 5.16, CW - 0.5, 0.95,
    "V2 当前 4 tile / 1024 MAC，峰值约 9.6 TOPS，为 78.6–196 TOPS 设计目标的约 1/8；\n"
    "PCIe PHY、HBM 控制器与主频/面积签核未完成，不作流片级或 PDK 级宣称。",
    size=10.5, color=NAVY, spacing=1.2)
foot(s, 6)

out = sys.argv[1] if len(sys.argv) > 1 else \
    "submission_bundle/04_其他材料附件/RiscvTpu_V1.5_V2/RiscvTpu_V1.5_V2_补充答辩.pptx"
PRES.save(out)
print("SAVED", out, len(PRES.slides), "slides")
