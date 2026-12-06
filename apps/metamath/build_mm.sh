#!/bin/bash
# Cross-build the ORIGINAL Metamath sources (metamath-exe, C99-flavoured
# ANSI C, 46k lines) with the ANSI Kronos toolchain and run a proof
# verification in the VM.  This is the "first real ANSI program" gate
# (see ../../toolchain/pcc/ANSI-FRONTEND.md, section "Metamath on Kronos").
#
#   apps/metamath/build_mm.sh            # build + link + run in the VM
#   NORUN=1 apps/metamath/build_mm.sh    # build + link only
#
# Env: MMSRC (a metamath-exe checkout's src/, https://github.com/metamath/
# metamath-exe at 50179d3; default /home/dmitry/dev/metamath-exe/src), OUT
# (default apps/metamath/build), HEAPKB (asm -h for the main module, default
# 5900; the board build uses 24000).  The VM boots vmdrive.py's default disks
# (copies of excelsior/xd, the December world the bridge is keyed to).
# Expected VM output: "All proofs in the database were verified", and a clean
# exit (the old "Assertion failed: q>p&&q<alloct" was the pointer punning that
# kronos_pun.py now rewrites -- ANSI-FRONTEND.md, "Metamath, part 2").
set -e
cd "$(dirname "$0")"
PH=$(readlink -f ../../toolchain/pcc)
B=$PH/bin
INC=$PH/include3
MMSRC=${MMSRC:-/home/dmitry/dev/metamath-exe/src}
OUT=${OUT:-$(pwd)/build}
# 5900, not 6000: the VM has only 7.5 MB (Memory.h reserves 8 MB up for the
# IGD480 aperture), and since c_run imports Execute for system() the ceiling
# for this 491 KB program sits just under 6000 KB.  The board build uses
# HEAPKB=24000 on its 32 MB.
HEAPKB=${HEAPKB:-5900}
CLIBDIR=${CLIBDIR:-$PH/crts/build3}   # dir with clib.lib+clib.cod, e.g. an -DMTRACE build
MMCMDS=${MMCMDS:-read anatomy.mm;verify proof *;exit}  # ;-separated metamath commands
VMD=$PH/../../vm/int/tools/vmdrive.py
mkdir -p $OUT/run
# Kronos data model: char*/void* are byte addresses, other pointers word
# addresses.  Metamath puns pntrString (void*) slots as nmbrString** lvalues,
# which only works when all pointers share one representation.  kronos_pun.py
# rewrites the 110 sites through a value cast (identical semantics elsewhere);
# PUN=0 compiles the pristine sources (verifies, but frees x4 pointers at exit).
if [ "${PUN:-1}" != 0 ]; then
  rm -rf $OUT/src; python3 $(pwd)/kronos_pun.py $MMSRC $OUT/src | tail -1   # (cwd = this dir)
  SRC=$OUT/src
else
  SRC=$MMSRC
fi
cp -f $CLIBDIR/clib.lib $OUT/clib.lib
# link order = dependency order (a module must be linked before its importers)
MODS="mmvstr mmfatl mmdata mmword mmcmdl mminou mmpars mmunif mmveri mmpfas mmcmds mmwtex mmhlpa mmhlpb mmtest metamath"
warns=0
if [ -z "${NOBUILD:-}" ]; then   # NOBUILD=1: reuse $OUT/*.cod, just stage + run
for n in $MODS; do
  $B/cpp -Dkronos -DexcII -I$INC $SRC/$n.c > $OUT/$n.i 2> $OUT/$n.cpperr
  $B/pcc $OUT/$n.i > $OUT/$n.a 2> $OUT/$n.pccerr || true
  if grep -qiE "error" $OUT/$n.pccerr; then echo "PCC ERROR in $n:"; head -5 $OUT/$n.pccerr; exit 1; fi
  w=$(grep -c . $OUT/$n.pccerr || true); warns=$((warns+w))
  [ -z "${NOAOPT:-}" ] && python3 $B/aopt.py < $OUT/$n.a > $OUT/$n.at && mv $OUT/$n.at $OUT/$n.a
  h=""; [ $n = metamath ] && h="-h $HEAPKB"
  $B/asm $OUT/$n.a $h -o $OUT/$n.o 2> $OUT/$n.asmerr
  if grep -qiE "error" $OUT/$n.asmerr; then echo "ASM ERROR in $n:"; head -3 $OUT/$n.asmerr; exit 1; fi
  echo "  $n.o ($w warnings)"
done
( cd $OUT && rm -f *.cod && $B/clink $(for n in $MODS; do echo -n "$n.o "; done) > clink.log 2>&1 )
grep -iE 'error|unres' $OUT/clink.log && { echo "LINK ERRORS"; exit 1; }
echo "compiled 16/16 ($warns warnings), linked $(ls $OUT/*.cod | wc -l) .cod, $(cat $OUT/*.cod | wc -c) bytes"
fi
[ -n "${NORUN:-}" ] && exit 0
cp -f $OUT/*.cod $OUT/run/
rm -f $OUT/run/*.mm $OUT/run/*.cmd
cp -f $MMSRC/../tests/anatomy.mm $OUT/run/
# only the databases named in the command (the OS cannot resolve names past ~64 dir entries)
for w in $(echo "$MMCMDS ${MMRAW:-}" | grep -o -E '[A-Za-z0-9_-]+\.mm'); do cp -f $MMSRC/../tests/$w $OUT/run/ 2>/dev/null || true; done
[ -f $OUT/run/demo0-includer.mm ] && cp -f $MMSRC/../tests/demo0-includee.mm $OUT/run/
[ -n "${MMEXTRA:-}" ] && cp -f $MMEXTRA $OUT/run/
# the volume is built AFTER every database is staged (it used to be built before, so
# MMEXTRA and the databases named in MMCMDS never reached it)
python3 $PH/tests/ansi/mkvol.py --clib $CLIBDIR --extra $OUT/run --out $OUT/mm.dsk --size-mb 12 > /dev/null
args=$(echo "$MMCMDS" | tr ';' '\n' | sed 's/.*/"&"/' | tr '\n' ' ')
[ -n "${MMRAW:-}" ] && args="$MMRAW"   # MMRAW: verbatim argument text instead of MMCMDS
XD2=$OUT/mm.dsk CMDS="cd /usr1/t;metamath $args" WAIT=${WAIT:-300} LOG=$OUT/vm.log \
  python3 $VMD 2>&1 | grep -E 'verified|Assertion|TRAP|error' || true
