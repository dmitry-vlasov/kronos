#!/usr/bin/env python3
"""Send a large TEXT file to the board's `rx3` v3 bulk receiver
(per-chunk checksum + retry + board-side flush).
  PORT=.. CONTENT_FILE=set.mm DEST=/usr1/c2/set.mm [GAP=0.0002] python3 rx3send.py
GAP paces 32-byte bursts (~1/GAP B/s). Retries absorb residual loss."""
import os, sys, termios, select, time, re
PORT = os.environ.get("PORT") or sorted(__import__("glob").glob("/dev/ttyUSB*"))[0]
CF = os.environ["CONTENT_FILE"]; DEST = os.environ["DEST"]
GAP = float(os.environ.get("GAP", "0.0002"))
PAUSE = float(os.environ.get("PAUSE", "0.25"))   # before each chunk
CHUNK = 32000
MAXRETRY = 8
CONTENT = open(CF, "rb").read()
fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY)
a = termios.tcgetattr(fd)
a[0] = termios.IGNBRK; a[1] = 0
a[2] = termios.CLOCAL | termios.CREAD | termios.CS8; a[3] = 0
a[4] = termios.B57600; a[5] = termios.B57600
a[6][termios.VMIN] = 0; a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
buf = bytearray()
def rd(t=0.2):
    r, _, _ = select.select([fd], [], [], t)
    if r: buf.extend(os.read(fd, 65536))
def wait_re(pattern, tmo, start):
    rx = re.compile(pattern)
    e = time.time() + tmo
    while time.time() < e:
        m = rx.search(bytes(buf[start:]).decode("latin1"))
        if m: return m
        rd()
    return None
def slow(b):
    for x in b: os.write(fd, bytes([x])); time.sleep(0.02)
def blast(b):
    if GAP > 0:
        off = 0
        while off < len(b):
            os.write(fd, b[off:off+32]); off += 32
            time.sleep(32 * GAP)
    else:
        off = 0
        while off < len(b):
            off += os.write(fd, b[off:off+4096])
rd(0.5); os.write(fd, b"\r"); rd(1.0); buf.clear()
slow(("rx3 " + DEST + "\r").encode())
if not wait_re(r"rx3: ready", 10, 0):
    print("ERR: rx3 never became ready"); os.close(fd); sys.exit(1)
time.sleep(0.3)
slow(str(len(CONTENT)).encode() + b"\n")
t0 = time.time(); pos = 0; nchunk = 0; retries = 0; mark = len(buf)
while pos < len(CONTENT):
    if not wait_re(r"go", 90, mark):
        print("ERR: no 'go' at pos %d" % pos); os.close(fd); sys.exit(1)
    mark = len(buf)
    chunk = CONTENT[pos:pos+CHUNK]
    want = sum(chunk) % 65521
    tries = 0
    while True:
        time.sleep(PAUSE)         # let the board reach key.read
        blast(chunk)
        m = wait_re(r"cs (-?\d+)\r?\n", 30, mark)   # \r?: console lines end CR LF
        if os.environ.get("DEBUG"):        # DEBUG=1: show what the board answered
            print("CS-REPLY:", repr(bytes(buf[mark:])[-200:]), "want", want, flush=True)
        mark = len(buf)
        if m and int(m.group(1)) == want:
            os.write(fd, b"k"); break
        tries += 1; retries += 1
        got = m.group(1) if m else "none"
        if tries >= MAXRETRY:
            print("ERR: chunk at pos %d failed %d times (last cs=%s, want %d)"
                  % (pos, tries, got, want)); os.close(fd); sys.exit(1)
        os.write(fd, b"r")
        if not wait_re(r"go", 30, mark):     # board re-announces the chunk
            print("ERR: no 'go' after retry at pos %d" % pos)
            if os.environ.get("DEBUG"): print("BOARD:", repr(bytes(buf[-600:])))
            os.close(fd); sys.exit(1)
        mark = len(buf)
    pos += len(chunk); nchunk += 1
    if nchunk % 10 == 0:
        el = time.time() - t0
        print("  %d/%d bytes, %d retries (%.0f B/s, %.1f min)"
              % (pos, len(CONTENT), retries, pos/el, el/60), flush=True)
wait_re(r"rx3:", 60, mark)
quiet = 0
while quiet < 8:                    # drain COMPLETELY before parsing --
    n = len(buf); rd(0.25)          # matching early once truncated "62843"
    quiet = quiet + 1 if len(buf) == n else 0
os.close(fd)
m = re.search(r"rx3: (\d+) bytes sum (\d+)", bytes(buf).decode("latin1"))
hs = sum(CONTENT) % 65521
print("RESULT:", m.group(0) if m else "NO REPORT")
print("host: %d bytes sum %d, %d chunk retries" % (len(CONTENT), hs, retries))
ok = m and int(m.group(1)) == len(CONTENT) and int(m.group(2)) == hs
print("MATCH" if ok else "MISMATCH")
print("elapsed: %.1f min" % ((time.time() - t0) / 60))
sys.exit(0 if ok else 2)
