#!/bin/bash
# Cross-build the ANSI native Kronos C toolchain (the /c3 world) with the
# ANSI front end itself (bin/pcc + bin/cpp, the ANSI front end):
#   cpp     = docpp/cpp.c (ansi: #elif #error #pragma # ## __STDC__) + pristine cpy.c
#   p_code  = dopcc/* with cparse.c (recursive descent) instead of cgram.c
#   a_asm   = doasm/* verbatim
#   lnk     = rt2/lnk.c (July def_time fix), aopt = rt2/aopt.c
# The toolchain sources are K&R and build against the K&R headers
# (include/); user programs on the volume use include3/ (ANSI).
set -e
cd "$(dirname "$0")"
RT3=$(pwd)
PH=$(readlink -f ..)
B=$PH/bin
PCC=${PCC:-$B/pcc}
CPP=${CPP:-$B/cpp}
INC=$PH/include
PR=$(readlink -f ../../../excelsior/src/users/misc/pcc)
mkdir -p build
cp -f $PH/crts/build3/clib.lib build/

# source set: refreshed from the host tree on every build
for f in cparse code common local2 match order pftn reader scan trees; do
  cp -f $PH/dopcc/$f.c p_$f.c
done
for h in mfile1.h mfile2.h manifest.h macdefs.h mac2defs.h; do cp -f $PH/dopcc/$h .; done
cp -f $PH/docpp/cpp.c cpp.c
tr -d '\r' < $PR/docpp/cpy.c > cpy.c
cp -f $PR/docpp/yylex.h .
for f in asm asm1 asm2; do cp -f $PH/doasm/$f.c a_$f.c; done
for h in asm.h instr.h mkinstr.h; do cp -f $PH/doasm/$h .; done
cp -f $PH/doasm/asm.h Asm.h   # the sources say #include "Asm.h"
cp -f $PH/rt2/lnk.c lnk.c
cp -f $PH/rt2/aopt.c aopt.c

cc1() {  # cc1 <base> <cpp flags...>
  local f=$1; shift
  cp $f.c build/$f.c
  ( cd build && \
    $CPP "$@" $f.c > $f.i 2> $f.cpperr && \
    $PCC $f.i > $f.a 2> $f.pccerr || true )
  if grep -qiE "error" build/$f.pccerr; then
    echo "PCC ERROR in $f:"; head -3 build/$f.pccerr; exit 1
  fi
  if [ -z "$NOAOPT" ]; then python3 $B/aopt.py < build/$f.a > build/$f.at && mv build/$f.at build/$f.a; fi
  ( cd build && $B/asm $f.a -o $f.o 2> $f.asmerr )
  if grep -qiE "error" build/$f.asmerr; then
    echo "ASM ERROR in $f:"; head -3 build/$f.asmerr; exit 1
  fi
  echo "  $f.o"
}

echo "=== cpp (2 modules) ==="
for f in cpp cpy; do cc1 $f -Dkronos -DexcII -I$RT3 -I$INC; done
( cd build && $B/clink cpp.o cpy.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== pcc (10 modules) ==="
for f in p_cparse p_code p_common p_local2 p_match p_order p_pftn p_reader p_scan p_trees; do
  cc1 $f -DKRONOS2 -DBUG4 -Dkronos -DexcII -I$RT3 -I$INC
done
( cd build && $B/clink p_cparse.o p_code.o p_common.o p_local2.o p_match.o p_order.o p_pftn.o p_reader.o p_scan.o p_trees.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== asm (3 modules) ==="
for f in a_asm a_asm1 a_asm2; do cc1 $f -Dkronos -DexcII -I$RT3 -I$INC; done
( cd build && $B/clink a_asm.o a_asm1.o a_asm2.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== lnk ==="
cc1 lnk -Dkronos -DexcII -I$RT3 -I$INC
( cd build && $B/clink lnk.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== aopt ==="
cc1 aopt -Dkronos -DexcII -I$INC
( cd build && $B/clink aopt.o 2>&1 | grep -iE "error|unresolv" || true )

echo "=== results ==="
ls -la build/*.cod | awk '{print $NF, $5}'
