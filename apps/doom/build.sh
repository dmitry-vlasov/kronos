#!/bin/bash
# DOOM for the Kronos: cross-build linuxdoom (src/, the port) with the ANSI
# pcc toolchain (toolchain/pcc) -> build/*.o -> build/*.cod.
#
#   ./build.sh            # compile what changed, link
#   ./build.sh clean      # from scratch
#   ONLY=r_draw ./build.sh   # compile one module (no link)
#
# pcc -q: signed / and % truncate (ANSI), DOOM assumes it.  kinc/ holds the
# few Unix headers DOOM includes.  HEAPKB = clib's arena for the main module
# (the zone is malloc'ed from it: -mb N, default 4).
set -e
cd "$(dirname "$0")"
PH=$(readlink -f ../../toolchain/pcc); B=$PH/bin; INC=$PH/include3
OUT=$(pwd)/build; HEAPKB=${HEAPKB:-5000}
[ "${1:-}" = clean ] && rm -rf $OUT
mkdir -p $OUT
cp -f $PH/crts/build3/clib.lib $OUT/clib.lib
MODS=$(cd src && ls *.c | sed 's/\.c$//')
[ -n "${ONLY:-}" ] && MODS=$ONLY
fail=0
for n in $MODS; do
  if [ -z "${ONLY:-}" ] && [ $OUT/$n.o -nt src/$n.c ] && [ $OUT/$n.o -nt $B/pcc ] && [ -z "$(find src kinc -name "*.h" -newer $OUT/$n.o)" ]; then continue; fi
  $B/cpp -Dkronos -DexcII -DNORMALUNIX -Ikinc -I$INC -Isrc src/$n.c > $OUT/$n.i 2> $OUT/$n.cpperr || true
  $B/pcc -q $OUT/$n.i > $OUT/$n.a 2> $OUT/$n.pccerr || true
  if grep -qiE "error" $OUT/$n.cpperr $OUT/$n.pccerr; then
    echo "ERROR in $n:"; grep -ihE "error" $OUT/$n.cpperr $OUT/$n.pccerr | head -5; fail=$((fail+1)); rm -f $OUT/$n.o; continue
  fi
  python3 $B/aopt.py < $OUT/$n.a > $OUT/$n.at && mv $OUT/$n.at $OUT/$n.a
  h=""; [ $n = i_main ] && h="-h $HEAPKB"
  $B/asm $OUT/$n.a $h -o $OUT/$n.o 2> $OUT/$n.asmerr || true
  if grep -qiE "error" $OUT/$n.asmerr || [ ! -f $OUT/$n.o ]; then echo "ASM ERROR in $n:"; head -3 $OUT/$n.asmerr; fail=$((fail+1)); continue; fi
  echo "  $n.o ($(grep -c warning $OUT/$n.pccerr || true) warnings)"
done
[ $fail != 0 ] && { echo "$fail modules failed"; exit 1; }
[ -n "${ONLY:-}" ] && exit 0
# kstub/: link stubs for the OS's Time, Keyboard and CPD modules (kstub/README.md),
# as a library -- a library member becomes no .cod, so no stub is ever shipped
K=$OUT/kstub; mkdir -p $K; rm -f $K/kos.lib
for f in kstub/*.c; do
  n=$(basename $f .c)
  $B/cpp -Dkronos -I$INC $f > $K/$n.i 2> $K/$n.cpperr || true
  $B/pcc -q $K/$n.i > $K/$n.a 2> $K/$n.pccerr || true
  if grep -qiE "error" $K/$n.cpperr $K/$n.pccerr; then echo "ERROR in kstub/$n:"; grep -ihE "error" $K/$n.cpperr $K/$n.pccerr | head -3; exit 1; fi
  rm -f $K/$n.o; ( cd $K && $B/asm $n.a -o $n.o 2> $n.asmerr ) || true
  [ -f $K/$n.o ] || { echo "ASM ERROR in kstub/$n"; head -3 $K/$n.asmerr; exit 1; }
done
( cd $K && $B/libr $(cd $K && ls *.o | tr '\n' ' ') -o kos > libr.log 2>&1 ) || { cat $K/libr.log; exit 1; }
# i_main (main) first, then the rest: clink resolves across modules
( cd $OUT && rm -f *.cod && $B/clink i_main.o $(cd $OUT && ls *.o | grep -v '^i_main.o$' | tr '\n' ' ') kstub/kos.lib > clink.log 2>&1 ) || true
if grep -iqE 'error|unres|not found' $OUT/clink.log; then echo "LINK ERRORS:"; grep -iE 'error|unres|not found' $OUT/clink.log | sort | uniq -c; exit 1; fi
# a Kronos module's code must stay below 64 KB: the saved return PC has 16
# bits, so a call made past 64 KB returns 64 KB too early (tables.c, 2026-11-26)
big=$(cd $OUT && for f in *.cod; do [ $(stat -c%s $f) -ge 65536 ] && echo $f; done; true)
[ -n "$big" ] && { echo "MODULES OF 64 KB OR MORE (split them): $big"; exit 1; }
echo "linked $(ls $OUT/*.cod | wc -l) .cod, $(cat $OUT/*.cod | wc -c) bytes"
