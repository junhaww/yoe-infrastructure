#!/usr/bin/env python3
"""docs/REPORT.md -> docs/REPORT.pdf
mermaid 블록은 PNG 로 그려 docs/img/ 에 두고, 그 그림을 참조하는 Markdown 으로 바꾼 뒤 pandoc(HTML) + WeasyPrint 로 PDF 를 만든다.
필요: pandoc, weasyprint, mermaid-cli(mmdc). 사용법: python3 tools/build_report.py [mmdc 경로]
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
MMDC = sys.argv[1] if len(sys.argv) > 1 else "mmdc"

CSS = """
@page { size: A4; margin: 18mm 16mm 18mm 16mm;
        @bottom-center { content: counter(page); font-size: 9pt; color: #667085; } }
body { font-family: "Noto Sans CJK KR", sans-serif; font-size: 10.5pt; line-height: 1.55; color: #1c2430; }
h1 { font-size: 19pt; border-bottom: 2px solid #1f5fbf; padding-bottom: 4px; }
h2 { font-size: 15pt; color: #1f5fbf; margin-top: 22px; page-break-after: avoid; }
h3 { font-size: 12pt; margin-top: 14px; page-break-after: avoid; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; font-size: 9pt; page-break-inside: avoid; }
th, td { border: 1px solid #d0d5dd; padding: 4px 6px; vertical-align: top; }
th { background: #eef3fb; }
code { font-family: "Noto Sans Mono CJK KR", monospace; font-size: 8.8pt; background: #f4f6f8; padding: 0 2px; }
pre { background: #f4f6f8; padding: 8px; font-size: 8.5pt; white-space: pre-wrap; page-break-inside: avoid; }
img { max-width: 100%; display: block; margin: 6px auto; }
blockquote { color: #475467; border-left: 3px solid #d0d5dd; margin: 6px 0; padding-left: 10px; }
"""


def main() -> None:
    md = (DOCS / "REPORT.md").read_text(encoding="utf-8")
    cfg = Path(tempfile.gettempdir()) / "puppeteer.json"
    cfg.write_text('{"args":["--no-sandbox"]}')
    n = 0

    def render(m):
        nonlocal n
        n += 1
        src = Path(tempfile.gettempdir()) / f"flow-{n}.mmd"
        src.write_text(m.group(1), encoding="utf-8")
        out = DOCS / "img" / f"flow-{n}.png"
        subprocess.run([MMDC, "-p", str(cfg), "-i", str(src), "-o", str(out), "-s", "2", "-b", "white"],
                       check=True, capture_output=True)
        return f"![]({out.relative_to(DOCS).as_posix()})"

    md = re.sub(r"```mermaid\n(.*?)```", render, md, flags=re.S)
    tmp_md = DOCS / "_report_build.md"
    tmp_md.write_text(md, encoding="utf-8")
    css = DOCS / "_report.css"
    css.write_text(CSS, encoding="utf-8")
    html = DOCS / "_report.html"
    subprocess.run(["pandoc", str(tmp_md), "-f", "gfm", "-t", "html5", "-s", "--metadata", "title=YoE 최종 보고서",
                    "-c", css.name, "-o", str(html)], check=True, cwd=DOCS)
    from weasyprint import HTML
    HTML(filename=str(html), base_url=str(DOCS)).write_pdf(str(DOCS / "REPORT.pdf"))
    for p in (tmp_md, css, html):
        p.unlink()
    print("docs/REPORT.pdf", n, "diagrams")


if __name__ == "__main__":
    main()
