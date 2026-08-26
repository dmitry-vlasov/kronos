#!/usr/bin/env python3
"""corpus_gate.sh helper: normalize a .a file so that the two deliberate
ANSI-front-end deviations on K&R code compare equal:
  - `name$N' decorations of clashing block-scope statics -> `name'
  - the `(c = c & 255, &c)' sequence emitted before &c of a char scalar:
        llw N / li 255 / and / slw N   (exactly, in a row) -> dropped
"""
import re, sys
lines = open(sys.argv[1], encoding="latin1").read().split("\n")
out = []
i = 0
while i < len(lines):
    if (i + 3 < len(lines) and re.match(r"^\s*llw\s+(\d+)\s*$", lines[i])
            and re.match(r"^\s*li\s+255\s*$", lines[i+1])
            and re.match(r"^\s*and\s*$", lines[i+2])
            and re.match(r"^\s*slw\s+(\d+)\s*$", lines[i+3])
            and re.match(r"^\s*llw\s+(\d+)\s*$", lines[i]).group(1) == re.match(r"^\s*slw\s+(\d+)\s*$", lines[i+3]).group(1)):
        i += 4
        continue
    out.append(re.sub(r"\$[0-9]+\b", "", lines[i]))
    i += 1
sys.stdout.write("\n".join(out))
