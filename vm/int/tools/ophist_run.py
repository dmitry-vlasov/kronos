#!/usr/bin/env python3
"""Boot the Kronos VM, run ONE command bracketed by KRONOS_OPHIST SIGUSR1
dumps (section 0 = boot+login, discarded; section 1 = the command).

  XD2=.. CMD='dry3' DONE='DHRY-DONE' OUT=/tmp/x.hist CD='/usr1/t/t'
      python3 ophist_run.py

XD0/XD1/XD2 default to <repo>/xd0.dsk, xd1.dsk, xd2.dsk (untracked; the VM
writes to them).  The OPTIMIZATION.md histograms were taken with the K&R world
(Feb-2001 xd1, ktool bridge); for the ANSI world pass copies of
excelsior/xd/xd0.dsk and xd1.dsk.
"""
import os, pty, re, tty, select, signal, subprocess, sys, time, glob
signal.signal(signal.SIGUSR1, signal.SIG_IGN)   # the child's signal, not ours
signal.signal(signal.SIGUSR2, signal.SIG_IGN)
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))
VM = ROOT + '/vm/int/build/kronos_vm'
DISKS = [os.environ.get('XD0', ROOT + '/xd0.dsk'),
         os.environ.get('XD1', ROOT + '/xd1.dsk'),
         os.environ.get('XD2', ROOT + '/xd2.dsk')]
CMD = os.environ.get('CMD', 'dry'); DONE = os.environ.get('DONE', 'benchmarks at')
OUT = os.environ.get('OUT', '/tmp/run.hist'); CD = os.environ.get('CD', '')
RUN_TIMEOUT = float(os.environ.get('RUN_TIMEOUT', '1800'))
PROMPT = re.compile(r'\d\d:\d\d\s*\S*\s*[!>]')
master, slave = pty.openpty(); tty.setraw(master); tty.setraw(slave)
env = dict(os.environ, SDL_VIDEODRIVER='dummy', KRONOS_OPHIST=OUT)
p = subprocess.Popen([VM] + DISKS, stdin=slave, stdout=slave,
                     stderr=subprocess.DEVNULL, env=env, close_fds=True)
os.close(slave)
buf = bytearray()
def pump(sec):
    end = time.time() + sec
    while time.time() < end:
        r, _, _ = select.select([master], [], [], 0.2)
        if r:
            try: c = os.read(master, 65536)
            except OSError: return
            if c: buf.extend(c)
        if p.poll() is not None: return
def wait_for(rx, sec, what, start=0):
    rx = re.compile(rx) if isinstance(rx, str) else rx
    end = time.time() + sec
    while time.time() < end:
        if rx.search(bytes(buf[start:]).decode('latin1')): return True
        pump(0.4)
    print('TIMEOUT waiting for', what); return False
def send(t): os.write(master, t.encode() + b'\r')
def clean(b):
    t = b.decode('latin1'); t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t)
    return t.replace('\r', '\n')
try:
    if not wait_for(r'username:', 180, 'login'): sys.exit(2)
    send('guest')
    if not wait_for(PROMPT, 60, 'shell prompt'): sys.exit(3)
    if CD:
        mk = len(buf); send('cd ' + CD); pump(1.0)
        if not wait_for(PROMPT, 30, 'prompt after cd', mk): sys.exit(3)
    pump(0.5)
    p.send_signal(signal.SIGUSR1); time.sleep(0.5)   # section 0: discard boot
    mark = len(buf); send(CMD)
    t0 = time.time()
    ok = wait_for(re.escape(DONE), RUN_TIMEOUT, DONE, mark)
    pump(1.0)
    p.send_signal(signal.SIGUSR1); time.sleep(1.0)   # section 1: the command
    print('[run %.0fs] %s' % (time.time() - t0, 'ok' if ok else 'NOT FINISHED'))
    for ln in [l.strip() for l in clean(bytes(buf[mark:])).splitlines() if l.strip()][:14]:
        print('   | ' + ln)
    p.send_signal(signal.SIGTERM)
    try: p.wait(timeout=20)
    except subprocess.TimeoutExpired: p.kill()
finally:
    if p.poll() is None: p.kill()
    os.close(master)
print('hist ->', OUT)
