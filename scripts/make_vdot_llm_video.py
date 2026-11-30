#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成阶段六 VDOT-LLM 端侧推理解说字幕视频。

画面全部由真实产物渲染，不做示意动画：
  - 日志取自 vdot_llm/out/evidence（本机现场运行 generate.py / verify_nemu.py 的原始输出）
  - 源码取自 vdot_llm/runtime 与 vdot_llm/host 的实际文件
  - 表格数字取自上述日志与 vdot_llm/README.md

输出：
  doc/operation_record/stage6_vdot_llm/video/阶段六_VDOT_LLM端侧推理_解说字幕版.mp4
  doc/operation_record/stage6_vdot_llm/video/stage6_vdot_llm.srt
  doc/operation_record/stage6_vdot_llm/stage6_vdot_llm_transcript.txt

依赖：Pillow、ffmpeg（libass）、edge-tts
用法：PYTHONPATH=/tmp/vidlib python3 scripts/make_vdot_llm_video.py
"""

import os
import re
import shutil
import sys

from PIL import ImageDraw

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_riscvtpu_video as base  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EVID = os.path.join(ROOT, "vdot_llm", "out", "evidence")
OUTDIR = os.path.join(ROOT, "doc", "operation_record", "stage6_vdot_llm", "video")
WORK = os.path.join(ROOT, "build", "stage6_video")

W, H, FPS = base.W, base.H, base.FPS
FFMPEG = base.FFMPEG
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


def scene_log(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "原始日志")
    panel(d, 56, 150, W - 56, 950)
    path = os.path.join(EVID, sc["log"])
    lines = base.log_lines(path, sc["anchor"], sc.get("before", 15), sc.get("after", 1))
    d.text((84, 168), "vdot_llm/out/evidence/" + sc["log"], font=font(24, mono=True), fill=ACCENT)
    d.text((W - 300, 168), "evidence", font=font(22), fill=MUTED)
    d.line([(84, 208), (W - 84, 208)], fill=PANEL_EDGE, width=1)
    f = font(27, mono=True)
    y = 226
    for ln in lines[:18]:
        u = ln.strip()
        color = GREEN if (u.startswith("[PASS]") or u.startswith("RESULT: PASS")
                          or u.startswith("我是一个") or "[gen" in u) else (
            RED if "FAIL" in u else TEXT)
        d.text((84, y), fit(d, ln.replace("\t", "    "), f, W - 200), font=f, fill=color)
        y += 39
    caption(d, sc.get("caption", ""))
    return img


def scene_code(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "真实源码")
    panel(d, 56, 150, W - 56, 950)
    full = os.path.join(ROOT, sc["file"])
    lines, start = base.code_window(full, sc["anchor"], sc.get("before", 4), sc.get("count", 16))
    d.text((84, 168), sc["file"], font=font(24, mono=True), fill=ACCENT)
    d.text((W - 300, 168), "source", font=font(22), fill=MUTED)
    d.line([(84, 208), (W - 84, 208)], fill=PANEL_EDGE, width=1)
    f = font(26, mono=True)
    fn = font(22, mono=True)
    y = 226
    for i, ln in enumerate(lines[:18]):
        d.text((92, y + 4), f"{start + i:4d}", font=fn, fill=(100, 116, 139))
        u = ln.strip()
        color = (134, 239, 172) if (u.startswith("#") or u.startswith("//")) else (
            (125, 211, 252) if any(t in ln for t in ("vdot", "int8", "vsetvli", "acc",
                                                     "quantize", "run_vdot")) else TEXT)
        d.text((190, y), fit(d, ln.replace("\t", "    "), f, W - 300), font=f, fill=color)
        y += 38
    caption(d, sc.get("caption", ""))
    return img


def scene_flow(sc):
    img = base.background()
    d = ImageDraw.Draw(img)
    header(d, sc["title"], "端到端管线")
    boxes = [
        ("文本 → token ids", "Qwen chat template · tokenizer.json", 146, ACCENT),
        ("Qwen2 前向控制流（NumPy）", "RMSNorm / RoPE / GQA / SwiGLU / KV cache", 286, TEXT),
        ("QLinear：INT8 W8A8", "权重按行量化 · 激活按向量量化 · int8×int8→int32", 426, AMBER),
        ("vdot 后端", "numpy：int32 累加（与 vdot8 等价） / nemu：裸机 vdot.vv", 566, GREEN),
        ("反量化 + argmax", "y = acc × (s_x × s_w) → 下一个 token（greedy）", 706, TEXT),
    ]
    x0, x1 = 130, 1180
    for name, desc, y, c in boxes:
        panel(d, x0, y, x1, y + 126)
        d.text((x0 + 30, y + 20), name, font=font(36, bold=True), fill=c)
        d.text((x0 + 30, y + 76), fit(d, desc, font(24), x1 - x0 - 60),
               font=font(24), fill=MUTED)
    for y in (272, 412, 552, 692):
        d.line([(650, y), (650, y + 14)], fill=ACCENT, width=4)
        d.polygon([(638, y + 6), (662, y + 6), (650, y + 24)], fill=ACCENT)

    panel(d, 1220, 146, 1800, 832, fill=(14, 22, 42))
    d.text((1250, 172), "本片证据", font=font(30, bold=True), fill=GREEN)
    ev = ["真实 Qwen 权重（943 MiB）",
          "真实激活（NumPy 前向一次）",
          "NEMU 真实执行 vdot.vv",
          "5 个线性层逐位对拍 max_abs_diff=0",
          "端到端生成 17 个 token",
          "解码步可切 NEMU（约 63 s/token）"]
    y = 226
    for s in ev:
        d.text((1250, y), "· " + s, font=font(24), fill=TEXT)
        y += 50
    d.text((1250, 540), "诚实边界", font=font(30, bold=True), fill=AMBER)
    yy = 592
    for s in ["控制流在宿主完成", "不是整模型一次性进 NEMU", "8 MiB 裸机 RAM < 943 MiB 权重"]:
        d.text((1250, yy), "· " + s, font=font(23), fill=MUTED)
        yy += 46
    caption(d, sc.get("caption", ""))
    return img


RENDER = {
    "title": base.scene_title,
    "end": base.scene_end,
    "flow": scene_flow,
    "log": scene_log,
    "code": scene_code,
    "table": base.scene_table,
}


SCENES = [
    {"kind": "title", "title": "VDOT-LLM：用 vdot 指令运行小千问",
     "subtitle": "Qwen2.5-0.5B-Instruct · INT8 量化 · NEMU 真实指令执行 · 逐位验证",
     "bullets": ["指令：vdot.vv（INT8，8 路点积，SEW=8 / LMUL=1）",
                 "模型：hidden 896 / 24 层 / 14 头 / 2 KV 头",
                 "载体：NEMU + vdot 语义扩展",
                 "证据：真实权重逐位验证与端到端生成"],
     "caption": "画面来自本机真实日志、真实源码与实测结果，不做示意动画",
     "narr": "这是 VDOT-LLM 端侧推理实验。用本项目的 vdot 向量点积指令，承载千问二点五、零点五 B 指令微调模型的线性层计算。本片画面全部来自本机真实日志、真实源码与实测结果。",
     "min": 10},

    {"kind": "flow", "title": "系统结构：控制流在宿主，矩阵乘走 vdot",
     "caption": "Transformer 控制流由 NumPy 完成；所有线性层为 INT8 W8A8，算术口径与 vdot8 一致",
     "narr": "整体结构是：文本先切成 token，Transformer 的控制流，包括 RMSNorm、RoPE、GQA 注意力、SwiGLU 和 KV cache，全部在宿主用 NumPy 完成；所有线性层收敛到 QLinear，权重按输出通道、激活按 token 向量做 INT8 量化，int8 乘 int8 累加到 int32，与 vdot8 指令完全一致。后端可以在 numpy 与 nemu 之间切换。最后反量化并取 argmax 得到下一个 token。",
     "min": 17},

    {"kind": "log", "title": "端到端生成：连贯中文输出", "log": "01_generate_numpy.log",
     "anchor": r"我是一个", "before": 13,
     "caption": "NumPy 后端（INT8 / vdot 算术）贪心生成 17 token，单步约 7.5–8.5 秒",
     "narr": "先看端到端生成。问题是用一句话介绍自己。NumPy 后端按 INT8 口径贪心解码，一共生成十七个 token，输出是一句连贯的中文：我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。宿主上单步约八秒。",
     "min": 12},

    {"kind": "log", "title": "NEMU 逐位验证：真实权重零误差", "log": "02_verify_nemu.log",
     "anchor": r"RESULT: PASS", "before": 8,
     "caption": "5 个目标（含 896×4864 与 lm_head 行切片）max_abs_diff 均为 0",
     "narr": "关键证据是逐位验证。脚本先用 NumPy 完整前向一次，记录每个线性层的真实输入激活，再用该层真实权重构造 NEMU 镜像执行裸机内核。五个目标覆盖 q、o、gate、十二层的 down，以及 embed 的 lm_head 行切片。最大绝对误差全部为零，结果 PASS。",
     "min": 14},

    {"kind": "log", "title": "解码步在 NEMU 上执行 vdot", "log": "03_generate_nemu.log",
     "anchor": r"gen 02", "before": 7,
     "caption": "预填充在 NumPy；解码切到 NEMU，逐 matvec 执行 vdot.vv，约 63 秒/token",
     "narr": "第三步把解码真正切到 NEMU。预填充仍在 NumPy 完成，之后每个线性层的矩阵向量乘都在裸机内核上执行 vdot 指令。两步解码分别输出我、是一个，与 NumPy 后端完全一致，证明执行路径正确；因为逐次启动解释器，约六十三秒一个 token。",
     "min": 14},

    {"kind": "code", "title": "源码：vdot.vv 的机器码与封装", "file": "vdot_llm/runtime/vdot.S",
     "anchor": "0xFE2081D7", "before": 10, "count": 13,
     "caption": "vdot.vv v3,v1,v2：opcode 0x57 / funct3 000 / funct6 111111 / vm=1 → 0xFE2081D7",
     "narr": "源码层面，裸机内核把八路点积封装成 vdot8。先设置 e8、m1，装入两组八个 int8，然后是一条手工编码的 vdot 指令，机器码 F E 2 0 8 1 D 7，结果从 v3 取回。入口还会先把 mstatus 的 VS 位置为初始态，否则向量指令非法。",
     "min": 13},

    {"kind": "code", "title": "源码：INT8 线性层的量化口径", "file": "vdot_llm/host/model.py",
     "anchor": "acc = x_i8.astype", "before": 13, "count": 16,
     "caption": "权重按行、激活按向量量化；int32 累加后按 s_x × s_w 反量化",
     "narr": "宿主侧的 QLinear 展示量化口径。激活按 token 向量量化出缩放因子，权重按输出通道预先量化；分块后做 int32 矩阵乘，再乘以激活缩放与权重缩放，可选加偏置。nemu 后端则把同样分块送进裸机内核。",
     "min": 13},

    {"kind": "code", "title": "源码：裸机内核按行调用 vdot8", "file": "vdot_llm/runtime/vdot_matvec.c",
     "anchor": "acc += vdot8", "before": 11, "count": 15,
     "caption": "job 头 24 字节（m,k,w/x/y_off）；每行按 k 以 8 为步长累加，经 UART 输出十六进制",
     "narr": "裸机内核从固定 job 区读取行数、列数与各段偏移，逐行按八的步长调用 vdot8 累加，写回 int32 结果，并通过 UART 以十六进制逐行输出，宿主解析后与参考比对。",
     "min": 12},

    {"kind": "table", "title": "实测汇总与诚实边界",
     "caption": "完整权重 943 MiB 无法装入 8 MiB 裸机 RAM；63 s/token 为解释器开销，不代表硬件性能",
     "rows": [
         ("目标模型", "Qwen2.5-0.5B-Instruct（943 MiB）", False),
         ("量化口径", "INT8 W8A8（权重按行 / 激活按向量）", False),
         ("端到端生成", "17 token 连贯中文", True),
         ("NEMU 逐位验证", "5 目标 max_abs_diff = 0", True),
         ("NEMU 解码一致性", "2 token 与 NumPy 相同", True),
         ("解码耗时（NEMU）", "约 63 s / token", False),
         ("解码耗时（NumPy）", "约 8 s / token", False),
         ("vdot 编码", "0xFE2081D7", False),
         ("裸机 RAM vs 权重", "8 MiB vs 943 MiB", False),
     ],
     "narr": "汇总实测结果。模型是千问二点五、零点五 B，权重九百四十三兆；量化是 INT8 的权重量化加激活量化；端到端生成十七个 token；NEMU 上五个目标逐位零误差；解码两步与 NumPy 一致。NEMU 解码约六十三秒一个 token，NumPy 约八秒，差距来自逐次进程启动。边界必须说清：完整权重装不进八兆的裸机内存，所以不是整模型在 NEMU 内一次性跑完，六十三秒也不是硬件性能。",
     "min": 18},

    {"kind": "end", "title": "边界与后续", "bullets": [
        "控制流在宿主完成；线性层 INT8，算术口径与 vdot8 一致",
        "不是整模型一次性进 NEMU（943 MiB 权重 > 8 MiB 裸机 RAM）",
        "预填充 NumPy；解码可切 NEMU 逐 matvec 执行 vdot.vv",
        "后续：权重流式加载、批量矩阵乘入内核、分组量化",
        "结论均可由仓库脚本与随包日志复现"],
     "caption": "VDOT-LLM 证据链：日志 + 源码 + 实测表格",
     "narr": "最后说明边界与后续。控制流在宿主完成，线性层是 INT8，算术口径与 vdot8 一致；完整模型不能一次性放进 NEMU，所以采用 NumPy 预填充加解码按步路由。后续可以做权重流式加载、把批量矩阵乘放进内核，或用分组量化改善长文本质量。以上结论都可以用仓库脚本与随包日志复现。",
     "min": 12},
]


def prepare_chunks(text):
    """切分字幕；把纯标点片段并入前一段，避免 TTS 无音频。"""
    chunks = base.split_chunks(text)
    out = []
    for c in chunks:
        if not re.search(r"[\w\u4e00-\u9fff]", c):
            if out:
                out[-1] += c
                continue
        out.append(c)
    return out


def main():
    for p in ("01_generate_numpy.log", "02_verify_nemu.log", "03_generate_nemu.log"):
        if not os.path.exists(os.path.join(EVID, p)):
            raise SystemExit(f"缺少证据文件：{EVID}/{p}")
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
        chunks = prepare_chunks(sc["narr"])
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
    srt_path = os.path.join(OUTDIR, "stage6_vdot_llm.srt")
    with open(ass_path, "w", encoding="utf-8") as f:
        f.write(base.ASS_HEADER)
        for s, e, text in events:
            f.write(f"Dialogue: 0,{base.ass_time(s)},{base.ass_time(e)},Narration,,0,0,0,,{text}\n")
    with open(srt_path, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"{i}\n{base.srt_time(s)} --> {base.srt_time(e)}\n{text}\n\n")

    out = os.path.join(OUTDIR, "阶段六_VDOT_LLM端侧推理_解说字幕版.mp4")
    sh([FFMPEG, "-y", "-framerate", str(FPS), "-start_number", "0",
        "-i", os.path.join(seq, "%05d.png"), "-i", narration,
        "-vf", ("scale=1778:1000:flags=lanczos,pad=1920:1080:71:0:black,"
                f"subtitles={ass_path}:fontsdir=/usr/share/fonts,format=yuv420p"),
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
        "-c:a", "aac", "-b:a", "128k", "-shortest",
        "-movflags", "+faststart", out])

    tr = os.path.join(ROOT, "doc", "operation_record", "stage6_vdot_llm",
                      "stage6_vdot_llm_transcript.txt")
    with open(tr, "w", encoding="utf-8") as f:
        for i, (s, e, text) in enumerate(events, 1):
            f.write(f"[{i:02d}] {s:7.2f}-{e:7.2f}s  {text}\n")

    print(f"TOTAL {t:.3f}s / {idx} frames")
    print("VIDEO", out)
    print("SRT  ", srt_path)
    print("TEXT ", tr)


if __name__ == "__main__":
    main()
