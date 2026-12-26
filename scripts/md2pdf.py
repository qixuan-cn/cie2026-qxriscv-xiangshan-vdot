#!/usr/bin/env python3
"""把 Markdown（标题/段落/列表/表格/代码块）渲染为 A4 中文 PDF。

依赖：fpdf2、fontTools（fpdf2 自带）。系统需有 DejaVu（拉丁）与
DroidSansFallback（中日韩）字体。用法：

    python3 scripts/md2pdf.py in.md out.pdf --title "标题" [--cover]

说明：这是提交材料的排版工具，不做完整 CommonMark 解析；只覆盖本项目
Markdown 实际用到的语法，重点是中文断行、表格分页与可读性。
"""

import argparse
import os
import re
import sys

from fpdf import FPDF
from fontTools.ttLib import TTFont as FTFont
from PIL import Image

LAT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
LAT_B = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
CJK = "/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf"

PAGE_W, PAGE_H = 210, 297
MARGIN_L, MARGIN_R, MARGIN_T, MARGIN_B = 18, 18, 20, 18
CONTENT_W = PAGE_W - MARGIN_L - MARGIN_R
BOTTOM = PAGE_H - MARGIN_B

BODY_SIZE = 9.4
BODY_LH = 4.9
TABLE_SIZE = 8.0
TABLE_LH = 4.0
CODE_SIZE = 7.0
CODE_LH = 3.5


def load_cmap(path):
    f = FTFont(path, fontNumber=0)
    return set(f.getBestCmap().keys())


class MD2PDF(FPDF):
    def __init__(self, footer_title=""):
        super().__init__("P", "mm", "A4")
        self.footer_title = footer_title
        self.set_margins(MARGIN_L, MARGIN_T, MARGIN_R)
        self.set_auto_page_break(True, MARGIN_B)
        self.add_font("Lat", "", LAT)
        self.add_font("Lat", "B", LAT_B)
        self.add_font("Mono", "", MONO)
        self.add_font("CJK", "", CJK)
        self.add_font("CJK", "B", CJK)
        self.alias_nb_pages()
        self._cmap_lat = load_cmap(LAT)
        self._cmap_mono = load_cmap(MONO)
        self._cmap_cjk = load_cmap(CJK)

    # ---------- 字体选择 ----------
    def family_for(self, ch, style):
        code = ord(ch)
        if style == "code":
            if code in self._cmap_mono:
                return "Mono"
            return "CJK" if code in self._cmap_cjk else "Lat"
        if code in self._cmap_lat:
            return "Lat"
        if code in self._cmap_cjk:
            return "CJK"
        return "Lat"

    def set_run_font(self, family, style, size):
        fstyle = "B" if style == "b" and family in ("Lat", "CJK") else ""
        self.set_font(family, fstyle, size)

    def run_width(self, text, style, size):
        total = 0.0
        for chunk, fam in self.split_by_font(text, style):
            self.set_run_font(fam, style, size)
            total += self.get_string_width(chunk)
        return total

    def split_by_font(self, text, style):
        out = []
        for ch in text:
            fam = self.family_for(ch, style)
            if out and out[-1][1] == fam:
                out[-1] = (out[-1][0] + ch, fam)
            else:
                out.append((ch, fam))
        return out

    # ---------- 行内 Markdown ----------
    @staticmethod
    def parse_inline(text):
        runs = []
        i, n = 0, len(text)
        while i < n:
            if text.startswith("**", i):
                j = text.find("**", i + 2)
                if j != -1:
                    runs.append((text[i + 2:j], "b"))
                    i = j + 2
                    continue
                runs.append(("**", ""))
                i += 2
                continue
            if text[i] == "`":
                j = text.find("`", i + 1)
                if j != -1:
                    runs.append((text[i + 1:j], "code"))
                    i = j + 1
                    continue
                runs.append(("`", ""))
                i += 1
                continue
            j = i
            while j < n and not text.startswith("**", j) and text[j] != "`":
                j += 1
            runs.append((text[i:j], ""))
            i = j
        return runs

    @staticmethod
    def tokenize(runs):
        units = []
        for text, style in runs:
            buf = ""
            for ch in text:
                if ch == " ":
                    if buf:
                        units.append((buf, style))
                        buf = ""
                    units.append((" ", style))
                elif ch.isascii():
                    buf += ch
                else:
                    if buf:
                        units.append((buf, style))
                        buf = ""
                    units.append((ch, style))
            if buf:
                units.append((buf, style))
        # 中文避头点：把收尾标点粘到前一个单元，避免行首出现“）。”等
        closing = set("。，、；：？！）】」》〉〕”’·%")
        merged = []
        for u in units:
            if u[0] and all(ch in closing for ch in u[0]) and merged and merged[-1][0] != " ":
                merged[-1] = (merged[-1][0] + u[0], merged[-1][1])
            else:
                merged.append(u)
        return merged

    def wrap_runs(self, runs, max_w, size):
        units = []
        for text, style in self.tokenize(runs):
            if self.run_width(text, style, size) > max_w and len(text) > 1:
                units.extend((ch, style) for ch in text)
            else:
                units.append((text, style))
        lines, cur, cur_w = [], [], 0.0
        for text, style in units:
            w = self.run_width(text, style, size)
            if cur_w + w > max_w + 0.05 and cur_w > 0:
                if text == " ":
                    continue
                lines.append(cur)
                cur, cur_w = [], 0.0
            if not cur and text == " ":
                continue
            cur.append((text, style))
            cur_w += w
        if cur:
            lines.append(cur)
        return lines

    def draw_runs(self, x, y, runs, size, color=(32, 38, 48)):
        self.set_text_color(*color)
        self.set_xy(x, y)
        for text, style in runs:
            for chunk, fam in self.split_by_font(text, style):
                self.set_run_font(fam, style, size)
                w = self.get_string_width(chunk)
                x0 = self.get_x()
                self.set_xy(x0, y)
                self.cell(w, size / 2.835, chunk, border=0, align="L")
                # 中文无真粗体：用极轻微的重绘模拟
                if style == "b" and fam == "CJK":
                    self.set_xy(x0 + 0.07, y)
                    self.cell(w, size / 2.835, chunk, border=0, align="L")
                    self.set_xy(x0 + w, y)

    # ---------- 页面元素 ----------
    def footer(self):
        self.set_y(-12)
        self.set_draw_color(205, 210, 220)
        self.set_line_width(0.2)
        self.line(MARGIN_L, PAGE_H - 14, PAGE_W - MARGIN_R, PAGE_H - 14)
        self.set_text_color(130, 136, 148)
        self.draw_runs(MARGIN_L, PAGE_H - 12, [(self.footer_title, "")], 7.6, (130, 136, 148))
        self.set_text_color(130, 136, 148)
        self.set_font("Lat", "", 7.6)
        self.set_xy(MARGIN_L, PAGE_H - 12)
        self.cell(CONTENT_W, 6, f"Page {self.page_no()} / {{nb}}", align="R")

    def ensure(self, h):
        if self.get_y() + h > BOTTOM:
            self.add_page()

    # ---------- 块级渲染 ----------
    def heading(self, level, text):
        sizes = {1: 17.5, 2: 13.2, 3: 10.8, 4: 9.9}
        before = {1: 2, 2: 5.5, 3: 3.4, 4: 2.4}
        after = {1: 3, 2: 2.4, 3: 1.4, 4: 1.0}
        size = sizes[min(level, 4)]
        self.ensure(20 if level <= 2 else 13)
        if level == 1 and self.get_y() > MARGIN_T + 1:
            self.add_page()
        self.ln(before[level])
        y = self.get_y()
        runs = self.parse_inline(text)
        color = (24, 52, 88) if level <= 2 else (40, 62, 90)
        self.draw_runs(MARGIN_L, y, runs, size, color)
        self.set_y(y + size * 0.52)
        if level <= 2:
            self.set_draw_color(24, 52, 88) if level == 1 else self.set_draw_color(150, 170, 200)
            self.set_line_width(0.55 if level == 1 else 0.25)
            self.line(MARGIN_L, self.get_y() + 1.2, PAGE_W - MARGIN_R, self.get_y() + 1.2)
            self.ln(2.0 if level == 1 else 1.4)
        else:
            self.ln(after[level])

    def paragraph(self, text):
        runs = self.parse_inline(text)
        lines = self.wrap_runs(runs, CONTENT_W, BODY_SIZE)
        self.ensure(BODY_LH * 2)
        for line in lines:
            self.ensure(BODY_LH)
            y = self.get_y()
            self.draw_runs(MARGIN_L, y, line, BODY_SIZE)
            self.set_y(y + BODY_LH)
        self.ln(1.6)

    def bullet(self, text, ordered=False, index=1):
        indent = 5.2
        runs = self.parse_inline(text)
        marker = f"{index}." if ordered else "•"
        lines = self.wrap_runs(runs, CONTENT_W - indent, BODY_SIZE)
        self.ensure(BODY_LH * 2)
        for k, line in enumerate(lines):
            self.ensure(BODY_LH)
            y = self.get_y()
            if k == 0:
                self.draw_runs(MARGIN_L + 1.0, y, [(marker, "")], BODY_SIZE, (24, 52, 88))
            self.draw_runs(MARGIN_L + indent, y, line, BODY_SIZE)
            self.set_y(y + BODY_LH)
        self.ln(0.5)

    def blockquote(self, lines):
        text = " ".join(s.strip().lstrip(">").strip() for s in lines if s.strip().lstrip(">").strip())
        runs = self.parse_inline(text)
        wrapped = self.wrap_runs(runs, CONTENT_W - 6, BODY_SIZE - 0.4)
        total_h = len(wrapped) * (BODY_LH - 0.3) + 2.2
        self.ensure(total_h + 1)
        y0 = self.get_y()
        if self.get_y() + total_h > BOTTOM:
            self.add_page()
            y0 = self.get_y()
        self.set_fill_color(242, 245, 250)
        self.rect(MARGIN_L, y0, CONTENT_W, total_h, "F")
        self.set_fill_color(70, 110, 170)
        self.rect(MARGIN_L, y0, 1.1, total_h, "F")
        y = y0 + 1.1
        for line in wrapped:
            self.draw_runs(MARGIN_L + 4.2, y, line, BODY_SIZE - 0.4, (62, 72, 86))
            y += BODY_LH - 0.3
        self.set_y(y0 + total_h + 1.4)

    def code_block(self, lines):
        text_lines = []
        for raw in lines:
            if self.run_width(raw, "code", CODE_SIZE) <= CONTENT_W - 4:
                text_lines.append(raw)
            else:
                # 超宽行按字符硬切
                buf = ""
                for ch in raw:
                    if self.run_width(buf + ch, "code", CODE_SIZE) > CONTENT_W - 4 and buf:
                        text_lines.append(buf)
                        buf = ch
                    else:
                        buf += ch
                text_lines.append(buf)
        block_h = len(text_lines) * CODE_LH + 2.4
        if self.get_y() + block_h > BOTTOM:
            if block_h < BOTTOM - MARGIN_T:
                self.add_page()
        remaining = text_lines
        while remaining:
            y0 = self.get_y()
            avail = BOTTOM - y0 - 2.0
            take = max(1, int(avail // CODE_LH))
            part, remaining = remaining[:take], remaining[take:]
            h = len(part) * CODE_LH + 2.4
            self.set_fill_color(246, 248, 251)
            self.rect(MARGIN_L, y0, CONTENT_W, h, "F")
            self.set_fill_color(200, 210, 225)
            self.rect(MARGIN_L, y0, 0.9, h, "F")
            y = y0 + 1.2
            for raw in part:
                self.set_text_color(48, 54, 66)
                self.set_xy(MARGIN_L + 3.0, y)
                for chunk, fam in self.split_by_font(raw, "code"):
                    self.set_font(fam, "", CODE_SIZE)
                    self.cell(self.get_string_width(chunk), CODE_LH, chunk, border=0)
                y += CODE_LH
            self.set_y(y0 + h)
            if remaining:
                self.add_page()
        self.ln(1.6)

    def draw_image(self, path, alt=""):
        if not os.path.exists(path):
            self.paragraph(f"[图片缺失: {path}]")
            return
        with Image.open(path) as im:
            iw, ih = im.size
        max_w = CONTENT_W
        max_h = BOTTOM - MARGIN_T - 14
        w = max_w
        h = w * ih / iw
        if h > max_h:
            h = max_h
            w = h * iw / ih
        self.ensure(h + 8)
        y = self.get_y()
        x = MARGIN_L + (CONTENT_W - w) / 2
        self.image(path, x, y, w, h)
        self.set_y(y + h + 1.0)
        if alt:
            self.draw_runs(MARGIN_L, self.get_y(), [(alt, "")], 8.0, (105, 112, 126))
            self.set_y(self.get_y() + 4.2)
        self.ln(1.4)

    def rule(self):
        self.ln(1.2)
        self.set_draw_color(190, 198, 212)
        self.set_line_width(0.3)
        self.line(MARGIN_L, self.get_y(), PAGE_W - MARGIN_R, self.get_y())
        self.ln(2.4)

    def table(self, rows):
        if not rows:
            return
        ncol = max(len(r) for r in rows)
        rows = [r + [""] * (ncol - len(r)) for r in rows]
        # 列宽：极窄列给固定宽，其余按最长内容（CJK 记 2）分配
        raw = []
        for c in range(ncol):
            m = 2
            for r in rows:
                txt = re.sub(r"\*\*|`", "", r[c])
                disp = sum(2 if ord(ch) > 127 else 1 for ch in txt)
                m = max(m, min(46, disp))
            raw.append(m)
        fixed = [i for i in range(ncol) if raw[i] <= 4 and ncol >= 3]
        pool = [i for i in range(ncol) if i not in fixed]
        widths = [0.0] * ncol
        fixed_w = 11.0 if fixed else 0.0
        avail = CONTENT_W - fixed_w * len(fixed)
        wts = [max(4, min(46, raw[i])) for i in pool]
        tw = sum(wts) or 1
        for i in fixed:
            widths[i] = fixed_w
        for i, w in zip(pool, wts):
            widths[i] = avail * w / tw

        header = rows[0]
        body = rows[1:]
        cell_pad_x, cell_pad_y = 1.4, 1.1

        def row_height(row):
            mx = 1
            for c in range(ncol):
                inner = widths[c] - 2 * cell_pad_x
                lines = self.wrap_runs(self.parse_inline(row[c]), inner, TABLE_SIZE)
                mx = max(mx, len(lines))
            return mx * TABLE_LH + 2 * cell_pad_y, mx

        self.ensure(12)
        y = self.get_y()

        def draw_row(row, y, is_head=False):
            h, _ = row_height(row)
            if is_head:
                self.set_fill_color(232, 238, 248)
                self.rect(MARGIN_L, y, CONTENT_W, h, "F")
            x = MARGIN_L
            for c in range(ncol):
                inner = widths[c] - 2 * cell_pad_x
                lines = self.wrap_runs(self.parse_inline(row[c]), inner, TABLE_SIZE)
                yy = y + cell_pad_y
                for line in lines:
                    if is_head:
                        line = [(t, "b" if st == "" else st) for t, st in line]
                    self.draw_runs(x + cell_pad_x, yy, line, TABLE_SIZE,
                                   (28, 40, 58) if is_head else (40, 46, 58))
                    yy += TABLE_LH
                x += widths[c]
            # 分隔线
            self.set_draw_color(206, 214, 226)
            self.set_line_width(0.18)
            self.line(MARGIN_L, y, PAGE_W - MARGIN_R, y)
            self.line(MARGIN_L, y + h, PAGE_W - MARGIN_R, y + h)
            x = MARGIN_L
            for c in range(ncol - 1):
                x += widths[c]
                self.line(x, y, x, y + h)
            return h

        y = self.get_y()
        if y + row_height(header)[0] > BOTTOM:
            self.add_page()
            y = self.get_y()
        h = draw_row(header, y, True)
        self.set_y(y + h)
        for r in body:
            h, _ = row_height(r)
            if self.get_y() + h > BOTTOM:
                self.add_page()
                y = self.get_y()
                hh = draw_row(header, y, True)
                self.set_y(y + hh)
            y = self.get_y()
            draw_row(r, y, False)
            self.set_y(y + h)
        self.ln(2.2)

    def cover(self, title, subtitle, meta):
        self.add_page()
        self.set_fill_color(23, 48, 82)
        self.rect(0, 0, PAGE_W, 96, "F")
        self.set_fill_color(214, 132, 60)
        self.rect(0, 96, PAGE_W, 2.6, "F")

        self.draw_runs(MARGIN_L, 26, [("2026 CIE · 启煊Vdot · 技术延伸篇", "")], 9.5, (196, 212, 232))

        lines = self.wrap_runs([(title, "b")], CONTENT_W, 24)
        y = 42
        for line in lines:
            self.draw_runs(MARGIN_L, y, line, 24, (255, 255, 255))
            y += 11.5

        if subtitle:
            y += 3
            for line in self.wrap_runs([(subtitle, "")], CONTENT_W, 10.5):
                self.draw_runs(MARGIN_L, y, line, 10.5, (214, 224, 238))
                y += 5.6

        y = 116
        self.set_draw_color(200, 208, 220)
        self.set_line_width(0.3)
        self.line(MARGIN_L, y, PAGE_W - MARGIN_R, y)
        y += 8
        for item in meta:
            for line in self.wrap_runs(self.parse_inline(item), CONTENT_W, 10):
                self.draw_runs(MARGIN_L, y, line, 10, (58, 66, 80))
                y += 5.8
        y += 6
        self.draw_runs(MARGIN_L, y, [("本文件中的数字均来自仓库内可复现脚本；未标注“目标”者为仿真实测值。", "")],
                       9, (110, 118, 132))
        self.add_page()

    def render(self, text, cover=False, title="", subtitle="", meta=None):
        if cover:
            self.cover(title, subtitle, meta or [])
        else:
            self.add_page()
        lines = text.splitlines()
        i, n = 0, len(lines)
        skipped_h1 = False
        while i < n:
            line = lines[i]
            s = line.strip()
            m = re.match(r"^!\[(.*?)\]\((.*?)\)\s*$", s)
            if m:
                self.draw_image(m.group(2), m.group(1))
                i += 1
                continue
            if s.startswith("```"):
                j = i + 1
                buf = []
                while j < n and not lines[j].strip().startswith("```"):
                    buf.append(lines[j])
                    j += 1
                self.code_block(buf)
                i = j + 1
                continue
            if re.match(r"^#{1,6}\s+", s):
                level = len(s) - len(s.lstrip("#"))
                head = s[level:].strip()
                if level == 1 and cover and not skipped_h1:
                    skipped_h1 = True
                    i += 1
                    continue
                self.heading(level, head)
                i += 1
                continue
            if re.match(r"^\|.*\|$", s):
                rows = []
                j = i
                while j < n and re.match(r"^\|.*\|$", lines[j].strip()):
                    row = lines[j].strip()
                    if not re.match(r"^\|[\s:|\-]+\|$", row):
                        cells = [c.strip() for c in row.strip("|").split("|")]
                        rows.append(cells)
                    j += 1
                self.table(rows)
                i = j
                continue
            if s.startswith(">"):
                j = i
                buf = []
                while j < n and lines[j].strip().startswith(">"):
                    buf.append(lines[j])
                    j += 1
                self.blockquote(buf)
                i = j
                continue
            if re.match(r"^[-*]\s+", s):
                self.bullet(s[2:].strip())
                i += 1
                continue
            m = re.match(r"^(\d+)\.\s+(.*)$", s)
            if m:
                self.bullet(m.group(2), ordered=True, index=int(m.group(1)))
                i += 1
                continue
            if s in ("---", "***", "___"):
                self.rule()
                i += 1
                continue
            if not s:
                i += 1
                continue
            # 段落：收集到空行或块级标记
            buf = [s]
            j = i + 1
            while j < n:
                t = lines[j].strip()
                if (not t or t.startswith("#") or t.startswith("|") or t.startswith(">")
                        or t.startswith("```") or re.match(r"^[-*]\s+", t)
                        or re.match(r"^!\[.*?\]\(.*?\)\s*$", t)
                        or re.match(r"^\d+\.\s+", t) or t in ("---", "***", "___")):
                    break
                buf.append(t)
                j += 1
            self.paragraph("".join(buf))
            i = j


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--title", default="")
    ap.add_argument("--subtitle", default="")
    ap.add_argument("--meta", action="append", default=[])
    ap.add_argument("--cover", action="store_true")
    ap.add_argument("--footer", default="")
    args = ap.parse_args()

    with open(args.src, encoding="utf-8") as f:
        text = f.read()
    title = args.title or next((l[2:].strip() for l in text.splitlines() if l.startswith("# ")), "")
    pdf = MD2PDF(footer_title=args.footer or title)
    pdf.render(text, cover=args.cover, title=title, subtitle=args.subtitle, meta=args.meta)
    pdf.output(args.dst)
    print(f"OK {args.dst} ({pdf.page_no()} pages)")


if __name__ == "__main__":
    sys.exit(main())
