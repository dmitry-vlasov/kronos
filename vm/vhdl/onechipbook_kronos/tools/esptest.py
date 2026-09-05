#!/usr/bin/env python3
"""Test the ESP SLIP router directly -- no slattach, no root, no kernel netdev.

  boot : watch at 74880 while you TOUCH ESP PIN 6 (RST) TO GND.
         The boot ROM banner names the boot mode:
           boot mode:(3,x) -> normal flash boot, the app runs
           boot mode:(1,x) -> UART bootloader, IO0 is still low
         Do NOT unplug USB to reset: it powers the ESP and owns the port.

  ping : build an ICMP echo to 192.168.240.1, SLIP-frame it, send it and
         wait for the reply. This is exactly what slattach+ping does, minus
         every moving part that is not the ESP itself.

    python3 esptest.py boot
    python3 esptest.py ping
"""
import sys, time, struct, serial, glob, os

# The CP2102's node moves (ttyUSB0 -> ttyUSB1 ...) whenever it re-enumerates,
# so find it rather than hardcoding.  Override with ESPPORT=/dev/ttyUSBn.
def find_port():
    p = os.environ.get("ESPPORT")
    if p: return p
    c = sorted(glob.glob("/dev/serial/by-id/*")) or sorted(glob.glob("/dev/ttyUSB*"))
    if not c:
        sys.exit("no serial adapter found: is the CP2102 plugged in?")
    return c[0]

PORT = find_port()
END, ESC, ESC_END, ESC_ESC = 0xC0, 0xDB, 0xDC, 0xDD
SRC, DST = "192.168.240.2", "192.168.240.1"

def open_port(baud):
    print(f"port: {PORT}", flush=True)
    s = serial.Serial(PORT, baud, timeout=0.3, rtscts=False, dsrdtr=False)
    s.setRTS(False); s.setDTR(False)          # never hold RST/IO0 down
    return s

def csum(b):
    if len(b) % 2: b += b"\0"
    t = sum(struct.unpack("!%dH" % (len(b)//2), b))
    while t >> 16: t = (t & 0xFFFF) + (t >> 16)
    return (~t) & 0xFFFF

def ip4(a): return bytes(int(x) for x in a.split("."))

def icmp_echo(seq):
    icmp = struct.pack("!BBHHH", 8, 0, 0, 0x1234, seq) + b"kronos-slip-test"
    icmp = icmp[:2] + struct.pack("!H", csum(icmp)) + icmp[4:]
    hdr = struct.pack("!BBHHHBBH", 0x45, 0, 20 + len(icmp), 0xABCD, 0, 64, 1, 0)
    hdr += ip4(SRC) + ip4(DST)
    hdr = hdr[:10] + struct.pack("!H", csum(hdr)) + hdr[12:]
    return hdr + icmp

def slip_wrap(p):
    out = bytearray([END])
    for b in p:
        if b == END:   out += bytes([ESC, ESC_END])
        elif b == ESC: out += bytes([ESC, ESC_ESC])
        else:          out.append(b)
    out.append(END)
    return bytes(out)

def slip_unwrap(buf):
    out, esc = bytearray(), False
    for b in buf:
        if esc:
            out.append(END if b == ESC_END else ESC if b == ESC_ESC else b); esc = False
        elif b == ESC: esc = True
        else: out.append(b)
    return bytes(out)

mode = sys.argv[1] if len(sys.argv) > 1 else "ping"

if mode == "boot":
    s = open_port(74880)
    print("Watching 74880 for 15s -- TOUCH ESP PIN 6 (RST) TO GND NOW.", flush=True)
    end, n = time.time() + 15, 0
    while time.time() < end:
        b = s.read(256)
        if b:
            n += len(b); sys.stdout.write(b.decode("latin1", "replace")); sys.stdout.flush()
    print(f"\n--- {n} bytes ---")
    if n == 0:
        print("No banner. Either RST never went low, or the module has no power.")
        print("Meter 3.3 V on ESP pin 8 against pin 1 before going further.")
else:
    s = open_port(115200)
    s.reset_input_buffer()
    for seq in range(1, 4):
        s.write(slip_wrap(icmp_echo(seq)))
        s.flush()
        print(f"sent echo seq={seq} to {DST} ({len(icmp_echo(seq))} byte IP packet)")
        buf, end = bytearray(), time.time() + 2
        while time.time() < end:
            buf += s.read(256)
            while END in buf:
                i = buf.index(END); frame, buf = bytes(buf[:i]), buf[i+1:]
                if not frame: continue
                p = slip_unwrap(frame)
                print(f"  <- {len(p)} bytes: {p[:20].hex(' ')}")
                if len(p) >= 28 and p[9] == 1 and p[20] == 0:
                    print("  *** ICMP ECHO REPLY -- the SLIP router is alive ***")
                    sys.exit(0)
        time.sleep(0.3)
    print("\nNo reply. The firmware is not answering on the SLIP interface.")
