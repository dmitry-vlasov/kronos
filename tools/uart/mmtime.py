#!/usr/bin/env python3
"""Run `PROG <FILE>` on the board over UART and time it with the HOST clock:
t0 when ': checking' appears, t1 when '=== done' (or an error) appears.
Board must be logged in; CD selects the build dir (default /usr1/c).

  PROG=kmm CD=/usr1/c2 FILE=/usr1/c2/set100k.mm CAP=400 python3 mmtime.py
"""
import os, sys, termios, time, select, re, glob
PORT = os.environ.get('PORT') or sorted(glob.glob('/dev/ttyUSB*'))[0]
FILE = os.environ.get('FILE', '')
GAP = float(os.environ.get('GAP', '0.11'))
CAP = float(os.environ.get('CAP', '1200'))
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
def send(s):
    for c in s.encode(): os.write(fd, bytes([c])); time.sleep(GAP)
def clean(b):
    t = bytes(b).decode('koi8_r', 'replace')
    t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t)
    t = re.sub(r'\x1b[()][A-Z0-9]', '', t)
    return t.replace('\r', '\n')
end = time.time() + 2
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r: buf.extend(os.read(fd, 4096))
send('cd %s\r' % os.environ.get('CD', '/usr1/c'))
end = time.time() + 3
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r: buf.extend(os.read(fd, 4096))
send('%s %s\r' % (os.environ.get('PROG', 'kmm'), FILE))
t0 = None; t1 = None; start = time.time()
while time.time() - start < CAP:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r:
        buf.extend(os.read(fd, 4096))
        s = clean(buf)
        if t0 is None and ': checking' in s: t0 = time.time()
        if ('=== done' in s or 'TRAP(' in s or '?out of memory' in s
                or '?cannot open' in s or '?unterminated' in s
                or '?EOF in' in s or '?undeclared' in s or '?math string' in s):
            t1 = time.time()
            e2 = time.time() + 2
            while time.time() < e2:
                r2, _, _ = select.select([fd], [], [], 0.3)
                if r2: buf.extend(os.read(fd, 4096))
            break
os.close(fd)
s = clean(buf)
lines = [l.rstrip() for l in s.split('\n') if l.strip()]
idx = next((i for i, l in enumerate(lines) if ': checking' in l), 0)
print('\n'.join(lines[idx:]))
if t0 and t1:
    print('\n[HOST-TIMED] verifier wall-clock: %.1f s (%.1f min)'
          % (t1 - t0, (t1 - t0) / 60.0))
elif t1:
    print('\n[HOST-TIMED] finished but marker missed; total since send: %.1f s'
          % (t1 - start))
else:
    print('\n[HOST-TIMED] did not finish within CAP=%ss' % CAP)
