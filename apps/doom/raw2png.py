#!/usr/bin/env python3
"""raw2png.py IN.raw OUT.png [SCALE] -- a frame dumped by the Kronos i_video.c
(`-dump N`): 768 bytes of palette (gamma applied) + 320x200 palette indices."""
import struct, sys, zlib

def main():
    raw = open(sys.argv[1], 'rb').read()
    scale = int(sys.argv[3]) if len(sys.argv) > 3 else 2
    pal, pix = raw[:768], raw[768:768 + 64000]
    W, H = 320 * scale, 200 * scale
    rows = bytearray()
    for y in range(200):
        line = bytearray()
        for x in range(320):
            i = pix[y * 320 + x] * 3
            line += pal[i:i + 3] * scale
        for _ in range(scale):
            rows += b'\0' + line
    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 2, 0, 0, 0)) \
        + chunk(b'IDAT', zlib.compress(bytes(rows), 9)) + chunk(b'IEND', b'')
    open(sys.argv[2], 'wb').write(png)

main()
