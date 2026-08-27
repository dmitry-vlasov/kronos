#!/usr/bin/env python3
"""Run `PROG FILE` on the board and host-time it, STREAMING everything to LOG
as it arrives (mmtime.py only prints at the end, so a run that never starts is
indistinguishable from one in progress).
  PORT= CD=/usr1/c2 PROG=kmm FILE=/usr1/mm/set100kf.mm LOG=x.log CAP=1200
"""
import os, sys, termios, time, select, re
PORT = os.environ.get('PORT', '/dev/ttyUSB0')
CD   = os.environ.get('CD', '/usr1/c')
PROG = os.environ.get('PROG', 'kmm')
FILE = os.environ.get('FILE', '')
LOG  = os.environ.get('LOG', 'kmmtime.log')
CAP  = float(os.environ.get('CAP', '1200'))
START_RE = os.environ.get('START_RE', 'checking')      # marks the end of the load phase
END_RE   = os.environ.get('END_RE', r'=== done|TRAP\(|out of memory|no such entry|cannot open')
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
lf = open(LOG, 'wb', buffering=0)
buf = bytearray()
def pump(t):
    e = time.time() + t
    while time.time() < e:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            c = os.read(fd, 65536)
            if c: buf.extend(c); lf.write(c)
def send(s):
    for ch in s.encode():
        os.write(fd, bytes([ch])); time.sleep(0.02)
pump(1.5); buf.clear()
send('cd %s\r' % CD); pump(2.0)
mark = len(buf)
t_send = time.time()
send('%s %s\r' % (PROG, FILE))
t0 = t1 = None
while time.time() - t_send < CAP:
    pump(0.5)
    s = bytes(buf[mark:]).decode('latin1')
    if t0 is None and re.search(START_RE, s):
        t0 = time.time(); lf.write(b'[HOST] start-marker at +%.1f s\n' % (t0 - t_send))
    if re.search(END_RE, s):
        t1 = time.time(); pump(2.0); break
os.close(fd); lf.close()
txt = bytes(buf[mark:]).decode('latin1')
txt = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', txt).replace('\r', '\n')
print('\n'.join(l.rstrip() for l in txt.split('\n') if l.strip())[-1200:])
if t0 and t1:   print('\n[HOST-TIMED] %s: load %.1f s, marker->end %.1f s, total %.1f s' % (PROG, t0 - t_send, t1 - t0, t1 - t_send))
elif t1:        print('\n[HOST-TIMED] ended at +%.1f s (no checking marker)' % (t1 - t_send))
else:           print('\n[HOST-TIMED] NOTHING within CAP=%s s -- board did not respond' % CAP)
