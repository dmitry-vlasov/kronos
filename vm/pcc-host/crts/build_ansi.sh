#!/bin/bash
# Cross-build the ANSI-world C runtime: crts/*.c + ansi.c (via -DANSICLIB)
# with the ANSI front end (bin/pcc.new during development, bin/pcc once
# promoted), the ANSI headers (include3/) and aopt.  Results in
# crts/build3/ -- the /c3 world's clib.cod, clib.lib, setjmp/cmath/matherr.
# The K&R world's crts/build/ is not touched.
set -e
set -o pipefail
cd "$(dirname "$0")"
B="$(cd ../bin && pwd)"
INC="$(cd ../include && pwd)"   # the 1988 sources are K&R: their own headers
PCC=${PCC:-$B/pcc}
CPP=${CPP:-$B/cpp}
SRC=$(pwd)
BUILD=${BUILD:-build3}   # output dir (may be out of tree); DEFS: extra cpp flags (e.g. -DMTRACE)
mkdir -p $BUILD
cd $BUILD
for f in env c_run setjmp cmath matherr clib; do
  tr -d '\r' < $SRC/$f.c > $f.c
  "$CPP" -Dkronos -DexcII -DANSICLIB ${DEFS:-} -I$SRC -I"$INC" $f.c > $f.i 2> $f.cpperr
  "$PCC" $f.i 2> $f.pccerr | python3 "$B/aopt.py" > $f.a \
    || { echo "pcc FAILED on $f:"; cat $f.pccerr; exit 1; }
  if grep -qi error $f.pccerr; then echo "pcc errors on $f:"; head -8 $f.pccerr; exit 1; fi
  if [ -s $f.pccerr ]; then echo "pcc warnings on $f:"; head -5 $f.pccerr; fi
  "$B/asm" $f.a -o $f.o 2> $f.asmerr || { echo "asm FAILED on $f:"; cat $f.asmerr; exit 1; }
  echo "  $f.o: $(stat -c%s $f.o) bytes"
done
"$B/clink" -o clib -l clib c_run env > clink_clib.log 2>&1 || { cat clink_clib.log; exit 1; }
rm -f clib.lib
"$B/libr" clib.o c_run.o env.o setjmp.o cmath.o matherr.o -o clib > libr.log 2>&1 || { cat libr.log; exit 1; }
"$B/clink" setjmp                     > clink_setjmp.log 2>&1 || { cat clink_setjmp.log; exit 1; }
"$B/clink" -o cmath cmath clib c_run matherr > clink_cmath.log 2>&1 || { cat clink_cmath.log; exit 1; }
"$B/clink" -o matherr matherr c_run   > clink_matherr.log 2>&1 || { cat clink_matherr.log; exit 1; }
# the ANSI world's bridge (real unlink/rename; built with native mx, see bridge/bin)
cp -f "$SRC"/../bridge/bin/c_run.cod "$SRC"/../bridge/bin/k_run.cod .
echo "== results =="
ls -l clib.cod clib.lib setjmp.cod cmath.cod matherr.cod
