#!/bin/bash
# mkslice.sh IN.mm OUT.mm -- make a set-*.mm slice loadable by the original
# Metamath on Kronos: drop the include markers
#     $( Begin $[ set-main.mm $] $)   $( End $[ ... $] $)   $( Skip $[ ... $] $)
# that the truncated set.mm slices carry (Metamath resolves the named file
# and fails: "set-pred.mm not found"; kmm ignored comments, so it never cared).
# Only whole marker lines go; `$[ ... $]` inside ordinary comments stays.
# The OneChipBook runs used set-3000f.mm and set-100000f.mm with exactly
# these lines stripped (ANSI-FRONTEND.md, "Metamath on the OneChipBook").
# The slices themselves (set.mm cut after N statements) are not in the repo.
#   tests/ansi/mm/mkslice.sh set-100000.mm set-100000f.mm
set -e
[ $# = 2 ] || { echo "usage: $0 IN.mm OUT.mm"; exit 1; }
grep -vE '^[[:space:]]*\$\([[:space:]]+(Begin|End|Skip)[[:space:]]+\$\[[^$]*\$\][[:space:]]+\$\)[[:space:]]*$' "$1" > "$2" || true
echo "$2: $(( $(wc -l < "$1") - $(wc -l < "$2") )) marker lines dropped, $(wc -c < "$2") bytes"
