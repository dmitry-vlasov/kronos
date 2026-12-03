#!/usr/bin/env python3
# Full-system reproduction image for the 20K boot sim: a real MBR with
# P1 -> xd0 (the boot volume) at sector 64 and P2 -> xd1 (the SYSTEM
# volume) right behind it, so the KERNEL can mount its root and load
# drivers -- the phase where the burst-era images die on silicon
# (2026-12-02). Output: xd0full.dec, SECTORS = 43324.
import sys

BASE0, XD0_SECS = 64, 1580
xd0 = open("../../../../xd0.dsk", "rb").read()
xd1 = open("../../../../xd1.dsk", "rb").read()
assert len(xd0) == XD0_SECS * 512
XD1_SECS = len(xd1) // 512
BASE1 = BASE0 + XD0_SECS                     # 1644
SECTORS = BASE1 + XD1_SECS                   # 43324

img = bytearray(SECTORS * 512)
img[BASE0*512 : BASE0*512 + len(xd0)] = xd0
img[BASE1*512 : BASE1*512 + len(xd1)] = xd1

def entry(off, ptype, start, count):
    img[off+4]         = ptype
    img[off+8:off+12]  = start.to_bytes(4, "little")
    img[off+12:off+16] = count.to_bytes(4, "little")

entry(446,      0xDA, BASE0, XD0_SECS)   # P1 -> unit 0 (boot loader)
entry(446 + 16, 0xDA, BASE1, XD1_SECS)   # P2 -> unit 1 (OS/root = xd1)
img[510], img[511] = 0x55, 0xAA

out = sys.argv[1] if len(sys.argv) > 1 else "xd0full.dec"
with open(out, "w") as f:
    f.write("\n".join(str(b) for b in img))
print(f"wrote {out}: {SECTORS} sectors, xd0 at {BASE0}, xd1 at {BASE1}")
