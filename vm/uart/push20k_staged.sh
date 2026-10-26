#!/bin/bash
# Push ONE .cod to the 20K in three boots, because on the 20K the program that
# runs AFTER a file write may hang in the loader (ROADMAP direction 4 q. 6):
#   boot 1: rx3 receives the hex (a write)         -> reboot
#   boot 2: unhex decodes it into the .cod (a write) -> reboot
#   boot 3: csum verifies the .cod, nothing written before it
# Each boot is an SRAM load of impl/pnr/kronos20k.fs (or $FS) by load20k.sh.
#   vm/uart/push20k_staged.sh /usr1/kb file.cod
set -u
DEST=$1; F=$2; K=$(cd "$(dirname "$0")/../.." && pwd); U=$K/vm/uart; T=$K/vm/vhdl/tang_nano_20k
export PORT=${PORT:-/dev/serial/by-id/usb-SIPEED_20K_s_FRIEND_2023030621-if01-port0}
FS=${FS:-$T/impl/pnr/kronos20k.fs}; W=${WORK:-/tmp/push20k.$$}; mkdir -p $W
n=$(basename "$F"); h=$W/${n%.*}.hex; xxd -p "$F" > $h
want=$(python3 -c "b=open('$F','rb').read(); print(len(b), sum(b)%65521)")
sc() { timeout ${2:-60} python3 $U/sercmd.py "$1"$'\r' ${3:-6} 2>&1 | tr -d '\033\r'; }
$T/load20k.sh $FS || exit 1
GAP=${GAP:-0.0006} CONTENT_FILE=$h DEST=$DEST/${n%.*}.hex timeout 1800 python3 $U/rx3send.py > $W/push_$n.log 2>&1
grep -q MATCH $W/push_$n.log || { echo "PUSH FAIL $n: $(tail -1 $W/push_$n.log)"; exit 1; }
echo "rx3: MATCH"
$T/load20k.sh $FS || exit 1
win=$(( $(stat -c%s $h) / 800 + 30 ))
sc "/usr1/c2/unhex $DEST/${n%.*}.hex $DEST/$n" $((win + 60)) $win | grep -a 'unhex' | head -2
$T/load20k.sh $FS || exit 1
got=$(sc "/usr1/c2/csum $DEST/$n" 60 8 | grep -a "^csum " | tail -1 | awk '{print $3, $4}')
if [ "$got" = "$want" ]; then echo "PUSH OK $n ($want)"; else echo "PUSH BAD $n: board '$got' host '$want'"; exit 1; fi
