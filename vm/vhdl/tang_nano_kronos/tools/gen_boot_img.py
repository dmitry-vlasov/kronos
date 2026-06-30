#!/usr/bin/env python3
# Generate boot.img (the boot sector image to dd onto the microSD) from BootROM.vhdl.
# boot.img = the first 512 words of the boot, little-endian (sectors 0..3).
# Usage: python3 gen_boot_img.py [BootROM.vhdl] [boot.img]
import re, struct, sys

src = sys.argv[1] if len(sys.argv) > 1 else "../src/BootROM.vhdl"
out = sys.argv[2] if len(sys.argv) > 2 else "boot.img"

words = [0] * 512
for m in re.finditer(r'(\d+)\s*=>\s*X"([0-9A-Fa-f]{8})"', open(src).read()):
    i = int(m.group(1))
    if i < 512:
        words[i] = int(m.group(2), 16)

img = b''.join(struct.pack('<I', w) for w in words)   # 2048 bytes, little-endian
open(out, 'wb').write(img)
print("wrote %s: %d bytes (word0=0x%08X, word6=0x%08X, word433/F=0x%08X)"
      % (out, len(img), words[0], words[6], words[433]))
