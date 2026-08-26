#!/usr/bin/env python3
"""Run ONE board command over UART, wait until the shell prompt returns
(idle) or an error keyword appears, print the cleaned output.

  PORT=/dev/ttyUSB0 CMD='cpp x.c -o x.i' [TMO=120] python3 run1.py
"""
import os, termios, select, time, re, sys, glob
PORT = os.environ.get('PORT') or sorted(glob.glob('/dev/ttyUSB*'))[0]
CMD = os.environ['CMD']; TMO = float(os.environ.get('TMO', '120'))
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
for ch in (CMD + '\r').encode():
    os.write(fd, bytes([ch])); time.sleep(0.006)
t0 = time.time(); last = t0; seen = False
while time.time() - t0 < TMO:
    n = len(buf); rd(0.3)
    if len(buf) > n: last = time.time()
    s = re.sub(rb'\x1b\[[0-9;?]*[A-Za-z]', b'', bytes(buf)).decode('latin1')
    if CMD[:12] in s: seen = True
    tail = s.split(CMD, 1)[-1] if CMD in s else s
    if re.search(r'error|Error|ERROR|not found|no such entry|undefined|syntax|cannot|TRAP', tail):
        time.sleep(1.0); rd(0.6); break
    if seen and time.time() - last > 3.0 and re.search(r'\d\d:\d\d \S+ ! ', tail):
        break
os.close(fd)
s = re.sub(rb'\x1b\[[0-9;?]*[A-Za-z]', b'', bytes(buf)).decode('koi8_r', 'replace')
s = re.sub(r'\x1b[()][A-Z0-9]', '', s).replace('\r', '\n')
print('[elapsed %.1fs]' % (time.time() - t0))
for l in [x for x in s.split('\n') if x.strip()]:
    print('  ' + l)
