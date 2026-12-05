#!/usr/bin/env python3
"""Boot the Kronos VM headless, log in, run a ;-separated command sequence,
log all console traffic, then quit.  The console must be a pty.

  XD2=/path/xd2.dsk CMDS='cd /usr1/t/t;strtest;dry3' [WAIT=90] [LOG=vm.log]
      python3 vmdrive.py

  KUSER=sys    log in as another user (default guest); PASS= its password
               (sys and su have an empty one, which is the default)
  YES=1        answer the OS's bare `?` confirmation prompts (config -b, boo,
               cp, rm) with `y` instead of waiting WAIT seconds for each
  XD0=, XD1=   the boot and system volumes.  NOT SET (the default): fresh
               COPIES of the tracked December-2025 world, excelsior/xd/xd0.dsk
               and xd1.dsk, are made in a temporary directory and deleted when
               the run ends (the VM opens every image read-write and the OS
               writes to them; the tracked images are never touched).  SET:
               that image is booted as is and the VM may write to it -- pass a
               copy.  The C bridge in toolchain/pcc/bridge/bin is keyed to the
               December world; the K&R world's (ktool/bin) to the Feb-2001
               one, which is not on master.
  XD2=         the third volume (default: <repo>/xd2.dsk if it exists);
               may be empty to boot with two disks only
The emulator's own switches (KRONOS_YEAR=real, KRONOS_SLIP_PTY=1, ...) are
inherited from the environment.
"""
import os, pty, re, tty, select, subprocess, sys, time, shutil, tempfile
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))
VM = ROOT + '/vm/int/build/kronos_vm'
# XD0/XD1 are overridable like XD2 so an image can be A/B'd without disturbing
# the working set -- and NOTE THE VM WRITES TO THESE, so point them at copies.
# Unset, they are temporary copies of the tracked images (removed at the end).
TMP = None
def disk(var, name):
    global TMP
    v = os.environ.get(var)
    if v is not None:
        return v
    if TMP is None:
        TMP = tempfile.mkdtemp(prefix='vmdrive_')
    dst = os.path.join(TMP, name)
    shutil.copyfile(os.path.join(ROOT, 'excelsior', 'xd', name), dst)
    return dst
XD2_DEFAULT = ROOT + '/xd2.dsk' if os.path.exists(ROOT + '/xd2.dsk') else ''
DISKS = [disk('XD0', 'xd0.dsk'), disk('XD1', 'xd1.dsk'),
         os.environ.get('XD2', XD2_DEFAULT)]
DISKS = [d for d in DISKS if d]
CMDS = os.environ.get('CMDS', 'dry').split(';')
LOG = os.environ.get('LOG', '/tmp/vmdrive.log')
WAIT = float(os.environ.get('WAIT', '90'))
USER = os.environ.get('KUSER', 'guest')
PASS = os.environ.get('PASS', '')
YES = os.environ.get('YES', '') not in ('', '0')
PROMPT = re.compile(r'\d\d:\d\d\s*\S*\s*[!>]')
# A utility asking for confirmation prints `<name> ?` (or a bare `?`) and
# waits, echoing nothing.  Only the END of what arrived so far counts.
ASK = re.compile(r'\?[ \t]*$')
m, s = pty.openpty(); tty.setraw(m); tty.setraw(s)
# The VM dumps a 64-instruction ring buffer to STDERR on an E-stack (0x4C) or
# out-of-range (0x03) trap -- exactly the traps behind the a_asm2/lnk deaths.
# It used to go to /dev/null, so every dump was lost; keep it next to the log.
ERR = open(LOG + '.err', 'wb')
p = subprocess.Popen([VM] + DISKS, stdin=s, stdout=s, stderr=ERR,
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
# The OS dies now and then (`osScheduler: illegal process`, or a bare
# `#process: N cause: [Nh]`) and reboots to the login prompt, where nothing we
# send is ever answered.  Waiting out WAIT for every remaining command wastes
# minutes per run, so notice it and stop.
DEAD = re.compile(r'username:|#process:|illegal process')
# `boo` (the last line of all.@/allx.@) powers the devices off and restarts
# the machine; in the emulator nothing comes back after that, so treat it as
# the end of the sequence rather than waiting WAIT seconds for a prompt.
REBOOT = re.compile(r'device "xd1" powered off')
def wait_for(rx, sec, st=0, dead=None, ask=False):
    rx = re.compile(rx) if isinstance(rx, str) else rx
    e = time.time() + sec
    answered = 0
    while time.time() < e:
        txt = bytes(buf[st:]).decode('latin1')   # NB: `s` is the pty slave fd
        if rx.search(txt): return True
        if dead is not None:
            d = dead.search(txt)
            if d: print('OS DIED (%s)' % d.group(0)); return False
            if REBOOT.search(txt):
                global rebooted
                pump(3.0); print('REBOOT (boo): sequence ends here'); rebooted = True; return True
        if ask and len(txt) != answered:
            tail = txt.rstrip('\r\n')
            if ASK.search(tail):                # `<name> ?`  -> y
                answered = len(txt); send('y')  # one answer per prompt
            elif re.search(r'password:\s*$', tail):   # `su` inside a script
                answered = len(txt); send(PASS)
        if p.poll() is not None:        # the VM died: stop, don't spin
            print('VM EXITED (code %s)' % p.returncode)
            return False
        pump(0.3)
    return False
# The console line goes through SIOqqBUS's small receive ring and the shell's
# line editor, which redraws per character; a whole line written in one burst
# is truncated at ~60 characters.  Pace it: GAP seconds per 8-byte chunk.
GAP = float(os.environ.get('GAP', '0.02'))
def send(t):
    b = t.encode() + b'\r'
    for i in range(0, len(b), 8):
        os.write(m, b[i:i + 8]); time.sleep(GAP)
rebooted = False
try:
    if not wait_for('username:', 180): print('NO LOGIN'); sys.exit(2)
    mk = len(buf); send(USER)
    if wait_for(re.compile(r'password:|' + PROMPT.pattern), 60, mk):
        if re.search(r'password:', bytes(buf[mk:]).decode('latin1')):
            send(PASS); wait_for(PROMPT, 60, len(buf))
    for c in CMDS:
        mk = len(buf); send(c); pump(1.0)
        if not wait_for(PROMPT, WAIT, mk, DEAD, YES) and DEAD.search(bytes(buf[mk:]).decode('latin1')):
            break                       # the OS is gone; the rest would time out
        if rebooted:
            break                       # `boo` ran: nothing answers any more
    time.sleep(1.0); p.terminate()
    try: p.wait(timeout=10)
    except Exception: p.kill()
finally:
    if p.poll() is None: p.kill()
    os.close(m); lf.close(); ERR.close()
    if TMP is not None:
        shutil.rmtree(TMP, ignore_errors=True)
t = open(LOG, 'rb').read().decode('latin1')
t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t); t = t.replace('\r', '\n')
print('\n'.join(l.rstrip() for l in t.split('\n') if l.strip())[-2500:])
