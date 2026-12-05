#!/bin/bash
# Compile toolchain modules natively on the OneChipBook, using tools/uart/bcmd.py
# (prompt-waiting, death-detecting).  Logs incrementally to $LOG.
#   MODS="p_common p_code" [LOG=...] [PORT=/dev/ttyUSB0] bash comp_board.sh
# No reboot is needed between modules since the 2026-08-29 aopt R10 fix (8
# modules ran back to back); the stock a_asm2/lnk hangs need the instrumented
# binaries instead (see README.md).
set -u
UART=$(cd "$(dirname "$0")/../../../../tools/uart" && pwd)   # tools/uart
LOG=${LOG:-${TMPDIR:-/tmp}/comp_board.log}
b() { CMD="$1" TMO="${2:-1800}" python3 $UART/bcmd.py; }   # bcmd.py picks PORT if unset
: > $LOG
b 'cd /usr1/c3' 90 >> $LOG 2>&1
for m in ${MODS:?set MODS}; do
  case $m in p_*) D="-DKRONOS2 -DBUG4";; *) D="";; esac
  echo "########## $m" | tee -a $LOG
  ok=1
  for step in "cpp -Iknr $D -Dkronos -DexcII $m.c -o $m.i" \
              "p_code $m.i $m.a" "aopt $m.a" "a_asm $m.a"; do
    out=$(b "$step" ${STEP_TMO:-1800}); rc=$?
    echo "$out" >> $LOG
    echo "$out" | head -3
    if [ $rc = 3 ]; then echo "!!! BOARD DIED in: $step" | tee -a $LOG; exit 9; fi
    if [ $rc = 2 ]; then echo "!!! TIMEOUT in: $step" | tee -a $LOG; exit 8; fi
    if echo "$out" | grep -qiE "error|cannot|no such entry"; then
      echo "!!! ERROR in: $step" | tee -a $LOG; ok=0; break; fi
  done
  b "ls -l $m.o" 120 | tee -a $LOG | grep -E "rwx|bytes" | head -2
  # Drop the intermediates -- hygiene, matching closure.sh, which has always
  # done this.  Only the .o is wanted here.  (NB: a directory-size limit is
  # NOT why: a /c3 padded to 180 files compiles and links fine in the VM.
  # See rt3/board/README.md.)  rm ASKS unless given -q.
  [ -z "${KEEPTMP:-}" ] && b "rm -q $m.i $m.a" 120 >> $LOG 2>&1
  [ $ok = 0 ] && exit 1
done
echo "COMP OK" | tee -a $LOG
