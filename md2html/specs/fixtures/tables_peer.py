#!/usr/bin/env python3
"""Writes tables_peer.json: random documents with GFM tables and the HTML that markdown-it-py renders for them, the
golden of the differential scenario of tables.feature.

  pip install --target DIR --only-binary :all: --no-deps --require-hashes -r specs/fixtures/markdown-it-requirements.txt
  python3 -I specs/fixtures/tables_peer.py DIR specs/fixtures/tables_peer.json

DIR holds markdown-it-py and mdurl, its one dependency, the wheels whose sha256 the requirements give (pip checks
them). This program checks the version. CI does not run it: it reads the committed file, one document per line.

With raw HTML off, as md2html has it, markdown-it-py escapes a tag as text. It writes an alignment as
`style="text-align:X"` and md2html as `align="X"`, the attribute of the GFM spec; the golden has markdown-it-py's HTML
with that one rewrite. The documents keep to the GFM rules on which the two agree: the header row has a `|`, a
delimiter row is never a setext underline, and no row starts another block (markdown-it-py reads a table before a
list item, so a list item never starts with a header row).
"""
import json
import random
import sys

PINNED = "4.3.0"
SEED = 387
DOCUMENTS = 200
WORDS = ["a", "foo", "bar baz", "x1", "<b>", "&amp;", "a & b", '"q"', "*em*", "**strong**", "`code`", "`a|b`",
         "f\\|oo", "`\\|`", "[link](https://x.y)", "a\\\\b", "_u_", "1.5", "héllo", ""]
ALIGNS = ["---", ":--", "--:", ":-:", "-", ":-", "-:", "------"]
AFTER = ["", "\n", "\nafter\n", "> quoted\n", "# heading\n", "- item\n", "```\ncode\n```\n", "\n    indented\n", "***\n"]


def row(rng, cells, pipes):
    gap = rng.choice(["", " ", "  ", "\t"])
    text = (gap + "|" + gap).join(cells)
    lead, trail = pipes
    return " " * rng.randint(0, 3) + ("|" + gap if lead else "") + text + (gap + "|" if trail else "")


def pipes(rng, columns):
    lead, trail = rng.random() < 0.8, rng.random() < 0.8
    if columns == 1 and not (lead or trail):
        lead = True
    return lead, trail


def cell(rng):
    return " ".join(rng.choice(WORDS) for _ in range(rng.randint(1, 2))).strip() or "z"


def table(rng):
    columns = rng.randint(1, 5)
    lines = [row(rng, [cell(rng) for _ in range(columns)], pipes(rng, columns)),
             row(rng, [rng.choice(ALIGNS) for _ in range(columns)], pipes(rng, columns))]
    for _ in range(rng.randint(0, 6)):
        count = rng.randint(max(1, columns - 2), columns + 2)
        lines.append(row(rng, [cell(rng) for _ in range(count)], pipes(rng, count)))
    return "\n".join(lines) + "\n"


def document(rng):
    before = rng.choice(["", "", "text before\n", "two lines\nbefore\n", "para\n\n"])
    text = before + table(rng) + rng.choice(AFTER)
    container = rng.random()
    if container < 0.15:
        return "".join("> " + line + "\n" for line in text.splitlines())
    if container < 0.3:
        return "- item\n" + "".join(("  " + line if line else "") + "\n" for line in text.splitlines())
    return text


def main():
    sys.path.insert(0, sys.argv[1])
    import markdown_it
    from markdown_it import MarkdownIt

    assert markdown_it.__version__ == PINNED, markdown_it.__version__
    md = MarkdownIt("commonmark", {"html": False}).enable("table")
    rng = random.Random(SEED)
    cases = []
    for _ in range(DOCUMENTS):
        text = document(rng)
        html = md.render(text)
        for side in ("left", "center", "right"):
            html = html.replace(f' style="text-align:{side}"', f' align="{side}"')
        cases.append({"markdown": text, "html": html})
    lines = ",\n    ".join(json.dumps(case, ensure_ascii=False) for case in cases)
    head = json.dumps(f"tables_peer.py: markdown-it-py {PINNED}, seed {SEED}")
    with open(sys.argv[2], "w", encoding="utf-8") as out:
        out.write('{\n  "made_by": ' + head + ',\n  "documents": [\n    ' + lines + "\n  ]\n}\n")


main()
