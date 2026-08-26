#!/bin/bash
# Cross-build the OPTIMIZED native Kronos C toolchain (the /c2 world).
#
# Produces .cod modules with the campaign codegen (E-stack ABI, all mx
# adoptions) AND the aopt pass in the pipeline, from the rt2/ source set:
#   p_cgram/p_common/p_order/p_pftn/p_scan/p_trees  = pristine (July-proven)
#   p_code/p_local2/p_match/p_reader                = campaign (dopcc/)
#   a_asm1 = rt/a_asm1 (July native patches) + campaign delta (quot,
#            E-stack _main); a_asm/a_asm2/lnk/cpp/cpy = July set
#   aopt.c = the K&R port of bin/aopt.py (corpus-gated byte-identical)
#   mfile1.h = pristine + native-sized tables (SYMTSZ 6000 &c)
#
# The legacy toolchain (ktool/bin, board /usr1/c) is NOT touched: the new
# world lives alongside it.  aopt runs with DEFAULT flags for every
# toolchain module -- never -w (multi-module programs; R11 is single-
# program only).
set -e
# FROZEN 2026-08-26: dopcc/ has become the ANSI front end (cparse.c,
# prototypes, a wider struct symtab) -- rt2's pristine p_cgram/p_pftn/... can
# no longer be mixed with it.  The /c2 world stays as built; the live
# toolchain is rt3/ (build_native3.sh).  Set RT2_FORCE=1 to run anyway.
if [ -z "$RT2_FORCE" ]; then
  echo "rt2/build_native2.sh is frozen: dopcc/ is now the ANSI compiler; use rt3/build_native3.sh (RT2_FORCE=1 overrides)"; exit 1
fi
cd "$(dirname "$0")"
RT2=$(pwd)
B=$(readlink -f ../bin)
INC=$(readlink -f ../include)
DOASM=$(readlink -f ../doasm)
PR=$(readlink -f ../../../excelsior/src/users/misc/pcc)
mkdir -p build
cp -f ../crts/build/clib.lib build/   # clink resolves clib imports from cwd

# the four campaign files track the host tree VERBATIM -- refresh on every
# build (p_pftn/p_trees do NOT: they carry rt2-only native-port patches)
for f in code local2 match reader; do
  cp -f ../dopcc/$f.c p_$f.c
done
# the untouched modules regenerate from PRISTINE (CR-stripped)
for f in cgram common order scan; do
  tr -d '\r' < $PR/dopcc/$f.c > p_$f.c
done
tr -d '\r' < $PR/docpp/cpy.c > cpy.c
# the assembler builds from the host doasm sources VERBATIM.  (July's
# putli LIW-for-negatives patch is deliberately GONE: today's host asm
# short-encodes negative constants, so the pristine putli matches it --
# the closure gate proves encoding equality empirically.)
for f in asm asm1 asm2; do
  cp -f ../doasm/$f.c a_$f.c
done

cc1() {  # cc1 <base> <cpp flags...>
  local f=$1; shift
  cp $f.c build/$f.c
  ( cd build && \
    $B/cpp "$@" $f.c > $f.i 2> $f.cpperr && \
    $B/pcc $f.i > $f.a 2> $f.pccerr || true )
  if grep -qiE "error" build/$f.pccerr; then
    echo "PCC ERROR in $f:"; head -3 build/$f.pccerr; exit 1
  fi
  python3 $B/aopt.py < build/$f.a > build/$f.at && mv build/$f.at build/$f.a
  ( cd build && $B/asm $f.a -o $f.o 2> $f.asmerr )
  if grep -qiE "error" build/$f.asmerr; then
    echo "ASM ERROR in $f:"; head -3 build/$f.asmerr; exit 1
  fi
  echo "  $f.o"
}

echo "=== cpp (2 modules) ==="
for f in cpp cpy; do
  cc1 $f -Dkronos -DexcII -I$PR/docpp -I$INC
done
( cd build && $B/clink cpp.o cpy.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== pcc (10 modules; rt2 mfile1.h first in the include path) ==="
for f in p_cgram p_code p_common p_local2 p_match p_order p_pftn p_reader p_scan p_trees; do
  cc1 $f -DKRONOS2 -DBUG4 -Dkronos -DexcII -I$RT2 -I$PR/dopcc -I$INC
done
( cd build && $B/clink p_cgram.o p_code.o p_common.o p_local2.o p_match.o p_order.o p_pftn.o p_reader.o p_scan.o p_trees.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== asm (3 modules; doasm headers carry QUOT) ==="
for f in a_asm a_asm1 a_asm2; do
  cc1 $f -Dkronos -DexcII -I$DOASM -I$INC
done
( cd build && $B/clink a_asm.o a_asm1.o a_asm2.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== lnk ==="
cc1 lnk -Dkronos -DexcII -I$DOASM -I$INC
( cd build && $B/clink lnk.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== aopt ==="
cc1 aopt -Dkronos -DexcII -I$INC
( cd build && $B/clink aopt.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== results ==="
ls -la build/*.cod | awk '{print $NF, $5}'
