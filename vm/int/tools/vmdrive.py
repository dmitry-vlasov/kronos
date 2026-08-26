#!/usr/bin/env python3
"""Boot the Kronos VM headless, log in as guest, run a ;-separated command
sequence, log all console traffic, then quit.  The console must be a pty.

  XD2=/path/xd2.dsk CMDS='cd /usr1/t/t;strtest;dry3' [WAIT=90] [LOG=vm.log]
      python3 vmdrive.py
"""
import os, pty, re, tty, select, subprocess, sys, time
ROOT = '/home/dmitry/dev/kronos'
VM = ROOT + '/vm/int/build/kronos_vm'
DISKS = [ROOT + '/xd0.dsk', ROOT + '/xd1.dsk',
         os.environ.get('XD2', ROOT + '/xd2.dsk')]
CMDS = os.environ.get('CMDS', 'dry').split(';')
LOG = os.environ.get('LOG', '/tmp/vmdrive.log')
WAIT = float(os.environ.get('WAIT', '90'))
PROMPT = re.compile(r'\d\d:\d\d\s*\S*\s*[!>]')
m, s = pty.openpty(); tty.setraw(m); tty.setraw(s)
p = subprocess.Popen([VM] + DISKS, stdin=s, stdout=s, stderr=subprocess.DEVNULL,
                     env=dict(os.environ, SDL_VIDEODRIVER='dummy'), close_fds=True)
os.close(s)
buf = bytearray(); lf = open(LOG, 'wb')
def pump(t):
    e = time.time() + t
    while time.time() < e:
        r, _, _ = select.select([m], [], [], 0.2)
        if r:
            try: c = os.read(m, 65536)
            except OSError: return
            if c: buf.extend(c); lf.write(c); lf.flush()
        if p.poll() is not None: return
def wait_for(rx, sec, st=0):
    rx = re.compile(rx) if isinstance(rx, str) else rx
    e = time.time() + sec
    while time.time() < e:
        if rx.search(bytes(buf[st:]).decode('latin1')): return True
        if p.poll() is not None:        # the VM died: stop, don't spin
            print('VM EXITED (code %s)' % p.returncode)
            return False
        pump(0.3)
    return False
def send(t): os.write(m, t.encode() + b'\r')
try:
    if not wait_for('username:', 180): print('NO LOGIN'); sys.exit(2)
    send('guest'); wait_for(PROMPT, 60)
    for c in CMDS:
        mk = len(buf); send(c); pump(1.0); wait_for(PROMPT, WAIT, mk)
    time.sleep(1.0); p.terminate()
    try: p.wait(timeout=10)
    except Exception: p.kill()
finally:
    if p.poll() is None: p.kill()
    os.close(m); lf.close()
t = open(LOG, 'rb').read().decode('latin1')
t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t); t = t.replace('\r', '\n')
print('\n'.join(l.rstrip() for l in t.split('\n') if l.strip())[-2500:])
