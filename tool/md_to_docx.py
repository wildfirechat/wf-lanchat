#!/usr/bin/env python3
"""把 Markdown 手册转成排版好的 Word 文档（中文优先）。

只用标准库 + python-docx，覆盖手册里实际用到的 Markdown 语法：
标题、段落、无序/有序列表、GFM 表格、围栏代码块、行内 **加粗** 与 `代码`。

用法：
    python3 tool/md_to_docx.py [输入.md] [输出.docx]

文档标题取 Markdown 里的第一个一级标题，页脚也用它。

中文排版说明：python-docx 只设 run.font.name 不会影响中文，必须同时写
w:eastAsia，否则 Word 里中文会退回默认字体（甚至显示不一致）。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

from docx import Document
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH, WD_BREAK
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Cm, Pt, RGBColor

BODY_FONT_CN = "微软雅黑"
BODY_FONT_EN = "Microsoft YaHei"
CODE_FONT = "Consolas"
ACCENT = RGBColor(0x1F, 0x4E, 0x79)
CODE_SHADE = "F2F4F7"
HEADER_SHADE = "EAF1F8"


def set_run_font(run, *, cn=BODY_FONT_CN, en=BODY_FONT_EN, size=None, bold=None,
                 color=None):
    """同时设置西文与中文（eastAsia）字体，保证中文按预期渲染。"""
    run.font.name = en
    if size is not None:
        run.font.size = Pt(size)
    if bold is not None:
        run.bold = bold
    if color is not None:
        run.font.color.rgb = color
    rpr = run._element.get_or_add_rPr()
    rfonts = rpr.find(qn("w:rFonts"))
    if rfonts is None:
        rfonts = OxmlElement("w:rFonts")
        rpr.append(rfonts)
    rfonts.set(qn("w:ascii"), en)
    rfonts.set(qn("w:hAnsi"), en)
    rfonts.set(qn("w:eastAsia"), cn)


def shade(paragraph_or_cell, fill: str):
    """给段落或单元格加底色（也接受原始 XML 元素）。"""
    el = getattr(paragraph_or_cell, "_element", paragraph_or_cell)
    pr = el.find(qn("w:pPr")) if el.tag.endswith("}p") else el.find(qn("w:tcPr"))
    if pr is None:
        pr = OxmlElement("w:pPr" if el.tag.endswith("}p") else "w:tcPr")
        el.insert(0, pr)
    shd = OxmlElement("w:shd")
    shd.set(qn("w:val"), "clear")
    shd.set(qn("w:color"), "auto")
    shd.set(qn("w:fill"), fill)
    pr.append(shd)


def shade_run(run, fill: str):
    """给一段文字加底色（行内代码效果）。"""
    rpr = run._element.get_or_add_rPr()
    shd = OxmlElement("w:shd")
    shd.set(qn("w:val"), "clear")
    shd.set(qn("w:color"), "auto")
    shd.set(qn("w:fill"), fill)
    rpr.append(shd)


def add_page_number_footer(section, text: str):
    footer = section.footer
    p = footer.paragraphs[0] if footer.paragraphs else footer.add_paragraph()
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run = p.add_run(text + "    第 ")
    set_run_font(run, size=9, color=RGBColor(0x66, 0x66, 0x66))
    fld_begin = OxmlElement("w:fldChar")
    fld_begin.set(qn("w:fldCharType"), "begin")
    instr = OxmlElement("w:instrText")
    instr.set(qn("xml:space"), "preserve")
    instr.text = "PAGE"
    fld_end = OxmlElement("w:fldChar")
    fld_end.set(qn("w:fldCharType"), "end")
    run2 = p.add_run()
    run2._element.append(fld_begin)
    run2._element.append(instr)
    run2._element.append(fld_end)
    set_run_font(run2, size=9, color=RGBColor(0x66, 0x66, 0x66))
    run3 = p.add_run(" 页")
    set_run_font(run3, size=9, color=RGBColor(0x66, 0x66, 0x66))


INLINE_RE = re.compile(r"(\*\*.+?\*\*|`[^`]+`)")


def add_inline(paragraph, text: str, *, size=10.5, bold=False, code_size=9.5):
    """写入一段带行内格式的文本（**加粗**、`代码`）。"""
    for token in INLINE_RE.split(text):
        if not token:
            continue
        if token.startswith("**") and token.endswith("**") and len(token) > 4:
            run = paragraph.add_run(token[2:-2])
            set_run_font(run, size=size, bold=True)
        elif token.startswith("`") and token.endswith("`") and len(token) > 2:
            run = paragraph.add_run(token[1:-1])
            set_run_font(run, cn=BODY_FONT_CN, en=CODE_FONT, size=code_size)
            shade_run(run, CODE_SHADE)
        else:
            run = paragraph.add_run(token)
            set_run_font(run, size=size, bold=bold)


def parse_table_row(line: str):
    inner = line.strip()
    if inner.startswith("|"):
        inner = inner[1:]
    if inner.endswith("|"):
        inner = inner[:-1]
    return [c.strip() for c in inner.split("|")]


def is_separator_row(line: str) -> bool:
    cells = parse_table_row(line)
    return bool(cells) and all(re.fullmatch(r":?-{2,}:?", c) for c in cells)


def _col_ratios(cols: int) -> list[float]:
    """按列数给一个合理的宽度比例，避免窄列把长文本挤成多行。"""
    if cols == 2:
        return [0.28, 0.72]
    if cols == 3:
        return [0.22, 0.34, 0.44]
    if cols == 4:
        return [0.18, 0.26, 0.28, 0.28]
    return [1.0 / cols] * cols


def add_table(doc, rows: list[list[str]], text_width_cm: float = 16.0):
    cols = max(len(r) for r in rows)
    table = doc.add_table(rows=len(rows), cols=cols)
    table.style = "Table Grid"
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    # 固定列宽（autofit 会让 Word 自己算，长中文容易挤成很多行）
    table.autofit = False
    table.allow_autofit = False

    ratios = _col_ratios(cols)
    widths = [Cm(text_width_cm * r) for r in ratios]
    for c_idx in range(cols):
        table.columns[c_idx].width = widths[c_idx]

    for r_idx, row in enumerate(rows):
        # 行内禁止跨页拆分 + 首行作为表头在每页重复
        tr_pr = table.rows[r_idx]._tr.get_or_add_trPr()
        tr_pr.append(OxmlElement("w:cantSplit"))
        if r_idx == 0:
            tr_pr.append(OxmlElement("w:tblHeader"))

        for c_idx in range(cols):
            text = row[c_idx] if c_idx < len(row) else ""
            cell = table.cell(r_idx, c_idx)
            cell.width = widths[c_idx]
            cell.text = ""
            p = cell.paragraphs[0]
            p.paragraph_format.space_before = Pt(2)
            p.paragraph_format.space_after = Pt(2)
            p.paragraph_format.line_spacing = 1.25
            add_inline(p, text, size=9.5, bold=(r_idx == 0), code_size=8.5)
            if r_idx == 0:
                shade(cell, HEADER_SHADE)
    return table


def add_code_block(doc, lines: list[str]):
    for line in lines or [""]:
        p = doc.add_paragraph()
        pf = p.paragraph_format
        pf.space_before = Pt(2)
        pf.space_after = Pt(2)
        pf.left_indent = Cm(0.4)
        pf.line_spacing = 1.0
        run = p.add_run(line if line else " ")
        set_run_font(run, cn=BODY_FONT_CN, en=CODE_FONT, size=9)
        shade(p, CODE_SHADE)


def convert(md_path: Path, docx_path: Path, title: str):
    lines = md_path.read_text(encoding="utf-8").splitlines()
    doc = Document()

    # 页面：A4，适度页边距
    for section in doc.sections:
        section.page_width = Cm(21.0)
        section.page_height = Cm(29.7)
        section.top_margin = Cm(2.2)
        section.bottom_margin = Cm(2.0)
        section.left_margin = Cm(2.4)
        section.right_margin = Cm(2.4)

    normal = doc.styles["Normal"]
    normal.font.name = BODY_FONT_EN
    normal.font.size = Pt(10.5)
    normal.element.rPr.rFonts.set(qn("w:eastAsia"), BODY_FONT_CN)
    normal.paragraph_format.line_spacing = 1.4
    normal.paragraph_format.space_after = Pt(4)

    for name, size in (("Heading 1", 16), ("Heading 2", 13.5), ("Heading 3", 12)):
        st = doc.styles[name]
        st.font.name = BODY_FONT_EN
        st.font.size = Pt(size)
        st.font.bold = True
        st.font.color.rgb = ACCENT
        st.element.rPr.rFonts.set(qn("w:eastAsia"), BODY_FONT_CN)
        st.paragraph_format.space_before = Pt(12)
        st.paragraph_format.space_after = Pt(6)

    add_page_number_footer(doc.sections[0], title)

    i = 0
    first_heading_done = False
    while i < len(lines):
        raw = lines[i]
        line = raw.rstrip()

        # 空行
        if not line.strip():
            i += 1
            continue

        # 分隔线
        if re.fullmatch(r"-{3,}|\*{3,}", line.strip()):
            i += 1
            continue

        # 围栏代码块
        if line.strip().startswith("```"):
            i += 1
            block = []
            while i < len(lines) and not lines[i].strip().startswith("```"):
                block.append(lines[i].rstrip("\n"))
                i += 1
            i += 1
            add_code_block(doc, block)
            continue

        # 表格
        if line.strip().startswith("|") and i + 1 < len(lines) and is_separator_row(lines[i + 1]):
            rows = [parse_table_row(line)]
            i += 2
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(parse_table_row(lines[i]))
                i += 1
            add_table(doc, rows)
            doc.add_paragraph()
            continue

        # 标题
        m = re.match(r"^(#{1,6})\s+(.*)$", line)
        if m:
            level = len(m.group(1))
            text = m.group(2).strip()
            if level == 1 and not first_heading_done:
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                run = p.add_run(text)
                set_run_font(run, size=22, bold=True, color=ACCENT)
                p.paragraph_format.space_after = Pt(10)
                first_heading_done = True
            else:
                style = "Heading 1" if level <= 2 else ("Heading 2" if level == 3 else "Heading 3")
                h = doc.add_paragraph(style=style)
                add_inline(h, text, size=None)  # 字号由样式决定
                for run in h.runs:
                    run.bold = True
                    run.font.color.rgb = ACCENT
                    run.font.name = BODY_FONT_EN
                    rpr = run._element.get_or_add_rPr()
                    rfonts = rpr.find(qn("w:rFonts"))
                    if rfonts is None:
                        rfonts = OxmlElement("w:rFonts")
                        rpr.append(rfonts)
                    rfonts.set(qn("w:eastAsia"), BODY_FONT_CN)
            i += 1
            continue

        # 无序列表
        m = re.match(r"^\s*[-*+]\s+(.*)$", line)
        if m:
            p = doc.add_paragraph(style="List Bullet")
            add_inline(p, m.group(1))
            p.paragraph_format.space_after = Pt(2)
            i += 1
            continue

        # 有序列表（保留原始序号，避免跨列表编号串行）
        m = re.match(r"^\s*(\d+)[.)]\s+(.*)$", line)
        if m:
            p = doc.add_paragraph()
            p.paragraph_format.left_indent = Cm(0.75)
            p.paragraph_format.first_line_indent = Cm(-0.55)
            p.paragraph_format.space_after = Pt(2)
            run = p.add_run(f"{m.group(1)}. ")
            set_run_font(run, bold=True)
            add_inline(p, m.group(2))
            i += 1
            continue

        # 引用
        m = re.match(r"^\s*>\s?(.*)$", line)
        if m:
            p = doc.add_paragraph()
            p.paragraph_format.left_indent = Cm(0.6)
            add_inline(p, m.group(1))
            for run in p.runs:
                run.font.color.rgb = RGBColor(0x55, 0x55, 0x55)
            i += 1
            continue

        # 普通段落
        p = doc.add_paragraph()
        add_inline(p, line.strip())
        i += 1

    doc.save(docx_path)
    return doc


def main():
    root = Path(__file__).resolve().parent.parent
    md = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "docs" / "野火邻信用户使用手册.md"
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else md.with_suffix(".docx")
    title = ""
    for line in md.read_text(encoding="utf-8").splitlines():
        if line.startswith("# "):
            title = line[2:].strip()
            break
    title = title or md.stem
    doc = convert(md, out, title)
    print(f"生成：{out}")
    print(f"段落数：{len(doc.paragraphs)}，表格数：{len(doc.tables)}")


if __name__ == "__main__":
    main()
