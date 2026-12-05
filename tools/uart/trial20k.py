#!/usr/bin/env python3
"""One trial on the 20K with the port held open for the whole run.
  trial.py STEP...   steps:
    rx:DEST:FILE    rx3 transfer of FILE to DEST (protocol of tools/uart/rx3send.py)
    cmd:TEXT        run a shell command, wait for the prompt (timeout 20 s)
    cat             cat /usr1/kb/kbnet.m; reports OK or HANG (then ^C)
    dsk             print the hardware disk report (Ctrl-])
Prints one line per step. Log of everything received: $LOG (default trial.log)."""
import os, sys, termios, select, time, re
PORT = os.environ.get("PORT", "/dev/serial/by-id/usb-SIPEED_20K_s_FRIEND_2023030621-if01-port0")
GAP = float(os.environ.get("GAP", "0.0006"))
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0; a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = a[5] = termios.B57600; a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
log = open(os.environ.get("LOG", "trial.log"), "ab")
PROMPT = re.compile(r"\d\d:\d\d \S+ ! ")

def rd(t=0.2):
    if select.select([fd], [], [], t)[0]:
        d = os.read(fd, 65536); buf.extend(d); log.write(d); log.flush()
def wait_re(p, tmo, start):
    rx = re.compile(p); e = time.time() + tmo
    while time.time() < e:
        m = rx.search(bytes(buf[start:]).decode("latin1"))
        if m: return m
        rd()
    return None
def slow(b):
    for x in b: os.write(fd, bytes([x])); time.sleep(0.02)
def blast(b):
    off = 0
    while off < len(b): os.write(fd, b[off:off+32]); off += 32; time.sleep(32 * GAP)
def text(start): return bytes(buf[start:]).decode("latin1")
def clean(s): return re.sub(r"\x1b\[[0-9;]*[A-Za-z@]", "", s).replace("\r", "")

def cmd(t, tmo=20):
    mark = len(buf); slow(t.encode() + b"\r")
    m = wait_re(PROMPT.pattern, tmo, mark + len(t))
    return m is not None, clean(text(mark))

def rx(dest, f):
    data = open(f, "rb").read(); mark = len(buf)
    slow(("/usr1/c/rx3 " + dest + "\r").encode())
    if not wait_re(r"rx3: ready|create failed", 10, mark): return "no ready"
    if "create failed" in text(mark): return "create failed"
    time.sleep(0.3); slow(str(len(data)).encode() + b"\n")
    pos = 0
    while pos < len(data):
        if not wait_re(r"go\r?\n", 60, mark): return "no go at %d" % pos
        mark = len(buf); ch = data[pos:pos+32000]; time.sleep(0.25); blast(ch)
        m = wait_re(r"cs (-?\d+)\r?\n|TRAP[^\r\n]*", 40, mark)
        if not m: return "silent after chunk"
        if "TRAP" in m.group(0): return m.group(0)
        mark = len(buf)
        if int(m.group(1)) != sum(ch) % 65521:
            os.write(fd, b"\x03"); wait_re(PROMPT.pattern, 5, mark); return "bad cs (broke)"
        os.write(fd, b"k"); pos += len(ch)
    m = wait_re(r"rx3: (\d+) bytes sum (\d+)", 30, mark)
    wait_re(PROMPT.pattern, 10, mark)
    return "MATCH" if m and int(m.group(2)) == sum(data) % 65521 else "MISMATCH"

def dsk():
    mark = len(buf); os.write(fd, b"\x1d"); m = wait_re(r"DSK[^\r\n]*\r?\n", 3, mark)
    return m.group(0).strip() if m else "no report"

rd(0.5); os.write(fd, b"\r"); wait_re(PROMPT.pattern, 5, 0)
for step in sys.argv[1:]:
    kind, _, rest = step.partition(":")
    if kind == "rx":
        d, _, f = rest.partition(":"); r = rx(d, f)
    elif kind == "cmd":
        ok, out = cmd(rest); r = ("ok " if ok else "NO PROMPT ") + repr(out.strip()[-120:])
    elif kind == "cat":
        ok, out = cmd("cat /usr1/kb/kbnet.m", 15)
        r = "OK" if ok and "END kbnet." in out else "HANG " + dsk()
        if not ok:
            mark = len(buf); os.write(fd, b"\x03"); wait_re(PROMPT.pattern, 5, mark)
    elif kind == "dsk":
        r = dsk()
    print("%-28s %s" % (step[:28], r), flush=True)
os.close(fd)
