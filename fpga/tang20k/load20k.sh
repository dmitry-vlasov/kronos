#!/bin/bash
# load20k.sh FS: load FS into the 20K's SRAM with the port held open, log in as sys,
# cd /usr1/c. Retries once; exits 1 if no username: prompt was seen.
FS=$(readlink -f "$1")
cd "$(dirname "$0")"
P=/dev/serial/by-id/usb-SIPEED_20K_s_FRIEND_2023030621-if01-port0
for try in 1 2; do
  out=$(timeout 200 python3 console.py --port $P --flash "$FS" --login sys --capture 90 2>&1 | strings)
  if echo "$out" | grep -aq 'username'; then
    PORT=$P python3 ../../tools/uart/sercmd.py 'cd /usr1/c\r' 2 >/dev/null
    echo "loaded $(basename $1) (try $try)"; exit 0
  fi
  echo "load try $try failed: $(echo "$out" | head -3 | tr '\n' '|')"
done
exit 1
