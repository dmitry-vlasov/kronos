#!/usr/bin/env python3
"""Run ONE board command, wait for the NEXT shell prompt, report elapsed.
Fixes run1.py's ANSI stripping: the console interleaves \x1b[@ (insert-char)
into the echo of long command lines, and [@ is not in [A-Za-z], so the old
regex left it in -- which broke both the echo match and the prompt match.
  PORT=.. CMD='cpp x.c -o x.i' [TMO=1800] python3 bcmd.py
Exit: 0 prompt returned, 2 timeout, 3 board died."""
import os, termios, select, time, re, sys, glob
PORT = os.environ.get('PORT') or sorted(glob.glob('/dev/ttyUSB*'))[0]
CMD = os.environ['CMD']; TMO = float(os.environ.get('TMO', '1800'))
CSI = re.compile(rb'\x1b\[[0-9;?]*[ -/]*[@-~]')
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
def rd(t=0.3):
    r, _, _ = select.select([fd], [], [], t)
    if r: buf.extend(os.read(fd, 65536))
def clean():
    s = CSI.sub(b'', bytes(buf)).decode('latin1')
    return re.sub(r'\x1b[()][A-Z0-9]', '', s).replace('\r', '\n')
rd(0.5); os.write(fd, b'\r'); time.sleep(0.8)          # settle + drain
while True:
    n = len(buf); rd(0.25)
    if len(buf) == n: break
buf.clear()
for ch in (CMD + '\r').encode():
    os.write(fd, bytes([ch])); time.sleep(0.006)
t0 = time.time(); rc = 2
PROMPT = re.compile(r'\d\d:\d\d \S+ ! ')
DEAD = re.compile(r'osScheduler|illegal process|invalid P-tab|#process')
while time.time() - t0 < TMO:
    rd()
    s = clean()
    if DEAD.search(s): rc = 3; time.sleep(1.0); rd(0.6); break
    if PROMPT.search(s):
        time.sleep(0.4); rd(0.4); rc = 0; break
os.close(fd)
el = time.time() - t0
s = clean()
print('[%s] %s (%.1fs)' % ({0: 'OK', 2: 'TIMEOUT', 3: 'BOARD-DIED'}[rc], CMD, el))
for l in [x.rstrip() for x in s.split('\n') if x.strip()]:
    print('  | ' + l)
sys.exit(rc)
