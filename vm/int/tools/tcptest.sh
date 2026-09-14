#!/bin/bash
# End-to-end TCP test in the emulator, no root: the Kronos `tget` connects
# through NETslip -> slippeer.py (user-space TCP) -> a local line server.
#
#   S=/path/scratch bash vm/int/tools/tcptest.sh
#
# Expects in $S: xd0.dsk, xd1_tcp.dsk (a copy of the board's world with
# tcp.sym in /sys), and a staging volume $S/stage9.dsk whose /u holds
# NETslip.cod, slnet.cod, tget.cod, tcp.cod. Prints the VM console and the
# peer's log.
set -u
K=$(cd "$(dirname "$0")/../../.." && pwd)
S=${S:?scratch dir}
PORT=${PORT:-7777}
LOG=$S/tcptest.log
# a tiny console-like server: greets, echoes lines, "quit" closes
python3 - "$PORT" > $S/server.log 2>&1 <<'PY' &
import socket, sys
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", int(sys.argv[1]))); srv.listen(1); print("server listening", flush=True)
while True:
    c, a = srv.accept(); print("accepted", a, flush=True)
    c.sendall(b"CMD> welcome to the fake ESP console\r\n")
    buf = b""
    while True:
        d = c.recv(4096)
        if not d: break
        buf += d; print("got", d, flush=True)
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1); line = line.strip(b"\r")
            if line == b"quit": c.close(); break
            c.sendall(b"you said: " + line + b"\r\nCMD> ")
        else:
            continue
        break
    try: c.close()
    except OSError: pass
    print("closed", flush=True)
PY
SRV=$!
sleep 0.5
rm -f $LOG $LOG.err
KUSER=sys YES=1 KRONOS_YEAR=real KRONOS_SLIP_PTY=1 XD0=$S/xd0.dsk XD1=$S/xd1_tcp.dsk XD2=$S/stage9.dsk WAIT=120 LOG=$LOG \
CMDS="cd /usr1/u;delay 12;NETslip csr=177610b trap=110b &;delay 3;slnet;tget a=127 b=0 c=0 d=1 p=$PORT t=150 hello from kronos;tget a=127 b=0 c=0 d=1 p=$PORT t=150 second run;delay 2" \
python3 $K/vm/int/tools/vmdrive.py > $S/tcptest.vm.out 2>&1 &
VM=$!
# attach the peer as soon as the VM announces its pty
for i in $(seq 1 100); do
    PTY=$(grep -ao 'slip-pty: /dev/pts/[0-9]*' $LOG.err 2>/dev/null | head -1 | awk '{print $2}')
    [ -n "$PTY" ] && break; sleep 0.3
done
if [ -z "$PTY" ]; then echo "no slip-pty announced"; kill $VM $SRV 2>/dev/null; exit 1; fi
python3 $K/vm/int/tools/slippeer.py $PTY > $S/peer.log 2>&1 &
PEER=$!
wait $VM
kill $PEER $SRV 2>/dev/null
echo "=== VM console (from NETslip on)"
grep -v -E '^\s*[0-9]+\s*$' $S/tcptest.vm.out | sed -n '/NETslip/,$p' | head -60
echo "=== peer log"; cat $S/peer.log | tail -40
echo "=== server log"; cat $S/server.log
