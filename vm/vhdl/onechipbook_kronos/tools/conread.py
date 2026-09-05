#!/usr/bin/env python3
"""Stream the OneChipBook console. Default 57600 (rtc_probe / the OS console);
pass a baud for anything else. slattach must not be holding the port.

    python3 conread.py            # 57600, 15 s
    python3 conread.py 115200 30
"""
import sys, time, glob, os, serial
baud = int(sys.argv[1]) if len(sys.argv) > 1 else 57600
secs = int(sys.argv[2]) if len(sys.argv) > 2 else 15
c = sorted(glob.glob("/dev/serial/by-id/*")) or sorted(glob.glob("/dev/ttyUSB*"))
if not c: sys.exit("no serial adapter found")
port = os.environ.get("ESPPORT", c[0])
print(f"reading {port} at {baud} for {secs}s\n", flush=True)
s = serial.Serial(port, baud, timeout=0.3, rtscts=False, dsrdtr=False)
s.setRTS(False); s.setDTR(False)
end, n = time.time() + secs, 0
while time.time() < end:
    b = s.read(512)
    if b:
        n += len(b)
        sys.stdout.write(b.decode("latin1", "replace")); sys.stdout.flush()
print(f"\n--- {n} bytes ---")
if n == 0:
    print("Nothing. Check: slattach not running, baud correct, DB9 pin 2 -> adapter RX.")
