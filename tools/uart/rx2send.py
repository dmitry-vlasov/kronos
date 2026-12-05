#!/usr/bin/env python3
"""Send a BINARY file to the board's `rx2` hex receiver over UART.
   rx2 protocol: "N\\n" then 2*N hex digits; board replies "rx2: N bytes sum S".
     PORT=/dev/ttyUSB0 CONTENT_FILE=clib.cod DEST=/usr1/c/clib.cod GAP=0.005 \\
         python3 rx2send.py
   GAP is per-character pacing; hex doubles the on-wire size, so a 20 KB file
   takes ~2*20000*GAP seconds (~3.5 min at 0.005)."""
import os, sys, termios, select, time, re
PORT = os.environ.get("PORT") or sorted(__import__("glob").glob("/dev/ttyUSB*"))[0]
CF = os.environ["CONTENT_FILE"]; DEST = os.environ["DEST"]
GAP = float(os.environ.get("GAP", "0.005"))
CONTENT = open(CF, "rb").read()
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
def rd(t=0.2):
    r, _, _ = select.select([fd], [], [], t)
    if r: buf.extend(os.read(fd, 65536))
def wait_for(sub, tmo):
    e = time.time() + tmo
    while time.time() < e:
        rd()
        if sub.encode() in bytes(buf[-8000:]): return True
    return False
def slow(b):
    for x in b: os.write(fd, bytes([x])); time.sleep(GAP)
rd(0.5); os.write(fd, b"\r"); rd(1.0); buf.clear()
slow(("rx2 " + DEST + "\r").encode())
if not wait_for("rx2: ready", 10):
    print("ERR: rx2 never became ready"); os.close(fd); sys.exit(1)
time.sleep(0.4)
slow(str(len(CONTENT)).encode() + b"\n")
t0 = time.time()
slow(CONTENT.hex().encode())
wait_for("sum", 30)
# read until the line is COMPLETE: a partial "sum 6284" once parsed as a
# mismatch against 62843 -- keep reading until the port goes quiet.
quiet = 0
while quiet < 8:
    n = len(buf); rd(0.25)
    quiet = quiet + 1 if len(buf) == n else 0
os.close(fd)
s = bytes(buf).decode("latin1"); s = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", s)
m = re.search(r"rx2: (\d+) bytes sum (\d+)", s); hs = sum(CONTENT) % 65521
print("RESULT:", m.group(0) if m else "NO REPORT")
print("host: %d bytes sum %d" % (len(CONTENT), hs))
print("MATCH" if (m and int(m.group(1)) == len(CONTENT) and int(m.group(2)) == hs)
      else "MISMATCH")
print("elapsed: %.0fs" % (time.time() - t0))
sys.exit(0 if (m and int(m.group(1)) == len(CONTENT) and int(m.group(2)) == hs) else 2)
