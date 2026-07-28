#!/usr/bin/env python3
"""Run a program on the board and timestamp the DHRY-START / DHRY-DONE markers.
   PORT=.. CMD=dry3 LOOPS=1000000 TMO=600 python3 dhrytime.py"""
import os, sys, termios, select, time, re

PORT = os.environ.get("PORT") or sorted(__import__("glob").glob("/dev/ttyUSB*"))[0]
CMD  = os.environ.get("CMD", "dry3")
LOOPS= int(os.environ.get("LOOPS", "1000000"))
TMO  = float(os.environ.get("TMO", "600"))

fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)

buf = bytearray()
def rd(t=0.05):
    r, _, _ = select.select([fd], [], [], t)
    if r:
        d = os.read(fd, 65536)
        if d: buf.extend(d); return True
    return False

# settle + drain
rd(0.5); os.write(fd, b"\r"); time.sleep(0.8)
while rd(0.2): pass
buf.clear()

for ch in (CMD + "\r").encode():
    os.write(fd, bytes([ch])); time.sleep(0.005)
t0 = time.time()                      # command fully sent

t_start = t_done = None
end = t0 + TMO
while time.time() < end:
    rd(0.05)
    s = bytes(buf)
    if t_start is None and b"DHRY-START" in s: t_start = time.time()
    if b"DHRY-DONE" in s: t_done = time.time(); break
os.close(fd)

txt = re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b"", bytes(buf)).decode("latin1")
print("--- console ---")
for ln in [l.strip() for l in txt.splitlines() if l.strip()][-12:]:
    print("  " + ln)
print("--- timing ---")
if t_done is None:
    print("  TIMEOUT: never saw DHRY-DONE"); sys.exit(1)
print("  cmd -> START : %8.3f s" % ((t_start - t0) if t_start else float('nan')))
print("  cmd -> DONE  : %8.3f s" % (t_done - t0))
if t_start:
    loop = t_done - t_start
    print("  START-> DONE : %8.3f s   <-- loop only" % loop)
    if loop > 0:
        print("  RESULT: %d dhrystones/second  (%d loops / %.3f s)" % (LOOPS/loop, LOOPS, loop))
tot = t_done - t0
print("  (whole-command bound: %d dhrystones/second)" % (LOOPS/tot))
