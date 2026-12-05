#!/usr/bin/env python3
"""Boot the OS in the VM, run a benchmark, and keep the memory-access trace.

    ./trace_dry.py                       # runs `dry`, writes /tmp/dry_trace.bin
    CMD='dry' OUT=/tmp/dry.bin ./trace_dry.py

WHY. The FPGA cache work had exactly one real access trace -- a BOOT -- and a
boot streams once through 512 KB, so its misses are capacity misses. Modelling
an 8x bigger cache on it moved the miss rate by 0.00%. It cannot answer the
questions that matter for dhrystone (cache size, associativity, line length),
because dhrystone's working set is small and reused. This produces a trace of
the benchmark instead.

The VM records into a RING buffer and dumps the last N accesses when it is
stopped, so what survives is the benchmark's steady state, not the boot.

The console must be a PTY: the VM reads it with raw character reads, and a pipe
gives it nothing.
"""
import os
import pty
import re
import termios
import tty
import select
import signal
import subprocess
import sys
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))  # the repo
VM = os.path.join(ROOT, 'vm/int/build/kronos_vm')
DISKS = [os.path.join(ROOT, d) for d in ('xd0.dsk', 'xd1.dsk', 'xd2.dsk')]

CMD = os.environ.get('CMD', 'dry')
OUT = os.environ.get('OUT', '/tmp/dry_trace.bin')
RING = os.environ.get('RING', str(1 << 24))     # 16M accesses
BOOT_TIMEOUT = float(os.environ.get('BOOT_TIMEOUT', '120'))
RUN_TIMEOUT = float(os.environ.get('RUN_TIMEOUT', '900'))


def main():
    for d in DISKS:
        if not os.path.exists(d):
            print('missing disk image: %s' % d)
            return 1

    master, slave = pty.openpty()
    # RAW, or the line discipline rewrites what we send: with the default
    # settings ICRNL turns our CR into LF, and login.m's readstr loops
    # `UNTIL ch = ASCII.CR` -- so the name is never terminated, the 4-second
    # inter-key timeout fires, and the screen rolls. That looks exactly like a
    # rejected login and is not one. Canonical mode would also echo.
    tty.setraw(master)
    tty.setraw(slave)
    env = dict(os.environ,
               SDL_VIDEODRIVER='dummy',
               KRONOS_MEMTRACE=OUT,
               KRONOS_MEMTRACE_N=RING)
    p = subprocess.Popen([VM] + DISKS, stdin=slave, stdout=slave, stderr=None,
                         env=env, close_fds=True)
    os.close(slave)

    buf = bytearray()
    log = open('/tmp/trace_dry_console.log', 'wb')

    def pump(seconds):
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    return
                if chunk:
                    buf.extend(chunk)
                    log.write(chunk)
                    log.flush()
            if p.poll() is not None:
                return

    def wait_for(pattern, seconds, what):
        rx = re.compile(pattern)
        end = time.time() + seconds
        while time.time() < end:
            if rx.search(bytes(buf).decode('latin1')):
                return True
            pump(0.4)
        print('TIMEOUT waiting for %s' % what)
        return False

    def send(text):
        os.write(master, text.encode() + b'\r')

    try:
        print('booting the VM (headless)...')
        if not wait_for(r'username:', BOOT_TIMEOUT, 'the login prompt'):
            return 2
        print('login prompt reached; logging in as guest')
        send('guest')
        # The shell prompt carries the clock, e.g. "00:04 />"
        if not wait_for(r'\d\d:\d\d\s*/>', 60, 'the shell prompt'):
            return 3

        mark = len(buf)
        print('running "%s" -- this is what ends up in the trace' % CMD)
        send(CMD)

        # dry prints "This machine benchmarks at N drystones/second"
        end = time.time() + RUN_TIMEOUT
        done = False
        while time.time() < end and not done:
            pump(1.0)
            tail = bytes(buf[mark:]).decode('latin1')
            if re.search(r'benchmarks at\s+\d+', tail) or re.search(
                    r'\d\d:\d\d\s*/>\s*$', tail):
                done = True
        out = bytes(buf[mark:]).decode('latin1')
        for ln in [l.strip() for l in out.splitlines() if l.strip()][:12]:
            print('   | ' + ln)
        if not done:
            print('   (command did not clearly finish; tracing what we have)')

        # SIGTERM makes the VM dump the ring -- see memtrace in Memory.cpp.
        print('stopping the VM so it dumps the ring buffer...')
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(timeout=30)
        except subprocess.TimeoutExpired:
            p.kill()
    finally:
        if p.poll() is None:
            p.kill()
        os.close(master)
        log.close()

    if os.path.exists(OUT):
        n = os.path.getsize(OUT) // 4
        print('trace: %s -- %d accesses' % (OUT, n))
        return 0
    print('NO TRACE WRITTEN')
    return 4


if __name__ == '__main__':
    sys.exit(main())
