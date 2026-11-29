#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成阶段五 RiscvTpu V1.5 / V2.0 解说字幕视频。

画面全部由真实日志、真实源码与实测表格渲染而成，不做示意动画：
  - 日志取自 build/rtt_evidence/（本机现场运行 tests/run_tpu_tests.py、
    scripts/lint.sh、scripts/v15_*.sh、scripts/v2_*.sh 的原始输出）
  - 源码取自 RiscvTpu/rtl/ 下的实际文件
  - 表格数字取自 build/rtt_evidence/regress.log 与本轮专项日志

输出：
  doc/operation_record/stage5_riscvtpu/video/阶段五_RiscvTpu_V1.5_V2_解说字幕版.mp4
  doc/operation_record/stage5_riscvtpu/video/stage5_riscvtpu.srt
  doc/operation_record/stage5_riscvtpu/stage5_riscvtpu_transcript.txt

依赖：Pillow、ffmpeg（libass）、edge-tts
用法：PYTHONPATH=/tmp/vidlib python3 scripts/make_riscvtpu_video.py
"""

import math
import os
import re
import shutil
import subprocess
import sys
import wave

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EVID = os.path.join(ROOT, "build", "rtt_evidence")
OUTDIR = os.path.join(ROOT, "doc", "operation_record", "stage5_riscvtpu", "video")
WORK = os.path.join(ROOT, "build", "stage5_video")
FFMPEG = os.path.join(ROOT, ".tools", "ffmpeg", "ffmpeg")
EDGE_TTS_PYPATH = "/tmp/vidlib"
VOICE = "zh-CN-XiaoxiaoNeural"
RATE = "+8%"
FPS = 30
W, H = 1920, 1080

FONT_REG = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
IDX_SANS = 2      # Noto Sans CJK SC
IDX_MONO = 7      # Noto Sans Mono CJK SC

BG_TOP = (10, 16, 32)
BG_BOT = (16, 26, 48)
PANEL = (17, 26, 48)
PANEL_EDGE = (44, 62, 102)
ACCENT = (56, 189, 248)
GREEN = (74, 222, 128)
RED = (248, 113, 113)
AMBER = (251, 191, 36)
TEXT = (226, 232, 240)
MUTED = (148, 163, 184)
CODE_KW = (125, 211, 252)
CODE_CMT = (134, 239, 172)


def font(size, bold=False, mono=False):
    path = FONT_BOLD if bold else FONT_REG
    index = IDX_MONO if mono else IDX_SANS
    return ImageFont.truetype(path, size, index=index)


def sh(cmd, env=None):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if p.returncode != 0:
        raise RuntimeError(" ".join(cmd) + "\n" + p.stderr[-1200:])
    return p.stdout


def text_w(d, s, f):
    return d.textlength(s, font=f)


def fit(d, s, f, maxw):
    if text_w(d, s, f) <= maxw:
        return s
    while s and text_w(d, s + "…", f) > maxw:
        s = s[:-1]
    return s + "…"


def wrap(d, s, f, maxw):
    out, cur = [], ""
    for ch in s:
        if ch == "\n":
            out.append(cur)
            cur = ""
            continue
        if text_w(d, cur + ch, f) > maxw and cur:
            out.append(cur)
            cur = ch
        else:
            cur += ch
    if cur:
        out.append(cur)
    return out


def background():
    img = Image.new("RGB", (W, H), BG_TOP)
    d = ImageDraw.Draw(img)
    for y in range(H):
        t = y / H
        c = tuple(int(BG_TOP[i] + (BG_BOT[i] - BG_TOP[i]) * t) for i in range(3))
        d.line([(0, y), (W, y)], fill=c)
    for x in range(0, W, 80):
        d.line([(x, 0), (x, H)], fill=(19, 30, 56))
    for y in range(0, H, 80):
        d.line([(0, y), (W, y)], fill=(19, 30, 56))
    return img


def header(d, title, tag):
    d.rectangle([0, 0, W, 104], fill=(12, 20, 38))
    d.rectangle([0, 100, W, 104], fill=ACCENT)
    d.rectangle([56, 26, 64, 80], fill=ACCENT)
    d.text((84, 26), title, font=font(40, bold=True), fill=TEXT)
    tw = text_w(d, tag, font(24))
    d.text((W - 56 - tw, 40), tag, font=font(24), fill=MUTED)


def caption(d, text):
    y = 990
    f = font(30)
    lines = wrap(d, text, f, 1760)
    for i, ln in enumerate(lines[:2]):
        d.text((80, y + i * 40), ln, font=f, fill=AMBER)


def panel(d, x0, y0, x1, y1, fill=PANEL):
    d.rounded_rectangle([x0, y0, x1, y1], radius=16, fill=fill,
                        outline=PANEL_EDGE, width=2)


def scene_title(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, "RiscvTpu  V1.5 / V2.0", "真实日志 · 真实源码")
    d.text((120, 300), sc["title"], font=font(76, bold=True), fill=TEXT)
    f = font(36)
    y = 430
    for ln in wrap(d, sc["subtitle"], f, 1640):
        d.text((124, y), ln, font=f, fill=MUTED)
        y += 56
    # 三个要点
    bullets = sc.get("bullets", [])
    y = 640
    for b in bullets:
        d.ellipse([128, y + 16, 148, y + 36], fill=ACCENT)
        d.text((172, y), b, font=font(34), fill=TEXT)
        y += 78
    caption(d, sc.get("caption", ""))
    return img


def scene_end(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, "阶段五 · RiscvTpu 演进", "收尾")
    d.text((120, 330), sc["title"], font=font(70, bold=True), fill=TEXT)
    f = font(34)
    y = 460
    for ln in sc.get("bullets", []):
        d.text((124, y), ln, font=f, fill=TEXT)
        y += 66
    caption(d, sc.get("caption", ""))
    return img


def scene_diagram(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "三层计算塔")
    boxes = [
        ("L2  tile TPU × 4", "512 MAC/tile · WPB=2 → 1024 MAC/cycle", 150),
        ("L1  vdot", "INT8 8 / INT4 16 / 三值 16 MAC/cycle，3 级流水", 400),
        ("L0  RISC-V 标量核", "指令发射、地址与循环控制", 650),
    ]
    x0, x1 = 170, 1110
    for name, desc, y in boxes:
        panel(d, x0, y, x1, y + 150)
        d.text((x0 + 34, y + 26), name, font=font(40, bold=True), fill=ACCENT)
        d.text((x0 + 34, y + 90), fit(d, desc, font(26), x1 - x0 - 68),
               font=font(26), fill=MUTED)
    for y in (310, 560):
        d.line([(640, y), (640, y + 78)], fill=ACCENT, width=4)
        d.polygon([(628, y + 70), (652, y + 70), (640, y + 92)], fill=ACCENT)

    # 右侧特性列
    panel(d, 1180, 150, 1800, 800, fill=(14, 22, 42))
    d.text((1212, 176), "V1.5 系统地基", font=font(30, bold=True), fill=GREEN)
    v15 = ["PCIe 数字 EP + MSI-X ×5", "SQ/CQ ×4 + doorbell", "SG-DMA ×4 (AXI4 512b)",
           "4 MiB ECC L2 (SECDED)", "描述符级预取重叠", "内核驱动 + 真卡后端"]
    y = 228
    for s in v15:
        d.text((1212, y), "· " + s, font=font(25), fill=TEXT)
        y += 44
    d.text((1212, 520), "V2.0 算力与数值", font=font(30, bold=True), fill=AMBER)
    v2 = ["4 tile + 简化 NoC + 共享 L2", "调度器 / 事件 / barrier", "HBM2e 数字接口",
          "L2 缓存 (4 分区·写回·预取)", "int4 group / fp8 / bf16", "2:4 稀疏"]
    y = 572
    for s in v2:
        d.text((1212, y), "· " + s, font=font(25), fill=TEXT)
        y += 44
    caption(d, sc.get("caption", ""))
    return img


def log_lines(path, anchor, before=15, after=1):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    idx = None
    for i, ln in enumerate(lines):
        if re.search(anchor, ln):
            idx = i
    if idx is None:
        idx = len(lines) - 1
    lo = max(0, idx - after - before + 1)
    hi = min(len(lines), idx + after + 1)
    return lines[lo:hi]


def log_color(ln):
    u = ln.strip()
    if "FAIL" in u:
        return RED
    if u.startswith("PASS") or "exit=0" in u or u.endswith("clean") or "[PASS]" in u or "PASS (" in u:
        return GREEN
    if u.startswith("==") or u.startswith("- V e r i l a t o r") or u.startswith("date:"):
        return MUTED
    return TEXT


def scene_log(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "原始日志")
    panel(d, 56, 150, W - 56, 950)
    path = os.path.join(EVID, sc["log"])
    lines = log_lines(path, sc["anchor"], sc.get("before", 15), sc.get("after", 1))
    # 文件头
    d.text((84, 168), sc["log"], font=font(24, mono=True), fill=ACCENT)
    d.text((W - 300, 168), "evidence", font=font(22), fill=MUTED)
    d.line([(84, 208), (W - 84, 208)], fill=PANEL_EDGE, width=1)
    f = font(27, mono=True)
    lh = 39
    y = 226
    maxw = W - 200
    for ln in lines[:18]:
        d.text((84, y), fit(d, ln.replace("\t", "    "), f, maxw), font=f,
               fill=log_color(ln))
        y += lh
    caption(d, sc.get("caption", ""))
    return img


def code_window(path, anchor, before, count):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    idx = 0
    for i, ln in enumerate(lines):
        if anchor in ln:
            idx = i
            break
    lo = max(0, idx - before)
    return lines[lo:lo + count], lo + 1


def code_color(ln):
    u = ln.strip()
    if u.startswith("//"):
        return CODE_CMT
    toks = ("logic", "assign", "always", "if", "else", "begin", "end", "module",
            "localparam", "parameter", "function", "return", "case")
    for t in toks:
        if re.search(r"\b" + t + r"\b", ln):
            return CODE_KW
    return TEXT


def scene_code(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "真实源码")
    panel(d, 56, 150, W - 56, 950)
    full = os.path.join(ROOT, "RiscvTpu", sc["file"])
    lines, start = code_window(full, sc["anchor"], sc.get("before", 4), sc.get("count", 16))
    d.text((84, 168), "RiscvTpu/" + sc["file"], font=font(24, mono=True), fill=ACCENT)
    d.text((W - 300, 168), "source", font=font(22), fill=MUTED)
    d.line([(84, 208), (W - 84, 208)], fill=PANEL_EDGE, width=1)
    f = font(26, mono=True)
    fn = font(22, mono=True)
    lh = 38
    y = 226
    maxw = W - 300
    for i, ln in enumerate(lines[:18]):
        no = start + i
        d.text((92, y + 4), f"{no:4d}", font=fn, fill=(100, 116, 139))
        d.text((190, y), fit(d, ln.replace("\t", "    "), f, maxw), font=f,
               fill=code_color(ln))
        y += lh
    caption(d, sc.get("caption", ""))
    return img


def scene_table(sc):
    img = background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "实测汇总")
    panel(d, 56, 150, W - 56, 950)
    cols = (110, 900)
    y = 178
    d.text((cols[0], y), "指标", font=font(28, bold=True), fill=ACCENT)
    d.text((cols[1], y), "实测结果", font=font(28, bold=True), fill=ACCENT)
    y += 52
    d.line([(90, y), (W - 90, y)], fill=PANEL_EDGE, width=2)
    y += 14
    for k, v, hot in sc["rows"][:12]:
        d.text((cols[0], y), k, font=font(27), fill=TEXT)
        d.text((cols[1], y), v, font=font(27, bold=hot),
               fill=(GREEN if hot else TEXT))
        y += 52
    caption(d, sc.get("caption", ""))
    return img


RENDER = {
    "title": scene_title,
    "end": scene_end,
    "diagram": scene_diagram,
    "log": scene_log,
    "code": scene_code,
    "table": scene_table,
}


def tts(text, path):
    env = dict(os.environ, PYTHONPATH=EDGE_TTS_PYPATH)
    for attempt in range(3):
        try:
            sh([sys.executable, "-m", "edge_tts", "--voice", VOICE, "--rate", RATE,
                "--text", text, "--write-media", path], env=env)
            if os.path.getsize(path) > 1000:
                return
        except RuntimeError:
            if attempt == 2:
                raise


def audio_dur(path):
    wav = path + ".dur.wav"
    sh([FFMPEG, "-y", "-i", path, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav])
    with wave.open(wav) as w:
        d = w.getnframes() / w.getframerate()
    os.remove(wav)
    return d


def ass_time(t):
    h = int(t // 3600)
    m = int(t % 3600 // 60)
    s = t % 60
    return f"{h}:{m:02d}:{s:05.2f}"


def srt_time(t):
    h = int(t // 3600)
    m = int(t % 3600 // 60)
    s = int(t % 60)
    ms = int(round((t - int(t)) * 1000))
    if ms == 1000:
        s, ms = s + 1, 0
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def split_chunks(text, maxlen=26):
    """按中文标点切分为不超过 maxlen 字的字幕片段，保证单行显示。"""
    parts = re.findall(r"[^，。；、：！？]+[，。；、：！？]?", text)
    chunks, cur = [], ""
    for p in parts:
        p = p.strip()
        if not p:
            continue
        while len(p) > maxlen:
            if cur:
                chunks.append(cur)
                cur = ""
            chunks.append(p[:maxlen])
            p = p[maxlen:]
        if len(cur) + len(p) <= maxlen:
            cur += p
        else:
            if cur:
                chunks.append(cur)
            cur = p
    if cur:
        chunks.append(cur)
    return chunks


ASS_HEADER = """[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080
WrapStyle: 0
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Narration,Noto Sans CJK SC,40,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,1,0,1,3,0,2,60,60,22,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""


SCENES = [
    {"kind": "title", "title": "RiscvTpu：从 V1.5 到 V2.0",
     "subtitle": "系统地基、算力扩展与数值扩展 —— 全部取自本机刚跑出的真实日志与源码",
     "bullets": ["V1.5：PCIe / 多队列 / SG-DMA ×4 / 4 MiB ECC L2 / 描述符级重叠",
                 "V2.0：4 tile + NoC + 调度同步 + HBM2e + L2 缓存 + 新精度",
                 "路径 A：周期精准 DFI PHY + 性能后端",
                 "回归 87/87 · lint 37 目标零告警 · V1.5 14 个 / V2 7 个 / 集成 3 套"],
     "caption": "本片不播放示意动画：日志、源码、表格均为现场产物",
     "narr": "RiscvTpu 从 V1 到 V1.5，再到 V2.0。这一段讲系统地基、算力扩展与数值扩展。本片所有画面，都取自刚刚在本机跑出的真实日志、真实源码和实测表格。",
     "min": 9},

    {"kind": "diagram", "title": "三层计算塔与两阶段演进",
     "caption": "L0 标量 → L1 vdot → L2 tile TPU；V1.5 补系统，V2 扩算力与精度",
     "narr": "整体是三层计算塔。L0 是 RISC-V 标量核，负责发射和循环控制；L1 是 vdot 向量点积，INT8 每周期八次乘加，INT4 和三值各十六次；L2 是 tile 级 TPU，单 tile 五百一十二次乘加，开启 WPB 等于二后翻倍到一千零二十四。V1.5 补齐系统地基：PCIe、多队列、四通道 DMA、四兆字节 ECC L2 和描述符级重叠。V2 把单 tile 扩到四 tile，加简化 NoC、共享 L2、调度与同步、HBM2e 数字接口和 L2 缓存，并把精度扩展到 int4 group、fp8、bf16 与二比四稀疏。",
     "min": 16},

    {"kind": "log", "title": "总回归：87 个用例全部通过", "log": "01_run_tpu_tests.log",
     "anchor": r"87/87", "before": 15,
     "caption": "tests/run_tpu_tests.py：GEMM / COPY / QUANT / 错误注入 / WPB=2 全覆盖",
     "narr": "先看总回归。tests/run_tpu_tests.py 的八十七个用例全部通过，覆盖 GEMM、COPY、QUANT、错误注入，以及 WPB 等于二的吞吐用例。画面是原始输出，最后一行给出八十七比八十七通过。",
     "min": 9},

    {"kind": "log", "title": "严格 lint：37 个目标零告警", "log": "02_lint.log",
     "anchor": r"exit=0", "before": 14,
     "caption": "scripts/lint.sh：逐模块 Verilator 严格检查，最后 exit=0",
     "narr": "严格 lint 覆盖三十七个目标，包含开源 PCIe 与 HBM 集成层，每个模块输出 clean，最后 exit 等于零，零告警、零错误。",
     "min": 8},

    {"kind": "log", "title": "V1.5：AXI-Lite 配置直达真实 tile", "log": "v15/v15_axil_tile_test.log",
     "anchor": r"\[axil-tile\] PASS", "before": 6,
     "caption": "AXI-Lite 配置通道写 CSR 后驱动真实 tile 完成 GEMM",
     "narr": "V1.5 的 AXI-Lite 配置通道，把主机配置命令写进 CSR，再驱动真实 tile 完成一次计算，端到端 PASS。",
     "min": 8},

    {"kind": "log", "title": "V1.5：描述符与非法精度拦截", "log": "v15/v15_desc_test.log",
     "anchor": r"\[desc\] PASS", "before": 16,
     "caption": "GEMM 扩展字 / 形状行步长 / COPY / 双向 DMA；非法 prec=3 报 E_DESC_FLAGS",
     "narr": "描述符生成器与运行时提交接口：GEMM 扩展字、形状行步长、COPY、双向 DMA 全部逐项核对。最后一项故意下发非法的精度三，硬件按预期报出 E_DESC_FLAGS，错误码清零后恢复。",
     "min": 10},

    {"kind": "log", "title": "V1.5：描述符级预取与执行重叠", "log": "v15/v15_overlap_test.log",
     "anchor": r"\[overlap\] PASS", "before": 15,
     "caption": "CS_OVERLAP_CYC=11：DMA 搬运与 tile 计算真实并行，数据零坏字",
     "narr": "描述符级预取与执行重叠。软件读回重叠计数 CS_OVERLAP_CYC 等于十一，说明 DMA 搬运与 tile 计算确实并行发生，同时数据校验零坏字。",
     "min": 9},

    {"kind": "log", "title": "V1.5：四通道 SG-DMA", "log": "v15/v15_dma4_test.log",
     "anchor": r"\[dma4\] PASS", "before": 6,
     "caption": "四通道并发搬运，AXI4 512-bit，读 outstanding=4",
     "narr": "四通道 SG-DMA 并发测试通过。数据通路是 AXI4 五百一十二位，每通道读 outstanding 等于四。",
     "min": 8},

    {"kind": "log", "title": "V1.5：4 MiB ECC L2 的 SECDED", "log": "v15/v15_ecc_test.log",
     "anchor": r"\[ecc\] PASS", "before": 3,
     "caption": "单比特纠错 2496 例、双比特检错 1280 例全部通过",
     "narr": "四兆字节 ECC L2 的 SECDED 编解码：单比特纠正两千四百九十六例，双比特检出一千二百八十例，全部通过。",
     "min": 8},

    {"kind": "log", "title": "V1.5：整系统联调", "log": "v15/v15_system_test.log",
     "anchor": r"\[system\] PASS", "before": 17,
     "caption": "SQ/CQ、doorbell、MSI-X 五向量、错误注入、BAR0 越界与计数器",
     "narr": "V1.5 整系统联调：提交队列与完成队列、doorbell、MSI-X 五个向量、错误注入、BAR0 越界访问和计数器，全部符合预期。",
     "min": 9},

    {"kind": "log", "title": "V2.0：四 tile 并发与错误隔离", "log": "v2/v2_multitile_test.log",
     "anchor": r"\[v2\] PASS", "before": 16,
     "caption": "四 tile 各自完成 GEMM；单 tile 故障只影响自身，邻居保持干净",
     "narr": "V2 四 tile 并发：四个 tile 各自完成 GEMM，结果一致；单 tile 故障被隔离在自身，三个邻居状态保持干净。",
     "min": 9},

    {"kind": "log", "title": "V2.0：简化星型 NoC", "log": "v2/v2_noc_test.log",
     "anchor": r"\[noc\] PASS", "before": 16,
     "caption": "4 槽位 VC、64 B flit；共享段零失配，非法与未对齐命令正确上报",
     "narr": "简化星型 NoC，四个槽位虚通道，六十四字节 flit。四 tile 读写共享段零失配，非法命令和未对齐访问都被正确上报。",
     "min": 9},

    {"kind": "log", "title": "V2.0：调度器、事件与 barrier", "log": "v2/v2_sched_test.log",
     "anchor": r"\[sched\] PASS", "before": 16,
     "caption": "64×64 work item 轮转、64-bit 事件、OP_BAR、重复提交与非法作业",
     "narr": "V2 调度器：六十四乘六十四的 work item 轮转、六十四位事件、barrier 与 OP_BAR。重复提交返回忙，非法作业按错误码完成，不阻塞队列。",
     "min": 9},

    {"kind": "log", "title": "V2.0：HBM2e 数字接口", "log": "v2/v2_hbm_test.log",
     "anchor": r"\[hbm\] PASS", "before": 16,
     "caption": "4 通道 / 64 B flit / 256 B 交织 / 读优先；长短读与写回字节计数一致",
     "narr": "HBM2e 数字接口：四个通道、六十四字节 flit、二百五十六字节交织、读优先。长读、短读、写回和字节计数全部通过。",
     "min": 9},

    {"kind": "log", "title": "路径 A：周期精准 DFI PHY", "log": "05_integ_phy.log",
     "anchor": r"\[hbm-perf\]", "before": 6,
     "caption": "行缓冲 + T_RCD/T_CL/T_RP/T_RFC/T_REFI + 刷新 + 频率倒挂；样例仅自检口径",
     "narr": "路径 A 是本轮 HBM 的新增量。周期精准的 DFI PHY 模型加入行缓冲、读写时序代价、刷新窗口和整数倍频率倒挂，并输出带宽、行命中率与命令密度。三套集成仿真全部通过；样例四百六十七周期、读写各一千四百七十二字节、行命中率百分之九十五点八，仅用于自检与口径演示，不是芯片性能结论。",
     "min": 12},

    {"kind": "log", "title": "V2.0：L2 缓存与预取", "log": "v2/v2_l2_cache_test.log",
     "anchor": r"\[l2\] PASS", "before": 16,
     "caption": "4 分区直接映射、写回；顺序与跨步预取命中计数符合预期",
     "narr": "V2 的 L2 缓存：四个分区直接映射、写回。顺序预取与跨步预取的命中计数和预取计数都符合预期。",
     "min": 9},

    {"kind": "code", "title": "源码：WPB 参数驱动 MAC 并行度", "file": "rtl/tpu_pkg.sv",
     "anchor": "WPB", "before": 4, "count": 15,
     "caption": "WPB=1 → 512 MAC/cycle；WPB=2 → 1024 MAC/cycle",
     "narr": "回到源码。WPB 参数控制每个 tile 内并行的 MAC 列数。WPB 等于一时单 tile 五百一十二次乘加，等于二时翻倍到一千零二十四次乘加每周期。",
     "min": 10},

    {"kind": "code", "title": "源码：fp8 / bf16 进入同一 MXU 通路", "file": "rtl/tpu_mxu.sv",
     "anchor": "f_p8tof32", "before": 4, "count": 15,
     "caption": "fp8 E4M3/E5M2 与 bf16 共用转换与归约通路，与软件参考逐位对拍",
     "narr": "数值路径里，fp8 的 E4M3 和 E5M2，以及 bf16，通过共享的转换函数进入同一条 MXU 通路，再与软件参考逐位对拍。",
     "min": 10},

    {"kind": "table", "title": "收敛结果：性能、面积与关键路径",
     "caption": "数字取自 regress.log 与专项日志；V2 峰值约 9.6 TOPS，为目标 78.6–196 TOPS 的约 1/8",
     "rows": [
         ("总回归通过", "87 / 87", True),
         ("lint 目标", "37 个，零告警", True),
         ("V1.5 专项脚本", "14 个全部 PASS", True),
         ("V2.0 专项脚本", "7 个全部 PASS", True),
         ("int8 K=2048 利用率", "97.25%（1,053 cycles）", True),
         ("fp8 K=2048 利用率", "97.25%", True),
         ("int8 K=1024 利用率", "94.6%（541 cycles）", False),
         ("面积（int8 单列，门）", "145,241 → 86,360", True),
         ("epilogue 关键路径（级）", "359 → 149", True),
         ("寄存器（kbit）", "≈4.0 → 5.7", False),
     ],
     "narr": "收敛数据。总回归八十七比八十七，lint 三十七个目标零告警，V1.5 十四个专项、V2 七个专项和开源集成三套仿真全部通过。int8 与 fp8 在 K 等于两千零四十八时利用率百分之九十七点二五，一千零二十四时百分之九十四点六。面积经 P0-1 改造，int8 单列从十四万五千二百四十一门降到八万六千三百六十门；epilogue 关键路径从三百五十九级降到一百四十九级。",
     "min": 15},

    {"kind": "end", "title": "边界与后续",
     "bullets": ["V2 当前 4 tile / 1024 MAC，峰值约 9.6 TOPS",
                 "78.6–196 TOPS 为设计目标，差距约 8 倍",
                 "路径 A 已落地周期精准 DFI PHY；真实 HBM2e PHY 仍为后续项",
                 "PCIe PHY、主频/面积签核为后续工程项",
                 "以上结论均来自本机真实回归，未做签核级宣称"],
     "caption": "RiscvTpu V1.5 / V2.0 证据链：日志 + 源码 + 实测表格",
     "narr": "最后说明边界。V2 当前是四 tile、一千零二十四次乘加，峰值约九点六 TOPS；七十八点六到一百九十六 TOPS 是设计目标，仍有约八倍差距。PCIe PHY、HBM 控制器和主频、面积签核都是后续工程项。以上结论全部来自本机真实回归，不做签核级宣称。",
     "min": 11},
]


def main():
    for p in ("01_run_tpu_tests.log", "02_lint.log", "05_integ_phy.log", "v15", "v2"):
        if not os.path.exists(os.path.join(EVID, p)):
            raise SystemExit(f"缺少证据文件：{EVID}/{p}（先运行现场回归并复制到 build/rtt_evidence）")
    if os.path.isdir(WORK):
        shutil.rmtree(WORK)
    seq = os.path.join(WORK, "frames")
    audio_dir = os.path.join(WORK, "audio")
    os.makedirs(seq)
    os.makedirs(audio_dir)
    os.makedirs(OUTDIR, exist_ok=True)

    events, parts = [], []
    t, idx = 0.0, 0
    for n, sc in enumerate(SCENES, 1):
        chunks = split_chunks(sc["narr"])
        cparts, cdurs = [], []
        for j, c in enumerate(chunks):
            mp3 = os.path.join(audio_dir, f"{n:02d}_{j:02d}.mp3")
            tts(c, mp3)
            d = audio_dur(mp3)
            cwav = os.path.join(audio_dir, f"{n:02d}_{j:02d}.wav")
            sh([FFMPEG, "-y", "-i", mp3, "-ar", "48000", "-ac", "1",
                "-c:a", "pcm_s16le", cwav])
            cparts.append(cwav)
            cdurs.append(d)
        src = sum(cdurs)
        dur = max(src + 0.9, sc.get("min", 8))
        frames = int(round(dur * FPS))
        dur = frames / FPS
        png = os.path.join(WORK, f"scene{n:02d}.png")
        RENDER[sc["kind"]](sc).save(png)
        for _ in range(frames):
            os.symlink(png, os.path.join(seq, f"{idx:05d}.png"))
            idx += 1
        # 场景音轨：逐片段拼接后补静音到场景时长
        clist = os.path.join(WORK, f"audio_{n:02d}.txt")
        with open(clist, "w", encoding="utf-8") as f:
            for p in cparts:
                f.write(f"file '{p}'\n")
        catwav = os.path.join(audio_dir, f"{n:02d}_cat.wav")
        sh([FFMPEG, "-y", "-f", "concat", "-safe", "0", "-i", clist,
            "-c:a", "pcm_s16le", catwav])
        wav = os.path.join(audio_dir, f"{n:02d}.wav")
        sh([FFMPEG, "-y", "-i", catwav, "-filter:a", "apad",
            "-t", f"{dur:.4f}", "-ar", "48000", "-ac", "1",
            "-c:a", "pcm_s16le", wav])
        parts.append(wav)
        off = 0.0
        for c, d in zip(chunks, cdurs):
            s = t + 0.08 + off
            e = min(s + d, t + dur - 0.05)
            if e > s:
                events.append((s, e, c))
            off += d
        t += dur
        print(f"  scene {n:02d} {sc['kind']:<8s} {dur:6.2f}s  audio {src:6.2f}s "
              f"chunks {len(chunks):2d}  {sc['title']}")

    list_txt = os.path.join(WORK, "audio.txt")
    with open(list_txt, "w", encoding="utf-8") as f:
        for p in parts:
            f.write(f"file '{p}'\n")
    narration = os.path.join(WORK, "narration.wav")
    sh([FFMPEG, "-y", "-f", "concat", "-safe", "0", "-i", list_txt,
        "-c:a", "pcm_s16le", narration])

    ass_path = os.path.join(WORK, "narration.ass")
    srt_path = os.path.join(OUTDIR, "stage5_riscvtpu.srt")
    with open(ass_path, "w", encoding="utf-8") as f:
        f.write(ASS_HEADER)
        for s, e, text in events:
            f.write(f"Dialogue: 0,{ass_time(s)},{ass_time(e)},Narration,,0,0,0,,{text}\n")
    with open(srt_path, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"{i}\n{srt_time(s)} --> {srt_time(e)}\n{text}\n\n")

    out = os.path.join(OUTDIR, "阶段五_RiscvTpu_V1.5_V2_解说字幕版.mp4")
    sh([FFMPEG, "-y", "-framerate", str(FPS), "-start_number", "0",
        "-i", os.path.join(seq, "%05d.png"), "-i", narration,
        "-vf", ("scale=1778:1000:flags=lanczos,pad=1920:1080:71:0:black,"
                f"subtitles={ass_path}:fontsdir=/usr/share/fonts,format=yuv420p"),
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
        "-c:a", "aac", "-b:a", "128k", "-shortest",
        "-movflags", "+faststart", out])

    tr = os.path.join(ROOT, "doc", "operation_record", "stage5_riscvtpu",
                      "stage5_riscvtpu_transcript.txt")
    with open(tr, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"[{i:02d}] {s:7.2f}-{e:7.2f}s  {text}\n")

    print(f"TOTAL {t:.3f}s / {idx} frames")
    print("VIDEO", out)
    print("SRT  ", srt_path)
    print("TEXT ", tr)


if __name__ == "__main__":
    main()
