#!/bin/bash
# Push BINARY files (.cod etc.) to the board over UART, any size.
#   PORT=/dev/ttyUSB0 vm/uart/pushcod.sh /usr1/mm file1.cod file2.cod ...
# The keyboard layer eats 0x1C and rx2 (hex, binary-safe) is capped at 40 KB, so
# each file is hex-encoded on the host, pushed as TEXT with rx3 (chunked,
# checksummed, GAP=0.0006 = ~1 KB/s -- 0.0002 stalled every 32 KB chunk on
# 2026-08-27), decoded on the board by `unhex` (vm/uart/unhex.c, compile once:
# push it with rxstream.py to /usr1/c2 and `cc unhex` there) and verified by
# byte count + sum mod 65521; the .hex is deleted afterwards.
# Prerequisites on the board: rx3.cod in /usr1/c, unhex.cod in /usr1/c2.
# One command per sercmd call; a failed push resets the board with ^C x4
# (the receiver is otherwise left waiting for its k/r answer and every later
# command line is eaten as chunk data -> endless "go / cs -1").
set -u
DEST=$1; shift
K=$(cd "$(dirname "$0")/../.." && pwd); U=$K/vm/uart; W=${WORK:-/tmp/pushcod.$$}; mkdir -p $W
export PORT=${PORT:-$(ls /dev/ttyUSB* | head -1)}
sc() { timeout ${2:-60} python3 $U/sercmd.py "$1"$'\r' ${3:-6} 2>&1 | tr -d '\033'; }
reset_board() { timeout 30 python3 $U/sercmd.py $'\x03\x03\x03\x03' 4 > /dev/null 2>&1; }
fail=0
for f in "$@"; do
  n=$(basename "$f"); h=$W/${n%.*}.hex; xxd -p "$f" > $h
  want=$(python3 -c "b=open('$f','rb').read(); print(len(b), sum(b)%65521)")
  sc 'cd /usr1/c' 30 3 > /dev/null
  GAP=${GAP:-0.0006} CONTENT_FILE=$h DEST=$DEST/${n%.*}.hex timeout 1800 python3 $U/rx3send.py > $W/push_$n.log 2>&1
  if ! grep -q MATCH $W/push_$n.log; then echo "PUSH FAIL $n: $(tail -1 $W/push_$n.log)"; reset_board; fail=1; continue; fi
  sc 'cd /usr1/c2' 30 3 > /dev/null
  got=$(sc "unhex $DEST/${n%.*}.hex $DEST/$n" 300 $(( $(stat -c%s $h) / 2500 + 15 )) | grep -o "unhex: [0-9]* bytes sum [0-9]*" | awk '{print $2, $5}')
  if [ "$got" = "$want" ]; then echo "OK   $n ($want)"; sc "rm $DEST/${n%.*}.hex" 30 3 > /dev/null; sc 'y' 30 3 > /dev/null
  else echo "BAD  $n got='$got' want='$want' (hex left on the board)"; fail=1; fi
done
exit $fail
