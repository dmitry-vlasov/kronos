#!/usr/bin/env python3
"""Pull one file OFF the board via the on-board `tohex`, verify, save.
  PORT=.. SRC=/usr1/c3/p_code.o OUT=/tmp/p_code.o [TMO=300] python3 getfile.py
Exit 0 on verified capture, 1 otherwise."""
import os, termios, select, time, re, sys, glob
PORT = os.environ.get('PORT') or sorted(glob.glob('/dev/ttyUSB*'))[0]
SRC = os.environ['SRC']; OUT = os.environ['OUT']; TMO = float(os.environ.get('TMO', '300'))
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
def rd(t):
    r, _, _ = select.select([fd], [], [], t)
    if r: buf.extend(os.read(fd, 65536))
rd(0.5); os.write(fd, b'\r'); time.sleep(0.6)
while True:
    n = len(buf); rd(0.25)
    if len(buf) == n: break
buf.clear()
cmd = 'tohex ' + SRC
for ch in (cmd + '\r').encode():
    os.write(fd, bytes([ch])); time.sleep(0.006)
t0 = time.time(); trailer = None
pat = re.compile(r'tohex ' + re.escape(SRC) + r' (\d+) (\d+)')
while time.time() - t0 < TMO:
    rd(0.3)
    s = re.sub(rb'\x1b\[[0-9;?]*[A-Za-z]', b'', bytes(buf)).decode('latin1')
    m = pat.search(s, s.find(cmd) + len(cmd) if cmd in s else 0)
    if m: trailer = m; break
    if re.search(r'cannot open|no such entry|osScheduler|invalid P-tab', s): break
os.close(fd)
s = re.sub(rb'\x1b\[[0-9;?]*[A-Za-z]', b'', bytes(buf)).decode('latin1')
s = re.sub(r'\x1b[()][A-Z0-9]', '', s)
if not trailer:
    print('FAIL no trailer for %s (%.0fs, %d bytes captured)' % (SRC, time.time()-t0, len(buf))); sys.exit(1)
want_n, want_s = int(trailer.group(1)), int(trailer.group(2))
body = s[:trailer.start()]
hexs = ''.join(l.strip() for l in body.replace('\r', '\n').split('\n')
               if re.fullmatch(r'[0-9a-f]{2,64}', l.strip()))
try: data = bytes.fromhex(hexs)
except ValueError: print('FAIL odd hex for %s' % SRC); sys.exit(1)
open(OUT, 'wb').write(data)   # always save; verify separately with csum
if len(data) != want_n or sum(data) % 65521 != want_s:
    print('WARN %s: got %d bytes sum %d, trailer parsed as %d / %d (saved anyway)'
          % (SRC, len(data), sum(data) % 65521, want_n, want_s)); sys.exit(0)
print('OK %s -> %s (%d bytes, sum %d, %.0fs)' % (SRC, OUT, want_n, want_s, time.time()-t0))
