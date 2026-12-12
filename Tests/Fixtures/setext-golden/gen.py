#!/usr/bin/env python3
"""Generator for the Setext differential fixtures (setext-golden.json = v1, setext-golden-v2.json = v2).

FIXED SEEDS: v1 404002, v2 404003 (random.Random(seed)); each fixture header repeats its seed and alphabet.
Oracle: markdown-it-py in CommonMark mode, run once offline (version in the header).
A document's oracle result is the list of [startLine0, level] of Setext headings
(heading_open tokens whose markup is "=" or "-"; start = token.map[0]).

Gate (asymmetric, both fixtures): FALSE POSITIVES (a scanner start or level the oracle lacks) must be 0;
MISSES (oracle has a start, scanner none) are allowed and counted by category; where the oracle has no Setext
heading, fold regions must equal the golden taken from origin/main (85f042dd) exactly.

Usage:
  python3 gen.py generate OUT.json [v1|v2]    documents + oracle (needs markdown-it-py; default v1)
  python3 gen.py merge OUT.json CAPTURE.json  add the "main" golden (regions per line and allRegions from origin/main)
  python3 gen.py classify DUMP.json           group the Swift test's SETEXT_GOLDEN_DUMP output by category
"""
import json, random, re, sys

VERSIONS = {
    "v1": {"seed": 404002, "count": 3000},
    "v2": {"seed": 404003, "count": 3000},
}
KINDS_V1 = ["# H1", "## H2", "---", "***", "___", "===", "", "text", "    code",
            "- item", "1) item", "```", "---\t", "***\t", "===\t", "text", "text", ""]
KINDS_V2 = KINDS_V1 + [
    "+ item", "* item", "10. item", "  - nested", "    - deeper", "  continuation", "  text", "  ---", "  ===",
    "> quote", "> ---", ">", "lazy text", "> > nested quote",
    "[foo]: /url", "[bar]: /u 'title'", "[baz]:",
    "<div>", "</div>", "<!-- x -->", "<span>x</span>",
    "~~~", "````", "  ```", "  ~~~", "  ```js", "# H1 #",
    "text", "text", "---", "===", "",
]
INDENTABLE = {"text", "---", "***", "___", "===", "- item", "> quote", "[foo]: /url", "<div>", "```", "# H1", "## H2"}

CONTAINER_LINE = re.compile(r"^ {0,3}(>|[-+*](\s|$)|\d{1,9}[.)](\s|$))")
REF_LINE = re.compile(r"^ {0,3}\[[^\]]+\]:")
HTML_LINE = re.compile(r"^ {0,3}<")


def documents(version):
    cfg = VERSIONS[version]
    rng = random.Random(cfg["seed"])
    seen, docs = set(), []
    while len(docs) < cfg["count"]:
        n = rng.randint(6, 10)
        lines = []
        for _ in range(n):
            if version == "v1":
                lines.append(rng.choice(KINDS_V1))
            else:
                k = rng.choice(KINDS_V2)
                if k in INDENTABLE and rng.random() < 0.25:
                    k = " " * rng.randint(1, 3) + k
                lines.append(k)
        text = "\n".join(lines) + "\n"
        if text not in seen:
            seen.add(text)
            docs.append(text)
    return docs


def oracle(md, text):
    out = []
    for t in md.parse(text):
        if t.type == "heading_open" and t.markup in ("=", "-"):
            out.append([t.map[0], 1 if t.markup == "=" else 2])
    return sorted(out)


def has_container_at_or_above(text, line):
    return any(CONTAINER_LINE.match(l) for l in text.split("\n")[: line + 1])


def category(text, line):
    """Kind of the Setext text line plus its context, for the miss/false-positive report."""
    lines = text.split("\n")
    l = lines[line] if line < len(lines) else ""
    if REF_LINE.match(l):
        kind = "link-ref line"
    elif HTML_LINE.match(l):
        kind = "html line"
    elif CONTAINER_LINE.match(l):
        kind = "list/quote item line"
    elif l.startswith("  ") or l.startswith("\t"):
        kind = "indented text"
    else:
        kind = "plain text"
    ctx = "inside list/quote context" if has_container_at_or_above(text, line) else "top level"
    fence = any(x.lstrip(" ").startswith(("```", "~~~")) for x in lines[:line])
    if fence:
        ctx += " (a fence line above)"
    return kind + ", " + ctx


def classify(dump_path):
    d = json.load(open(dump_path))
    print("docs", d["docs"], "false-positives", len(d["fp"]), "misses", len(d["misses"]), "region-mismatches", len(d["regions"]))
    for name in ("fp", "misses"):
        groups = {}
        for m in d[name]:
            exp = {tuple(x) for x in m["expected"]}
            act = {tuple(x) for x in m["actual"]}
            lines = sorted({l for l, _ in (exp - act)} if name == "misses" else {l for l, _ in (act - exp)})
            cats = {category(m["text"], l) for l in lines}
            for c in cats:
                groups.setdefault(c, []).append(m)
        print(name.upper(), "by category (a doc can appear in several):")
        for c in sorted(groups, key=lambda k: -len(groups[k])):
            print("  %5d  %s" % (len(groups[c]), c))
            for m in groups[c][:2]:
                print("         doc", m["doc"], repr(m["text"]), "expected", m["expected"], "actual", m["actual"])
    for m in d["regions"][:5]:
        print("REGION doc", m["doc"], repr(m["text"]), "expected", m["expectedAll"], "actual", m["actualAll"])


def main():
    cmd = sys.argv[1]
    if cmd == "generate":
        import importlib.metadata as im
        from markdown_it import MarkdownIt
        version = sys.argv[3] if len(sys.argv) > 3 else "v1"
        md = MarkdownIt("commonmark")
        docs = documents(version)
        fx = {"header": {"version": version, "seed": VERSIONS[version]["seed"],
                         "oracle": "markdown-it-py " + im.version("markdown-it-py") + " (commonmark preset)",
                         "count": len(docs), "generator": "gen.py",
                         "mainGolden": "fold regions per line and allRegions from origin/main 85f042dd"},
              "docs": [{"text": d, "setext": oracle(md, d)} for d in docs]}
        json.dump(fx, open(sys.argv[2], "w"), indent=0)
    elif cmd == "merge":
        fx = json.load(open(sys.argv[2]))
        cap = json.load(open(sys.argv[3]))
        assert len(cap) == len(fx["docs"])
        for d, c in zip(fx["docs"], cap):
            d["main"] = c
        json.dump(fx, open(sys.argv[2], "w"), indent=0)
    elif cmd == "classify":
        classify(sys.argv[2])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
