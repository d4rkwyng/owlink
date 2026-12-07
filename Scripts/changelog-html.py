#!/usr/bin/env python3
"""Scripts/changelog-html.py: renders one CHANGELOG section (markdown, stdin)
as the small HTML Sparkle shows in the update dialog (stdout). Handles what
CHANGELOG.md uses: ### headings, - bullets, paragraphs, **bold**, *italic*,
`code` and [text](https://link). Every character from the input is HTML-escaped
first, so the output can sit in a CDATA section of the signed appcast (no
"]]>" can occur: ">" is always &gt;). Exit 1 on empty input.
"""
import html, re, sys

def inline(text):
    t = html.escape(text, quote=True)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", t)
    t = re.sub(r"(?<![*\w])\*([^*\s][^*]*)\*(?![*\w])", r"<em>\1</em>", t)
    t = re.sub(r"\[([^\]]+)\]\((https://[^)\s]+)\)", r'<a href="\2">\1</a>', t)
    return t

out, in_list, para = [], False, []
def flush_para():
    global para
    if para:
        out.append("<p>" + inline(" ".join(para)) + "</p>")
        para = []
def close_list():
    global in_list
    if in_list:
        out.append("</ul>")
        in_list = False

for raw in sys.stdin.read().splitlines():
    line = raw.rstrip()
    m = re.match(r"^(#{1,6})\s+(.*)$", line)
    if m:
        flush_para(); close_list()
        level = min(len(m.group(1)) + 1, 6)
        out.append(f"<h{level}>{inline(m.group(2))}</h{level}>")
    elif re.match(r"^\s*[-*]\s+", line):
        flush_para()
        if not in_list:
            out.append("<ul>"); in_list = True
        out.append("<li>" + inline(re.sub(r"^\s*[-*]\s+", "", line)) + "</li>")
    elif not line.strip():
        flush_para(); close_list()
    elif in_list and line.startswith("  "):
        out[-1] = out[-1][:-5] + " " + inline(line.strip()) + "</li>"
    else:
        close_list(); para.append(line.strip())
flush_para(); close_list()
if not out:
    print("changelog-html: empty input", file=sys.stderr); sys.exit(1)
print("\n".join(out))
