#!/usr/bin/env python3
"""Generator for the Setext differential fixture (setext-golden.json).

FIXED SEED: 404002 (random.Random(SEED)); the fixture header repeats it.
Oracle: markdown-it-py in CommonMark mode, run once offline (version in the header).
A document's oracle result is the list of [startLine0, level] of Setext headings
(heading_open tokens whose markup is "=" or "-"; start = token.map[0]).

Usage:
  python3 gen.py generate OUT.json          documents + oracle (needs markdown-it-py)
  python3 gen.py classify DUMP.json         group the Swift test's SETEXT_GOLDEN_DUMP mismatches by cause
  python3 gen.py merge OUT.json CAPTURE.json  add the "main" golden (fold regions computed by
                                            origin/main 85f042dd, Folding.swift identical to 2a7416b8)
"""
import json, random, sys

SEED = 404002
COUNT = 3000
KINDS = ["# H1", "## H2", "---", "***", "___", "===", "", "text", "    code",
         "- item", "1) item", "```", "---\t", "***\t", "===\t", "text", "text", ""]


import re
CONTAINER_LINE = re.compile(r"^ {0,3}(>|[-+*](\s|$)|\d{1,9}[.)](\s|$))")


def has_container_at_or_above(text, line):
    """True when a list item or quote line sits at or above `line` (the mismatching line follows one)."""
    return any(CONTAINER_LINE.match(l) for l in text.split("\n")[: line + 1])


def classify(dump_path):
    """Group the mismatches the Swift test dumped (SETEXT_GOLDEN_DUMP) by cause.
    container: a list item or quote line is at or above the mismatching line (Owlink's folding does not model containers).
    other: everything else. Kinds: missing (oracle has a start, scanner none), extra (scanner start the oracle lacks),
    level (same line, different level), regions (fold regions differ from main where the oracle has no Setext)."""
    d = json.load(open(dump_path))
    groups = {}
    for m in d["starts"]:
        exp = {tuple(x) for x in m["expected"]}
        act = {tuple(x) for x in m["actual"]}
        el = {l: v for l, v in exp}
        al = {l: v for l, v in act}
        lines = sorted(set(el) | set(al))
        bad = [l for l in lines if el.get(l) != al.get(l)]
        kinds = set()
        for l in bad:
            kinds.add("level" if (l in el and l in al) else ("missing" if l in el else "extra"))
        cont = any(has_container_at_or_above(m["text"], l) for l in bad)
        key = ("container" if cont else "other", "+".join(sorted(kinds)))
        groups.setdefault(key, []).append(m)
    for m in d["regions"]:
        cont = any(CONTAINER_LINE.match(l) for l in m["text"].split("\n"))
        groups.setdefault(("container" if cont else "other", "regions"), []).append(m)
    print("docs", d["docs"], "start-mismatches", len(d["starts"]), "region-mismatches", len(d["regions"]))
    for key in sorted(groups):
        g = groups[key]
        print("GROUP", key, "count", len(g))
        for m in g[:3]:
            print("  doc", m["doc"], repr(m["text"]), "expected", m.get("expected", m.get("expectedAll")), "actual", m.get("actual", m.get("actualAll")))


def documents():
    rng = random.Random(SEED)
    seen, docs = set(), []
    while len(docs) < COUNT:
        n = rng.randint(6, 10)
        text = "\n".join(rng.choice(KINDS) for _ in range(n)) + "\n"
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


def main():
    cmd = sys.argv[1]
    if cmd == "generate":
        import importlib.metadata as im
        from markdown_it import MarkdownIt
        md = MarkdownIt("commonmark")
        docs = documents()
        fx = {"header": {"seed": SEED, "oracle": "markdown-it-py " + im.version("markdown-it-py") + " (commonmark preset)",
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
