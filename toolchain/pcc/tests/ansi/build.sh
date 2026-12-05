#!/bin/bash
# Cross-build the ANSI gate programs (tests/ansi/*.c) with the ANSI pcc
# (bin/pcc) through the
# full pipeline cpp -> pcc -> aopt -> asm -> clink.  Results in
# tests/ansi/build/.   Usage: tests/ansi/build.sh [pcc-binary]
set -e
cd "$(dirname "$0")"
B=$(readlink -f ../../bin)
INC=$(readlink -f ../../include3)
PCC=${1:-$B/pcc}
CPP=${CPP:-$B/cpp}
mkdir -p build
cp -f ../../crts/build3/clib.lib build/
for src in *.c; do
  n=${src%.c}
  $CPP -Dkronos -DexcII -I$INC $src > build/$n.i 2> build/$n.cpperr
  q=""; [ $n = qdiv ] && q=-q    # qdiv tests ANSI division (pcc -q)
  $PCC $q build/$n.i > build/$n.a 2> build/$n.pccerr || true
  if grep -qiE "error" build/$n.pccerr; then echo "PCC ERROR in $n:"; head -5 build/$n.pccerr; exit 1; fi
  [ -s build/$n.pccerr ] && { echo "pcc warnings in $n:"; head -5 build/$n.pccerr; }
  python3 $B/aopt.py < build/$n.a > build/$n.at && mv build/$n.at build/$n.a
  # mtest hammers malloc/free/realloc: it needs more than the default heap
  h=""; [ $n = mtest ] && h="-h 4000"
  $B/asm build/$n.a $h -o build/$n.o 2> build/$n.asmerr
  if grep -qiE "error" build/$n.asmerr; then echo "ASM ERROR in $n:"; head -3 build/$n.asmerr; exit 1; fi
  ( cd build && $B/clink $n.o > /dev/null 2>&1 )
  [ -f build/$n.cod ] || { echo "LINK FAILED: $n"; exit 1; }
  echo "  $n.cod $(stat -c%s build/$n.cod)"
done
