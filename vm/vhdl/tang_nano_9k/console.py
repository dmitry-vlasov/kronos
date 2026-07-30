#!/usr/bin/env python3
"""Two-way Kronos console for the Tang Nano 9K -- and it defends the port.

    ./console.py                          # attach interactively (57600, auto-detected port)
    ./console.py --flash impl/pnr/kronos9k_fixed.fs
                                          # program, then attach -- one process
                                          # owns the port throughout
    ./console.py --capture 60 --login guest   # SCRIPTED: auto-answer the prompt
    ./console.py --capture 90             # log only, no keyboard
    ./console.py --decode /tmp/kronos_boot.log     # analyse an old capture

THE INTERACTIVE SESSION IS A DUMB PIPE, ON PURPOSE
--------------------------------------------------
Attach and type. Nothing is injected, nothing is auto-answered, nothing is sent
that you did not type. That is not laziness -- every failure this tool has had
came from it trying to be clever with the login prompt:

  * --login waited to SEE `username:` before answering. With no boot delay that
    prompt is printed seconds after power-on, so attaching later matched nothing
    and the session hung forever, looking like dead hardware.
  * A CR poke "to wake it" submits an EMPTY username; login rejects it and
    roll()s ~52 newlines. Every 3 s that is 68 prompts in 20 s -- measured --
    and no window left to type in.
  * A blind username send then fought whatever the human was typing.

So --login and --poke now apply to SCRIPTED runs only (--capture/--send), where
there is no human to do the typing. Interactively they are ignored.

TO QUIT: **Ctrl-]**  (or three fast Ctrl-C presses). Ctrl-C alone cannot quit:
raw mode is the whole point -- every key must reach the board -- so 03h is
forwarded to the OS as a break instead of raising SIGINT here. If a session is
ever killed outright and your shell is left in raw mode, `stty sane` fixes it.

WHY THIS EXISTS RATHER THAN `stty` + `cat`
------------------------------------------
ModemManager runs on this machine, and programming the board re-enumerates the
FT2232, so MM re-probes the device and reconfigures the port -- landing in the
gap between `stty` exiting and `cat` opening it. The result is a capture sampled
at twice the board's rate, which reads as a broken board:

    e6 80 98 80 7e 98 f8 98 ...     every byte has b0 = 0 and bits in pairs

That signature is arithmetic, not opinion: b0 always 0, then b1=b2, b3=b4,
b5=b6, is what a receiver at exactly twice the sender's rate produces. It cost
two sessions and was once dismissed as "not half-rate". So this tool sets the
line in the same process that reads it, holds the port open, re-asserts the
settings while running, and REPORTS if it catches something changing them.

Permanent fix, one time:

    echo 'ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6010", ENV{ID_MM_DEVICE_IGNORE}="1"' \\
      | sudo tee /etc/udev/rules.d/99-tangnano-no-mm.rules
    sudo udevadm control --reload-rules && sudo udevadm trigger

WHAT THE OS EXPECTS FROM THE KEYBOARD  (excelsior/src/sys/util/major/login.m,
sys/lib/Keyboard.d)
-----------------------------------------------------------------------------
  * Enter is CR (0Dh)          -- readstr loops `UNTIL ch = ASCII.CR`
  * Backspace is ^H (08h)      -- `key.back = 010c`; a Linux terminal sends DEL
                                  (7Fh) for that key, so it is translated here
  * ESC (1Bh) ABORTS the line
  * there is a FOUR SECOND inter-key timeout (`key.wait(4000)`). Pause longer
    than that mid-word and the read aborts and rolls the screen -- which looks
    like a rejected login but is a timeout. Type the name briskly.
  * an account whose password field is empty logs straight in (`u.pass=""`)
"""
import argparse
import fcntl
import glob
import os
import select
import subprocess
import sys
import termios
import time
import tty

# 28800 is here for diagnosis: if a capture shows the 2x-oversampling signature
# at 57600, reading at 28800 tells you whether the BOARD is transmitting at half
# rate (it decodes cleanly) or something else is wrong (it does not).
BAUDS = {9600: termios.B9600, 14400: termios.B14400, 19200: termios.B19200,
         28800: termios.B28800, 38400: termios.B38400, 57600: termios.B57600,
         115200: termios.B115200, 230400: termios.B230400}

# Ctrl-] quits, the telnet convention. Ctrl-C cannot: raw mode exists precisely
# so that every key reaches the board, which means 03h is forwarded as a break
# rather than raising SIGINT. But Ctrl-C is what everyone reaches for first, so
# THREE of them in quick succession is accepted as an escape hatch -- a single
# one still goes to the OS, which is where it belongs.
QUIT = 0x1D        # Ctrl-]
INTR = 0x03        # Ctrl-C
PANIC_N = 3        # consecutive Ctrl-C presses that mean "let me out"
PANIC_WINDOW = 2.0 # seconds
DEL, BS = 0x7f, 0x08


def apply_line(fd, baud):
    """8N1, raw, no flow control, non-blocking reads.

    Applies a DIFFERENT speed first, then the wanted one. That is not
    superstition: if another process (ModemManager, probing the FT2232 after
    programming re-enumerates it) opens the port, sets its own rate and closes
    again, the ftdi_sio hardware divisor can be left where IT put it while this
    tty's termios still reports ours. Re-setting the same value is then a no-op
    to the driver -- nothing is reprogrammed -- and the port keeps receiving at
    the other rate. That is exactly the failure this tool kept detecting as
    "2x oversampled" while its own speed guard, reading termios, saw nothing
    wrong. Forcing an actual change guarantees the divisor is rewritten.
    """
    # Set a DIFFERENT speed first, then the wanted one. Re-applying an
    # unchanged value is a no-op to ftdi_sio -- the divisor is not rewritten --
    # so after something else (ModemManager, probing the FT2232 that
    # programming just re-enumerated) has moved it, asking for the same rate
    # again changes nothing. Forcing a real change rewrites it.
    if baud != 9600:
        b = termios.tcgetattr(fd)
        b[4] = b[5] = termios.B9600
        termios.tcsetattr(fd, termios.TCSANOW, b)

    a = termios.tcgetattr(fd)
    a[0] = termios.IGNBRK
    a[1] = 0
    a[2] = termios.CLOCAL | termios.CREAD | termios.CS8
    a[3] = 0
    a[4] = a[5] = BAUDS[baud]
    a[6] = list(a[6])
    a[6][termios.VMIN] = 0
    a[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, a)



def send_slow(fd, payload, gap=0.006):
    """Write a command one byte at a time.

    The board drops serial input while it is busy with its own console or disk
    I/O, so a burst written in one go loses its leading characters -- "cp
    kc.cod /bin/kc.cod" arrived as "n/kc.cod". A few milliseconds between
    characters is enough, and it is what vm/uart/dhrytime.py already does.
    """
    for b in payload:
        os.write(fd, bytes([b]))
        time.sleep(gap)


def paired_bit_check(data):
    """Detect a 2x-oversampled capture (see the module docstring)."""
    if len(data) < 8:
        return None
    ok = all((b & 1) == 0
             and ((b >> 1) & 1) == ((b >> 2) & 1)
             and ((b >> 3) & 1) == ((b >> 4) & 1)
             and ((b >> 5) & 1) == ((b >> 6) & 1)
             for b in data)
    return 2 if ok else None


def redecode_2x(data):
    """Undo 2x oversampling. BEST EFFORT AND USUALLY PARTIAL: the receiver
    reports bytes, not timing, so the idle gaps between transmitted bytes are
    not in the capture. Enough survives to confirm the diagnosis; re-capture
    rather than reading this as the message."""
    bits = []
    for b in data:
        bits.append(0)
        bits.extend((b >> i) & 1 for i in range(8))
        bits.append(1)
    best = b''
    score = lambda s: sum(1 for c in s if 32 <= c < 127 or c in (10, 13))
    for phase in (0, 1):
        half, out, i = bits[phase::2], bytearray(), 0
        while i < len(half) - 9:
            if half[i] == 0 and half[i + 9] == 1:
                out.append(sum(half[i + 1 + k] << k for k in range(8)))
                i += 10
            else:
                i += 1
        if score(out) > score(best):
            best = bytes(out)
    return best


def printable(data):
    return ''.join(chr(c) if 32 <= c < 127 or c in (10, 13) else '.' for c in data)


def find_serial_port():
    """Locate the board's UART bridge under /dev/ttyUSBx without a fixed name.

    Programming (or just replugging) the Tang Nano 9K re-enumerates its
    FT2232H, and the kernel does not promise which interface lands on which
    ttyUSB number next time -- ttyUSB1 today can be ttyUSB0 tomorrow. The
    chip itself is stable: VID 0403 PID 6010, two interfaces, where interface
    0 is the JTAG side openFPGALoader drives and interface 1 is the UART.
    So instead of guessing a device node, walk /dev/ttyUSB* back to their USB
    interface, keep the ones on that chip, and take the highest interface
    number.
    """
    import glob
    import re
    candidates = []
    for path in sorted(glob.glob('/sys/class/tty/ttyUSB*')):
        name = os.path.basename(path)
        real = os.path.realpath(os.path.join(path, 'device'))
        # The interface number is in the path itself as the N of ":1.N" -- e.g.
        # .../3-2.4:1.1/ttyUSB1. Reading bInterfaceNumber from the walked-up
        # directory did NOT work here (it came back empty), which left the old
        # version sorting on '' and picking the right port only because "ttyUSB1"
        # sorts after "ttyUSB0". That is luck, not detection.
        m = re.search(r':\d+\.(\d+)', real)
        iface = int(m.group(1)) if m else -1
        d, vendor, product = real, None, None
        for _ in range(6):
            vf, pf = os.path.join(d, 'idVendor'), os.path.join(d, 'idProduct')
            if os.path.exists(vf) and os.path.exists(pf):
                vendor = open(vf).read().strip()
                product = open(pf).read().strip()
                break
            nd = os.path.dirname(d)
            if nd == d:
                break
            d = nd
        if vendor == '0403' and product == '6010':
            candidates.append((iface, name))
    if not candidates:
        return None
    # Interface 0 is the JTAG channel openFPGALoader drives; interface 1 is the
    # UART. Highest wins.
    candidates.sort()
    return '/dev/' + candidates[-1][1]


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--port', default=os.environ.get('PORT'),
                   help='serial device; default: auto-detect the board '
                        '(FTDI FT2232, VID 0403 PID 6010) under /dev/ttyUSB*')
    p.add_argument('--baud', type=int, default=57600, choices=sorted(BAUDS))
    p.add_argument('--log', default='/tmp/kronos_boot.log')
    p.add_argument('--flash', metavar='BITSTREAM',
                   help='program this bitstream with the port already open')
    p.add_argument('--flash-mode', choices=('sram', 'flash'), default='sram')
    p.add_argument('--login', metavar='NAME',
                   help='SCRIPTED RUNS ONLY (--capture/--send): answer the'
                        ' username prompt. Ignored in an interactive session,'
                        ' where you simply type.')
    p.add_argument('--password', metavar='PASS',
                   help='send PASS when a password: prompt appears')
    p.add_argument('--send', metavar='TEXT',
                   help='send TEXT (plus CR) once, after --send-delay')
    p.add_argument('--send-delay', type=float, default=1.0)
    p.add_argument('--poke', action='store_true',
                   help='send a CR every 3s while silent (wakes a blocked SHELL,'
                        ' but WRECKS the login prompt -- see the note in main)')
    p.add_argument('--no-poke', action='store_true',
                   help=argparse.SUPPRESS)   # accepted, now the default
    p.add_argument('--no-lock', action='store_true',
                   help='attach even if another process already holds the port')
    p.add_argument('--capture', type=float, metavar='SECONDS',
                   help='log for SECONDS and exit; do not take the keyboard')
    p.add_argument('--decode', metavar='FILE', help='analyse an old capture')
    # Ctrl-] is the telnet convention, but on a non-US layout the ']' key may
    # not produce 1Dh at all, which leaves no way out except killing the
    # process. So the key is selectable: --quit-key '^X', or a hex byte.
    p.add_argument('--quit-key', default='^]', metavar='KEY',
                   help="key that detaches, as ^X or a hex byte (default ^])")
    args = p.parse_args()

    if args.decode:
        data = open(args.decode, 'rb').read()
        print('--- as captured (%d bytes) ---' % len(data))
        print(printable(data))
        if paired_bit_check(data) == 2:
            print('\n*** 2x OVERSAMPLED: the host read at twice the board rate.')
            print('    Re-capture with this tool; the recovery below is partial')
            print('    because the idle gaps between bytes were never recorded.')
            print(printable(redecode_2x(data)))
        return 0

    quit_byte = QUIT
    qk = args.quit_key.strip()
    if len(qk) == 2 and qk[0] == '^':
        quit_byte = ord(qk[1].upper()) ^ 0x40      # ^A -> 01h, ^] -> 1Dh
    elif qk:
        try:
            quit_byte = int(qk, 16) & 0xFF
        except ValueError:
            print('cannot parse --quit-key %r; using ^]' % qk)

    interactive = args.capture is None and sys.stdin.isatty()

    if args.port is None:
        args.port = find_serial_port()
        if args.port is None:
            print('no Tang Nano 9K found under /dev/ttyUSB* '
                  '(looked for FTDI VID 0403 PID 6010) -- is it plugged in? '
                  'pass --port explicitly to override.', file=sys.stderr)
            return 1
        print('auto-detected port: %s' % args.port, file=sys.stderr)

    try:
        fd = os.open(args.port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError as e:
        print('cannot open %s: %s' % (args.port, e), file=sys.stderr)
        return 1

    # REFUSE TO BE THE SECOND READER ON THIS PORT.
    #
    # Two processes reading one tty do not each get a copy -- the kernel hands
    # each byte to whoever reads first, so BOTH get a random subset and neither
    # can tell. That is not a subtle failure: an `ls` on the board printed its
    # summary line and the filenames went to a background capture, leaving the
    # interactive session showing a bare "4746151" and looking like a corrupted
    # filesystem. Hours went into that. A stray CR from the second process also
    # types into the first one's shell.
    #
    # flock is advisory and per-open-file, released automatically on exit, so a
    # crashed session never leaves the port locked.
    if not args.no_lock:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            holders = []
            for pd in glob.glob('/proc/[0-9]*'):
                try:
                    for f in glob.glob(pd + '/fd/*'):
                        if os.readlink(f) == args.port:
                            pid = os.path.basename(pd)
                            cmd = open(pd + '/cmdline').read().replace('\0', ' ')
                            holders.append('%s (%s)' % (pid, cmd.strip()))
                            break
                except OSError:
                    continue
            print('%s is already in use by: %s'
                  % (args.port, ', '.join(holders) or 'another process'),
                  file=sys.stderr)
            print('Two readers on one tty SPLIT the bytes between them and'
                  ' corrupt both views. Close the other session, or pass'
                  ' --no-lock if you truly want that.', file=sys.stderr)
            os.close(fd)
            return 1
    saved_stdin = None
    buf, stolen = bytearray(), 0
    intr_times = []            # timestamps of recent Ctrl-C presses
    pending = []                      # [(pattern, bytes_to_send), ...]
    if args.login:
        pending.append((b'username:', args.login.encode() + b'\r'))
    if args.password:
        pending.append((b'password:', args.password.encode() + b'\r'))

    try:
        apply_line(fd, args.baud)
        want = BAUDS[args.baud]

        if args.flash:
            cmd = ['openFPGALoader', '-b', 'tangnano9k']
            if args.flash_mode == 'flash':
                cmd.append('-f')
            cmd.append(args.flash)
            print('programming %s (%s) with the port held open...'
                  % (args.flash, args.flash_mode))
            r = subprocess.run(cmd, stdout=subprocess.DEVNULL)
            if r.returncode != 0:
                print('PROGRAMMING FAILED', file=sys.stderr)
                return 1
            # RE-ASSERT THE LINE, REPEATEDLY, NOW.
            #
            # Programming re-enumerates the FT2232, so ModemManager probes the
            # device and reprograms the port AFTER apply_line() ran above. The
            # damage is invisible to the periodic guard below: MM leaves this
            # tty's termios reading 57600 while the ftdi_sio divisor is at its
            # rate, and re-setting an unchanged value is a no-op to the driver.
            # The result is a capture at exactly twice the board's rate --
            # which is what this tool kept detecting and blaming on the board.
            #
            # This is safe here and nowhere else: BOOT_DELAY_S holds the CPU in
            # reset for ~5 s after programming, so the board is silent and
            # forcing the divisor cannot corrupt a byte in flight.
            # Programming re-enumerates the FT2232, and ModemManager then
            # probes the device and reconfigures the port -- AFTER apply_line()
            # ran. Whether it wins is a race, which is why the same command
            # gave clean text one run and a 2x-oversampled capture the next.
            # Wait for the churn to settle, THEN force the divisor. This is
            # only safe because BOOT_DELAY_S holds the CPU in reset meanwhile,
            # so nothing is being transmitted -- and it is why that hold needs
            # to be longer than this wait.
            print('waiting for USB re-enumeration to settle...')
            for _ in range(12):
                time.sleep(0.5)
                apply_line(fd, args.baud)
            print('line forced to %d; the CPU runs shortly\n' % args.baud)

        if interactive:
            print('--- attached to %s at %d 8N1. ---' % (args.port, args.baud))
            print('--- TO QUIT: Ctrl-%s   (or press Ctrl-C three times fast)'
                  % chr(quit_byte ^ 0x40))
            print('--- a single Ctrl-C is sent to the OS, not to this program')
            print('--- Enter sends CR, Backspace sends ^H, ESC aborts a line.')
            print('--- Type briskly: the login prompt times out after 4 s'
                  ' between keys.\n')
            saved_stdin = termios.tcgetattr(sys.stdin.fileno())
            tty.setraw(sys.stdin.fileno())
        else:
            print('capturing %gs on %s at %d -> %s\n'
                  % (args.capture, args.port, args.baud, args.log))

        # Silence is a legitimate state here and it looks exactly like a hung
        # program, so say something. The CPU is held in reset until the SD boot
        # sector loads (cpu_reset <= ... or not boot_done), so a card that does
        # not answer produces a board that never speaks at all.
        last_rx = time.time()
        next_note = 8.0

        deadline = None if interactive else time.time() + args.capture
        sent_plain = args.send is None
        started, next_guard = time.time(), 0.0
        # POKING IS OFF BY DEFAULT, AND THE COMMENT THAT USED TO BE HERE WAS
        # WRONG. It claimed "a bare CR is safe: at the login prompt it just
        # redraws the line." It does not.
        #
        # login.m's readstr() treats CR as END OF INPUT, so a bare CR submits an
        # EMPTY username. login rejects it and calls roll(), which prints
        # tty.state^.lines+1 newlines -- ~52 on the OS's assumed 50-line screen
        # -- and re-prompts. Measured on hardware: ~53 newlines, a 0x0F and
        # "username: ", 68 times in 20 seconds. Poking every 3 s therefore
        # hammers the login prompt into an unusable scroll and the user cannot
        # type into it at all. It made a working board worse.
        #
        # It IS genuinely useful against a blocked SHELL: after "Loaded OK" the
        # OS blocks reading the console before printing `username:`, so nothing
        # arrives until something is sent, while --login waits to SEE
        # `username:` first -- a deadlock that once got misdiagnosed as a
        # corrupt SD card, a cache bug and a PLL that would not lock. Hence
        # --poke, opt-in, for that case only.
        #
        # For login, --login is the right tool: it sends the whole line at once
        # and cannot trip the 4 s inter-key timeout.
        next_poke = time.time() + 2.0
        next_force = time.time() + 1.0
        # BLIND LOGIN -- send the username without waiting to SEE the prompt.
        #
        # With no boot delay the board prints its banner and `username: ` within
        # a couple of seconds of power-on and then goes SILENT, waiting. Attach
        # after that and there is nothing left to match on, so --login waits for
        # a prompt that has already gone and the session hangs forever. That is
        # the same deadlock as before; removing the CR poke brought it back.
        #
        # The answer is not a bare CR -- that submits an EMPTY username and
        # triggers login's roll() (see the note above). Send the REAL username
        # instead: if the board is sitting at the prompt it logs straight in, and
        # if it is at a shell it costs one "no such entry". Twice, then stop, so
        # a genuinely dead board is never spammed.
        next_blind = time.time() + 3.0
        blind_left = 2
        ever_rx = False

        while deadline is None or time.time() < deadline:
            now = time.time()
            if now >= next_guard:
                # Catch another process changing the line under us, rather than
                # assuming it did or did not.
                if termios.tcgetattr(fd)[5] != want:
                    stolen += 1
                    apply_line(fd, args.baud)
                next_guard = now + 0.5

            # ...but the guard above CANNOT see the failure that matters.
            #
            # Re-powering the board re-enumerates the FT2232, ModemManager then
            # probes it, reprograms the ftdi_sio divisor and closes -- AFTER
            # apply_line() ran. It leaves this tty's termios still reporting
            # 57600 while the hardware is at its rate, so the comparison above
            # finds nothing wrong and we receive nothing at all. That is exactly
            # why attaching right after a power-cycle got silence, while
            # quitting and re-attaching worked: by the second run MM had given
            # up. Re-applying the same value is a no-op to the driver, so the
            # only cure is to FORCE a real change (apply_line sets a different
            # speed first).
            #
            # Only while NOTHING has ever arrived: forcing the divisor while
            # bytes are in flight would corrupt them, and if we are receiving
            # then the rate is already right by definition.
            if not ever_rx and now >= next_force:
                apply_line(fd, args.baud)
                next_force = now + 2.0

            if not sent_plain and now - started >= args.send_delay:
                send_slow(fd, args.send.encode() + b'\r')
                sent_plain = True

            # Wake a console that is blocked reading, before concluding anything
            # is wrong. Only while NOTHING has ever arrived.
            if not ever_rx and args.poke and now >= next_poke:
                os.write(fd, b'\r')
                next_poke = now + 3.0

            # Nothing heard and a username to offer: offer it unprompted.
            # AUTOMATION ONLY -- never in an interactive session, where the
            # human types and this would just fight them.
            if (not interactive and pending and not ever_rx and blind_left > 0
                    and now >= next_blind):
                send_slow(fd, pending[0][1])
                pending.pop(0)
                blind_left -= 1
                next_blind = now + 6.0
                print('\r\n[no prompt seen -- sent the username blind, in case'
                      ' it was printed before this attached]\r', file=sys.stderr)

            watch = [fd] + ([sys.stdin.fileno()] if interactive else [])
            r, _, _ = select.select(watch, [], [], 0.2)

            if not buf and time.time() - last_rx > next_note:
                print('\r\n[nothing received after %.0fs. If the board is at'
                      ' the login prompt it is WAITING and silent by design --'
                      ' just type. (--poke sends a CR, but that submits an EMPTY'
                      ' username and makes login unusable; use --login NAME.)'
                      '\r\n   Read LED4 FIRST:'
                      '\r\n   LED4 lit  = the CPU is HELD IN RESET and never ran'
                      ' (PLL lock / boot / hold), not a card fault'
                      '\r\n   LED5 lit  = a console byte WAS sent, so the board'
                      ' is fine and the fault is host-side (port/baud/cable)'
                      '\r\n   LED0 = PSRAM ok   LED1 = boot sector loaded  '
                      ' LED2 = SD FAILED   LED3 = a disk op happened]\r'
                      % (time.time() - last_rx), file=sys.stderr)
                next_note += 15.0

            if fd in r:
                # select() can report readable and the read still return EAGAIN
                # on a non-blocking tty -- treat it as "nothing yet", not a
                # crash.
                try:
                    chunk = os.read(fd, 65536)
                except BlockingIOError:
                    chunk = b''
                except OSError:
                    break
                if chunk:
                    last_rx = time.time()
                    ever_rx = True
                    buf.extend(chunk)
                    if interactive:
                        # Pass bytes through untouched so the OS's ANSI escapes
                        # render in the user's terminal.
                        os.write(sys.stdout.fileno(), chunk)
                    else:
                        sys.stdout.write(printable(chunk))
                        sys.stdout.flush()
                    # Auto-answers: match against the tail of everything seen.
                    # AUTOMATION ONLY, for the same reason as the blind send.
                    for i, (pat, payload) in (
                            enumerate(list(pending)) if not interactive else ()):
                        if pat in bytes(buf[-200:]).lower():
                            time.sleep(0.15)          # let the prompt settle
                            send_slow(fd, payload)
                            pending.pop(i)
                            break

            if interactive and sys.stdin.fileno() in r:
                try:
                    keys = os.read(sys.stdin.fileno(), 1024)
                except BlockingIOError:
                    keys = b''
                    continue
                if not keys or quit_byte in keys:
                    break
                for _ in range(keys.count(INTR)):
                    intr_times.append(time.time())
                intr_times = [t for t in intr_times
                              if time.time() - t < PANIC_WINDOW]
                if len(intr_times) >= PANIC_N:
                    print('\r\n--- three Ctrl-C: detaching (Ctrl-] is the'
                          ' proper way) ---')
                    break
                # A Linux terminal sends DEL for the Backspace key; the OS
                # wants ^H (Keyboard.back = 010c).
                os.write(fd, keys.replace(bytes([DEL]), bytes([BS])))
    finally:
        if saved_stdin is not None:
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, saved_stdin)
        os.close(fd)

    if buf:
        open(args.log, 'wb').write(bytes(buf))
    print('\n\n=== %d bytes -> %s ===' % (len(buf), args.log))
    if stolen:
        print('*** another process changed the port speed %d time(s) during'
              ' this session -- see the udev rule in this file\'s header ***'
              % stolen)
    if buf and paired_bit_check(buf) == 2:
        print('*** this capture is 2x oversampled -- the host was reading at'
              ' twice the board rate ***')
    elif not buf:
        print('nothing received. LED0 = PSRAM calibrated, LED1 = boot sector'
              ' loaded, LED2 = SD failed.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
