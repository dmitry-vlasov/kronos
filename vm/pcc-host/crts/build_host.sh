#!/bin/bash
# Cross-build the C runtime (crts/*.c) to Kronos objects on the HOST,
# mirroring the on-target crts/make.@:
#   .o files     -> clib.lib (libr)
#   .cod modules -> clib.cod setjmp.cod cmath.cod matherr.cod (clink)
# Results land in crts/build/.  Deploying them (ktool/bin, disk images, the
# board) is a separate deliberate step -- rebuilt clib may need importers
# relinked; see vm/pcc-host/OPTIMIZATION.md.
set -e
set -o pipefail
cd "$(dirname "$0")"
B="$(cd ../bin && pwd)"
INC="$(cd ../include && pwd)"
mkdir -p build
cd build

for f in env c_run setjmp cmath matherr clib; do
  tr -d '\r' < ../$f.c > $f.c
  "$B/cpp" -Dkronos -DexcII -I.. -I"$INC" $f.c > $f.i 2> $f.cpperr
  # Tier-3: aopt peephole between pcc and asm (see ../OPTIMIZATION.md)
  "$B/pcc" $f.i 2> $f.pccerr | python3 "$B/aopt.py" > $f.a \
    || { echo "pcc FAILED on $f:"; cat $f.pccerr; exit 1; }
  if [ -s $f.pccerr ]; then echo "pcc warnings on $f:"; head -5 $f.pccerr; fi
  "$B/asm" $f.a -o $f.o 2> $f.asmerr || { echo "asm FAILED on $f:"; cat $f.asmerr; exit 1; }
  echo "  $f.o: $(stat -c%s $f.o) bytes"
done

# clib.cod itself links without the library (make.@: clink -o clib -l c_run env)
"$B/clink" -o clib -l clib c_run env > clink_clib.log 2>&1 || { cat clink_clib.log; exit 1; }
# the library, from the fresh objects (libr refuses to overwrite)
rm -f clib.lib
"$B/libr" clib.o c_run.o env.o setjmp.o cmath.o matherr.o -o clib > libr.log 2>&1 || { cat libr.log; exit 1; }
# remaining runtime modules, linked against the fresh lib (as make.@ does)
"$B/clink" setjmp                     > clink_setjmp.log 2>&1 || { cat clink_setjmp.log; exit 1; }
"$B/clink" -o cmath cmath clib c_run matherr > clink_cmath.log 2>&1 || { cat clink_cmath.log; exit 1; }
"$B/clink" -o matherr matherr c_run   > clink_matherr.log 2>&1 || { cat clink_matherr.log; exit 1; }

# NB: do NOT link c_run.cod / k_run.cod / env.cod here. The DEPLOYED
# c_run.cod and k_run.cod are MODULA modules (bridge/c_run.m, bridge/k_run.m,
# built by mx on the Excelsior side) -- the crts/c_run.c object only feeds
# clib.lib. Deploy = replace clib.cod alone; keep the ktool/bin runtime trio.

echo "== results =="
ls -l clib.cod clib.lib setjmp.cod cmath.cod matherr.cod
