#!/usr/bin/env python3
"""Render one stored value into a copy of a dotenv-style file.

    render.py SRC VAR VALUE OUT

Replaces the first `VAR=...` line (allowing `export` and leading whitespace)
with `VAR=<quoted value>`, or appends it when the variable is absent. Everything
else in the file is copied through byte-for-byte, so the app sees its own
comments and ordering.
"""
import re
import sys

# Values that need no quoting: no whitespace, no '#' (dotenv comment), no
# quotes, no backslash. Anything else is double-quoted with \\ and \" escaped.
BARE = re.compile(r"[A-Za-z0-9._:/@%+,=!~^-]+")


def quote(value: str) -> str:
    if BARE.fullmatch(value):
        return value
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main() -> int:
    if len(sys.argv) != 5:
        sys.stderr.write("usage: render.py SRC VAR VALUE OUT\n")
        return 2
    src, var, value, out = sys.argv[1:5]
    line_re = re.compile(
        r"^(?P<lead>[ \t]*(?:export[ \t]+)?" + re.escape(var) + r"[ \t]*=)(?P<rest>.*)$"
    )
    with open(src, "r", encoding="utf-8", errors="surrogateescape") as fh:
        lines = fh.read().splitlines(keepends=True)

    rendered = []
    replaced = False
    for line in lines:
        m = line_re.match(line)
        if m and not replaced:
            newline = "\n" if line.endswith("\n") else ""
            rendered.append(m.group("lead") + quote(value) + newline)
            replaced = True
        else:
            rendered.append(line)

    if not replaced:
        if rendered and not rendered[-1].endswith("\n"):
            rendered[-1] += "\n"
        rendered.append("%s=%s\n" % (var, quote(value)))

    with open(out, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write("".join(rendered))
    return 0


if __name__ == "__main__":
    sys.exit(main())
