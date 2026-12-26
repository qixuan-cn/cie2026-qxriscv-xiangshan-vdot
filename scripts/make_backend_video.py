#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成阶段七「前端到后端」解说字幕视频。

画面来自真实产物：
  - 前端验证结果：仓库内日志与汇总数字
  - 后端 RTL-to-GDS：ECOS Studio 的 design summary、signoff checklist、GDS
  - GDS 版图：VDot_harden.png / KLayout 截图

输出：
  doc/operation_record/stage7_backend/video/阶段七_前端到后端_解说字幕版.mp4
  doc/operation_record/stage7_backend/video/stage7_backend.srt
  doc/operation_record/stage7_backend/stage7_backend_transcript.txt

依赖：Pillow、ffmpeg（libass）、edge-tts
用法：python3 scripts/make_backend_video.py
"""

import os
import re
import shutil
import sys

from PIL import Image, ImageDraw

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_riscvtpu_video as base  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EVID = os.path.join(ROOT, "build", "stage7_evidence")
OUTDIR = os.path.join(ROOT, "doc", "operation_record", "stage7_backend", "video")
WORK = os.path.join(ROOT, "build", "stage7_video")
FFMPEG = base.FFMPEG
FPS = base.FPS
W, H = base.W, base.H

base.EVID = EVID

font = base.font
wrap = base.wrap
fit = base.fit
panel = base.panel
header = base.header
caption = base.caption
text_w = base.text_w
sh = base.sh
ACCENT, GREEN, TEXT, MUTED = base.ACCENT, base.GREEN, base.TEXT, base.MUTED
AMBER, RED, PANEL_EDGE = base.AMBER, base.RED, base.PANEL_EDGE


def scene_title(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, "启煊Vdot · 前端到后端", "真实产物")
    d.text((120, 280), sc["title"], font=font(72, bold=True), fill=TEXT)
    f = font(34)
    y = 410
    for ln in wrap(d, sc["subtitle"], f, 1640):
        d.text((124, y), ln, font=f, fill=MUTED)
        y += 52
    y = 620
    for b in sc.get("bullets", []):
        d.ellipse([128, y + 16, 148, y + 36], fill=ACCENT)
        d.text((172, y), b, font=font(32), fill=TEXT)
        y += 70
    caption(d, sc.get("caption", ""))
    return img


def scene_flow(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "前端 + 后端")
    # 前端
    panel(d, 80, 150, 760, 820, fill=(14, 22, 42))
    d.text((112, 174), "前端（RTL → 验证 → 原型）", font=font(30, bold=True), fill=GREEN)
    front = [
        ("VDot.v / Chisel", "三条 vdot 指令 · 3 级流水"),
        ("验证矩阵", "3047 单元 · 3032 协同 · 105 万压力"),
        ("形式化", "7 条性质 · 无界证明"),
        ("工具链", "binutils / spike / LLVM / Clang"),
        ("系统与应用", "香山 emu · RiscvTpu · VDOT-LLM"),
        ("FPGA 原型", "安路 EG4S20 · A/A+/B/C/Flash"),
    ]
    y = 230
    for name, desc in front:
        d.text((112, y), "• " + name, font=font(27, bold=True), fill=ACCENT)
        d.text((140, y + 34), desc, font=font(22), fill=MUTED)
        y += 94
    # 后端
    panel(d, 1160, 150, 1840, 820, fill=(14, 22, 42))
    d.text((1192, 174), "后端（RTL → GDS）", font=font(30, bold=True), fill=AMBER)
    back = [
        ("综合", "Yosys 7,044 单元 / 356 FF"),
        ("布局规划", "Die 42,683 µm² · 利用率 43%"),
        ("布局 / CTS / 优化", "DreamPlace + Sizer · 8,720 实例"),
        ("布线", "133,796 µm · 26,568 via"),
        ("物理验证", "DRC 0 · LVS MATCHED · LEC IDENTICAL"),
        ("签核与 Harden", "WNS +2.448 ns · 0.74 mW · GDS"),
    ]
    y = 230
    for name, desc in back:
        d.text((1192, y), "• " + name, font=font(27, bold=True), fill=AMBER)
        d.text((1220, y + 34), desc, font=font(22), fill=MUTED)
        y += 94
    # 中间箭头
    d.line([(800, 480), (1120, 480)], fill=ACCENT, width=5)
    d.polygon([(1100, 460), (1100, 500), (1136, 480)], fill=ACCENT)
    d.text((820, 430), "RTL / SDC / 约束", font=font(24), fill=ACCENT)
    d.text((820, 510), "ECOS Studio", font=font(24), fill=MUTED)
    caption(d, sc.get("caption", ""))
    return img


def scene_image(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "GDS 可视化")
    path = os.path.join(ROOT, sc["file"])
    im = Image.open(path).convert("RGB")
    max_w, max_h = 1500, 740
    scale = min(max_w / im.width, max_h / im.height)
    nw, nh = int(im.width * scale), int(im.height * scale)
    im = im.resize((nw, nh), Image.LANCZOS)
    x = (W - nw) // 2
    y = 150 + (max_h - nh) // 2
    d.rectangle([x - 3, y - 3, x + nw + 3, y + nh + 3], outline=ACCENT, width=3)
    img.paste(im, (x, y))
    caption(d, sc.get("caption", ""))
    return img


def scene_end(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, "阶段七 · 前后端闭环", "收尾")
    d.text((120, 300), sc["title"], font=font(68, bold=True), fill=TEXT)
    f = font(32)
    y = 430
    for ln in sc.get("bullets", []):
        d.text((124, y), ln, font=f, fill=TEXT)
        y += 62
    caption(d, sc.get("caption", ""))
    return img


RENDER = {
    "title": scene_title,
    "flow": scene_flow,
    "image": scene_image,
    "table": base.scene_table,
    "log": base.scene_log,
    "end": scene_end,
}

SCENES = [
    {"kind": "title", "title": "从 RTL 到 GDS",
     "subtitle": "VDot 的前端验证、后端物理实现与系统应用 —— 全部取自真实产物",
     "bullets": ["前端：RTL / 形式化 / 单元·协同·系统级验证 / 工具链 / FPGA",
                 "后端：21 步 RTL-to-GDS，DRC 0、LVS MATCHED、LEC IDENTICAL",
                 "最终 GDS：15.4 MB，100 MHz 约束下 Setup/Hold 收敛",
                 "整体：vdot 核心主线 + RiscvTpu / VDOT-LLM 独立扩展"],
     "caption": "本片不播放示意动画：数字、日志、版图均为现场产物",
     "narr": "这是启煊Vdot 的前端到后端完整闭环。前端包括 RTL 设计、形式化验证、单元协同和系统级验证、工具链以及安路 FPGA 原型；后端是在 ECOS Studio 上完成的二十一步 RTL-to-GDS 物理实现。所有画面和数字都来自真实产物。",
     "min": 9},

    {"kind": "flow", "title": "整体设计：前端与后端如何衔接",
     "caption": "前端产出 RTL 与约束；后端完成综合、布局布线、物理验证、签核与 GDS",
     "narr": "整体设计分前后端。前端把 vdot 从指令语义做成 RTL，用三千零四十七条单元向量、三千零三十二条 NEMU 协同、一百零五万条随机压力、七条形式化性质，以及香山 emu 主线验证、RiscvTpu 与 VDOT-LLM 的独立扩展验证，并做了安路 FPGA 实物原型。后端以 VDot 模块为对象，输入 RTL 和时序约束，依次完成综合、布局规划、布局、时钟树、优化、布线、物理验证、寄生提取、时序、功耗、EMIR，最后 Harden 输出 GDS。",
     "min": 18},

    {"kind": "table", "title": "前端验证：从单元到系统",
     "caption": "数字来自仓库内日志；FPGA 为安路 EG4S20NG88 实物验证",
     "rows": [
         ("单元向量", "3047 / 3047 PASS", True),
         ("行覆盖率", "55 / 55 = 100%", True),
         ("NEMU 协同", "3032 用例 / 4551 字 / 0 fail", True),
         ("随机压力", "1,050,000 条 / 0 fail", True),
         ("形式化", "7 条性质 / 无界证明", True),
         ("香山 emu", "定向 7/7 · 非法 5/5 · 双结果 PASS", True),
         ("加速比（INT8）", "9.8× / 11.8×", True),
         ("RiscvTpu", "87/87 · 37 目标 lint", True),
         ("VDOT-LLM", "169 层捕获 · 5 代表层/模式", True),
         ("FPGA 实物", "A/A+/B/C + Flash 常驻", True),
     ],
     "narr": "前端验证结果。单元向量三千零四十七比三千零四十七，行覆盖率百分之百；NEMU 协同三千零三十二条用例、四千五百五十一个结果字、零失败；随机压力一百零五万条零失败；形式化七条性质完成无界证明；香山 emu 定向、非法和双结果用例全部通过；INT8 实测加速比九点八倍和十一点八倍；RiscvTpu 回归八十七比八十七；VDOT-LLM 完整前向捕获一百六十九层，每种模式选五个代表层逐位一致；安路 FPGA 的 A、A+、B、C 和 Flash 常驻全部完成。",
     "min": 18},

    {"kind": "table", "title": "后端 RTL-to-GDS：21/21 步成功",
     "caption": "ECOS Studio / ECC nightly；目标 100 MHz，工艺 ICS55",
     "rows": [
         ("流程状态", "21 / 21 Success", True),
         ("总运行时间", "44m48s", True),
         ("Die / Core", "42,683.4 / 41,046.6 µm²", True),
         ("标准单元面积", "17,666.88 µm²", True),
         ("Setup WNS / TNS", "+2.448 ns / 0 ns", True),
         ("Hold WNS / TNS", "+0.100 ns / 0 ns", True),
         ("实现 Fmax", "132 MHz", True),
         ("DRC / LVS", "0 / MATCHED", True),
         ("后布线 LEC", "IDENTICAL", True),
         ("Total Power", "0.7405 mW", True),
         ("最终 GDS", "15.4 MB", True),
         ("签核清单", "65 pass / 0 blocked", True),
     ],
     "narr": "后端结果。ECOS Studio 的二十一步全部成功，总运行四十四分四十八秒。芯片面积四万二千六百八十三平方微米，核心四万一千零四十六平方微米，标准单元面积一万七千六百六十六平方微米。在 100 MHz 约束下，Setup 余量二点四四八纳秒，Hold 余量零点一纳秒，实现 Fmax 一百三十二兆赫兹。DRC 零违例，LVS 匹配，后布线 LEC 逻辑一致，总功耗零点七四零五毫瓦，最终 GDS 十五点四兆字节。",
     "min": 18},

    {"kind": "image", "title": "最终 GDS 版图", "file": "docs/submission/images/backend_layout.png",
     "caption": "VDot_harden.gds：VDot 模块级物理实现，KLayout 可读",
     "narr": "这是最终的 GDS 版图。它是 VDot 模块级的物理实现，不是整颗香山 SoC，也不是 RiscvTpu 全系统。版图已经生成，可以用 KLayout 打开，DRC 和 LVS 都是清洁的。",
     "min": 9},

    {"kind": "log", "title": "后端设计摘要（原始报告）", "log": "backend_summary.txt",
     "anchor": r"Total Power", "before": 12,
     "caption": "VDot_design_summary.txt：面积、时序、时钟、功耗、物理验证",
     "narr": "画面是 ECOS Studio 生成的原始设计摘要。可以看到面积、时序、时钟树、多角时序、布线、功耗和物理验证。Setup 和 Hold 都是 TIMING MET，DRC 是 CLEAN，LVS 是 MATCHED。",
     "min": 10},

    {"kind": "log", "title": "签核清单：65 pass / 0 blocked", "log": "backend_signoff.txt",
     "anchor": r"unavailable:", "before": 9,
     "caption": "4 个 advisory warning（天线规则缺失、EMIR 占位工艺）+ 1 个 unavailable",
     "narr": "签核清单是六十五项通过、零项阻塞。剩下四个是 advisory warning，主要是天线规则缺失和 EMIR 使用占位工艺文件；还有一个天线检查 unavailable。没有阻塞项。这些边界我们在报告里如实披露，不宣称天线或 foundry 级 EMIR 签核。",
     "min": 12},

    {"kind": "table", "title": "整体指标与口径边界",
     "caption": "前端、后端、系统、应用四个维度；边界均在技术文档中标注",
     "rows": [
         ("vdot 指令", "INT8 / INT4 / 三值", True),
         ("MAC/cycle", "8 / 16 / 16", True),
         ("香山 emu 加速比", "9.8× / 11.8×", True),
         ("generic 综合", "7,427 单元 / 356 FF", True),
         ("PDK 映射", "15,653.52 µm²", True),
         ("后端标准单元面积", "17,666.88 µm²", True),
         ("后端 Fmax", "132 MHz", True),
         ("后端功耗", "0.7405 mW", True),
         ("后端 GDS", "15.4 MB / DRC 0 / LVS MATCHED", True),
         ("FPGA", "安路 EG4S20NG88 实物", True),
     ],
     "narr": "最后汇总整体指标。vdot 三条指令的乘加吞吐是八、十六、十六；香山 emu 加速比九点八倍和十一点八倍；通用综合七千四百二十七单元，PDK 映射一万五千六百五十三平方微米；后端标准单元面积一万七千六百六十六平方微米，Fmax 一百三十二兆赫兹，功耗零点七四零五毫瓦；GDS 十五点四兆字节，DRC 零，LVS 匹配；FPGA 在安路 EG4S20 上完成实物验证。",
     "min": 16},

    {"kind": "end", "title": "结论与边界",
     "bullets": ["前端：指令、验证、工具链、系统、应用、FPGA 全部闭环",
                 "后端：VDot 模块级 RTL-to-GDS，21/21，DRC/LVS/LEC 通过",
                 "GDS 已生成、可读；不是整颗 SoC，未做流片",
                 "天线规则缺失 / EMIR 占位工艺：advisory，不宣称签核",
                 "所有数字可复跑，证据随包提交"],
     "caption": "启煊Vdot：从一条指令到一个完整的工程闭环",
     "narr": "总结一下。前端从指令、验证、工具链到系统、应用和 FPGA 全部闭环；后端完成了 VDot 模块级的 RTL-to-GDS，二十一步全部成功，DRC、LVS、LEC 通过，GDS 已生成并可读。它不是整颗 SoC，也没有做流片；天线和 EMIR 的边界我们如实披露。所有数字都可以复跑，证据随包提交。",
     "min": 14},
]


def main():
    if not os.path.exists(EVID):
        raise SystemExit(f"缺少证据目录：{EVID}")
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
        chunks = base.split_chunks(sc["narr"])
        cparts, cdurs = [], []
        for j, c in enumerate(chunks):
            mp3 = os.path.join(audio_dir, f"{n:02d}_{j:02d}.mp3")
            base.tts(c, mp3)
            d = base.audio_dur(mp3)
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
    srt_path = os.path.join(OUTDIR, "stage7_backend.srt")
    with open(ass_path, "w", encoding="utf-8") as f:
        f.write(base.ASS_HEADER)
        for s, e, text in events:
            f.write(f"Dialogue: 0,{base.ass_time(s)},{base.ass_time(e)},Narration,,0,0,0,,{text}\n")
    with open(srt_path, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"{i}\n{base.srt_time(s)} --> {base.srt_time(e)}\n{text}\n\n")

    out = os.path.join(OUTDIR, "阶段七_前端到后端_解说字幕版.mp4")
    sh([FFMPEG, "-y", "-framerate", str(FPS), "-start_number", "0",
        "-i", os.path.join(seq, "%05d.png"), "-i", narration,
        "-vf", ("scale=1778:1000:flags=lanczos,pad=1920:1080:71:0:black,"
                f"subtitles={ass_path}:fontsdir=/usr/share/fonts,format=yuv420p"),
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
        "-c:a", "aac", "-b:a", "128k", "-shortest",
        "-movflags", "+faststart", out])

    tr = os.path.join(ROOT, "doc", "operation_record", "stage7_backend",
                      "stage7_backend_transcript.txt")
    with open(tr, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"[{i:02d}] {s:7.2f}-{e:7.2f}s  {text}\n")

    print(f"TOTAL {t:.3f}s / {idx} frames")
    print("VIDEO", out)
    print("SRT  ", srt_path)
    print("TEXT ", tr)


if __name__ == "__main__":
    main()
