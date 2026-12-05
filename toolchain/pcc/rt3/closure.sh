#!/bin/bash
# Native closure of the /c3 (ANSI) toolchain: boot the VM with ctool3.dsk,
# compile every toolchain module ON KRONOS with the native ANSI compiler
# (ct <module>, chunked so one VM session stays short), relink (linkc3),
# then pull the native .o/.cod out of the volume and byte-compare them
# with the cross-built references in rt3/build/ (modulo the 4-byte build
# timestamp at offset 4).  Also compiles and runs the ANSI gate natively.
#
#   rt3/closure.sh            # full sweep
#   CHUNKS="p_cparse p_code" rt3/closure.sh   # a subset
#   CLIB=$PWD/crts/build3_65536 rt3/closure.sh   # another clib
set -e
cd "$(dirname "$0")"
RT3=$(pwd)
S=${SCRATCH:-/tmp/rt3_closure}
mkdir -p $S/native
VOL=$S/ctool3.dsk
VMD=$(readlink -f ../../../vm/int/tools/vmdrive.py)

MODS=${CHUNKS:-"cpp cpy p_cparse p_code p_common p_local2 p_match p_order p_pftn p_reader p_scan p_trees a_asm a_asm1 a_asm2 lnk aopt"}

# CLIB=<dir>: build the volume against another clib (crts/build3_65536 etc.)
./mkvol3.py --out $VOL ${CLIB:+--clib $CLIB} > /dev/null
# chunk the module list: PER modules per VM boot (default 3).  The OS
# deaths that once made PER=1 the safe setting (#process cause 4Dh) were the
# aopt R10 expression-stack leak in clib, fixed 2026-08-29 (OPTIMIZATION.md).
PER=${PER:-3}
# p_* modules compile with ct (-DKRONOS2 -DBUG4, as on the host); the rest with ck
# ...and drop the .i/.a again: /c3 starts at ~80 directory entries and three
# more per module took it past 130, where the OS stops resolving names
# ("#run [26]: bad descriptor" for every program, including ones already
# there).  Only the .o and .cod are compared, so the intermediates can go.
# rm asks for confirmation unless it gets -q.
cmdfor() { case "$1" in p_*) echo "ct $1;rm -q $1.i $1.a";; *) echo "ck $1;rm -q $1.i $1.a";; esac; }
set -- $MODS
while [ $# -gt 0 ]; do
  chunk="$(cmdfor $1)"; shift
  [ $PER -ge 2 ] && [ $# -gt 0 ] && { chunk="$chunk;$(cmdfor $1)"; shift; }
  [ $PER -ge 3 ] && [ $# -gt 0 ] && { chunk="$chunk;$(cmdfor $1)"; shift; }
  echo "=== native: $chunk"
  log=$S/vm_$(echo $chunk | tr ' ;' '__').log
  # The OS used to die (`osScheduler: illegal process`, or a bare `#process: N
  # cause: [Nh]` and a reboot) in roughly one boot in ten.  ROOT-CAUSED AND
  # FIXED 2026-08-29: an aopt R10 expression-stack leak on string literals
  # under 4 bytes made clib's tmpnam hand strcat the string pool's WORD
  # address, and strcat then wrote all over the loaded modules at a quarter of
  # it (see OPTIMIZATION.md).  The retry below is kept as a belt-and-braces
  # net -- if it ever fires again, that is a REGRESSION worth chasing, not
  # background noise.
  for try in 1 2; do
    # a distinct log per attempt: the retry must NOT overwrite the evidence of
    # the death it is retrying (the VM's 0x4C ring-buffer dump lands in
    # $log.err, and that is the only record of where the fault hit)
    tlog=$log; [ $try -gt 1 ] && tlog=$log.try$try
    XD2=$VOL CMDS="cd /usr1/c3;$chunk" WAIT=400 LOG=$tlog \
      python3 $VMD 2>&1 | grep -iE 'error|trap|cannot|not found' || true
    grep -qE 'illegal process|#process:' $tlog || break
    echo "    (OS died -- retrying $chunk; evidence kept in $tlog{,.err})"
  done
done
if [ -z "$NOLINK" ]; then
echo "=== native: relink + gate"
XD2=$VOL CMDS="cd /usr1/c3;linkc3;cc anstest;anstest;cc cpptest;cpptest;cc fpnat;fpnat;cc tnam;tnam" WAIT=400 LOG=$S/vm_link.log \
  python3 $VMD 2>&1 | grep -E 'FAIL|PASS|error|TRAP|cannot|^[A-G] ' || true
fi

echo "=== compare"
python3 ../rt2/xdget.py $VOL /c3 $S/native --glob .o > /dev/null
python3 ../rt2/xdget.py $VOL /c3 $S/native --glob .cod > /dev/null
python3 cmpobj.py build $S/native $MODS
