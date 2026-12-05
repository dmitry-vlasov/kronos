#!/bin/bash
# Push BINARY files (.cod etc.) to the board over UART, any size.
#   PORT=/dev/ttyUSB0 tools/uart/pushcod.sh /usr1/mm file1.cod file2.cod ...
# The keyboard layer eats 0x1C and rx2 (hex, binary-safe) is capped at 40 KB, so
# each file is hex-encoded on the host, pushed as TEXT with rx3 (chunked,
# checksummed, GAP=0.0006 = ~1 KB/s -- 0.0002 stalled every 32 KB chunk on
# 2026-08-27), decoded on the board by `unhex` (tools/uart/unhex.c, compile once:
# push it with rxstream.py to /usr1/c2 and `cc unhex` there) and verified by
# byte count + sum mod 65521; the .hex is deleted afterwards.
# Prerequisites on the board: rx3.cod in /usr1/c, unhex.cod + csum.cod in /usr1/c2.
# One command per sercmd call; a failed push resets the board with ^C x4
# (the receiver is otherwise left waiting for its k/r answer and every later
# command line is eaten as chunk data -> endless "go / cs -1").
# The waits are the cost: with the defaults a 15 KB file spends ~70 s sleeping (the unhex
# floor and the csum window) and ~18 s transferring. PUSH_FAST=1 shortens the windows
# (cd 1.5 s, unhex floor 6 s, csum 8 s then 20 s, rm 1.5 s) -- fine for many small files,
# the csum retry still catches a window that was too short.
set -u
if [ -n "${PUSH_FAST:-}" ]; then CDW=1.5; UFLOOR=6; CSW1=8; CSW2=20; RMW=1.5
else CDW=3; UFLOOR=30; CSW1=25; CSW2=40; RMW=3; fi
DEST=$1; shift
K=$(cd "$(dirname "$0")/../.." && pwd); U=$K/tools/uart; W=${WORK:-/tmp/pushcod.$$}; mkdir -p $W
export PORT=${PORT:-$(ls /dev/ttyUSB* | head -1)}
sc() { timeout ${2:-60} python3 $U/sercmd.py "$1"$'\r' ${3:-6} 2>&1 | tr -d '\033'; }
reset_board() { timeout 30 python3 $U/sercmd.py $'\x03\x03\x03\x03' 4 > /dev/null 2>&1; }
fail=0
for f in "$@"; do
  # Refuse what cannot be a program: a directory (mkxd export to a file name makes
  # one) or an empty file (an emulator stopped before it flushed the .cod). Both
  # used to "push OK" and left an empty .cod on the board -> loader error 80h.
  if [ ! -f "$f" ] || [ ! -s "$f" ]; then echo "PUSH REFUSED $f: not a regular, non-empty file"; fail=1; continue; fi
  n=$(basename "$f"); h=$W/${n%.*}.hex; xxd -p "$f" > $h
  want=$(python3 -c "b=open('$f','rb').read(); print(len(b), sum(b)%65521)")
  sc 'cd /usr1/c' 30 $CDW > /dev/null
  GAP=${GAP:-0.0006} CONTENT_FILE=$h DEST=$DEST/${n%.*}.hex timeout 1800 python3 $U/rx3send.py > $W/push_$n.log 2>&1
  if ! grep -q MATCH $W/push_$n.log; then echo "PUSH FAIL $n: $(tail -1 $W/push_$n.log)"; reset_board; fail=1; continue; fi
  sc 'cd /usr1/c2' 30 $CDW > /dev/null
  # unhex decodes ~1 KB of hex per second on the board; give it room, and
  # retry the LISTEN (not the transfer -- the .hex is already there) before
  # declaring failure.  A window that is merely too short used to report BAD
  # on a perfectly good push and cost a board reset.
  win=$(( $(stat -c%s $h) / 800 + UFLOOR ))
  sc "unhex $DEST/${n%.*}.hex $DEST/$n" $((win + 120)) $win > /dev/null
  # Verify with csum rather than by parsing unhex's console output: the console
  # can swallow or delay that line, and a "BAD" verdict on a GOOD push is
  # expensive -- callers then run a stale binary.  csum is retryable.
  got=$(sc "csum $DEST/$n" 120 $CSW1 | grep -o "csum $DEST/$n [0-9]* [0-9]*" | awk '{print $3, $4}')
  [ -z "$got" ] && got=$(sc "csum $DEST/$n" 120 $CSW2 | grep -o "csum $DEST/$n [0-9]* [0-9]*" | awk '{print $3, $4}')
  if [ "$got" = "$want" ]; then echo "OK   $n ($want)"; sc "rm $DEST/${n%.*}.hex" 30 $RMW > /dev/null; sc 'y' 30 $RMW > /dev/null
  else echo "BAD  $n got='$got' want='$want' (hex left on the board)"; fail=1; fi
done
exit $fail
