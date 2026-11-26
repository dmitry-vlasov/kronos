#!/usr/bin/env python3
"""trimwad.py IN OUT [REGEX...] -- copy a WAD without the lumps whose names
match any REGEX (default: ^DP, the PC-speaker sounds linuxdoom never loads).
Excelsior's files end at 4 MB (1024 blocks of 4 KB); the shareware
doom1.wad 1.9 is 4,196,020 bytes = 1025 blocks.  Lump order is kept (the
S_START/F_START markers depend on it)."""
import re, struct, sys

def main():
    src, dst = sys.argv[1], sys.argv[2]
    pats = [re.compile(p) for p in (sys.argv[3:] or ['^DP'])]
    data = open(src, 'rb').read()
    ident, n, dirofs = struct.unpack_from('<4sii', data, 0)
    lumps = []
    for i in range(n):
        pos, size, name = struct.unpack_from('<ii8s', data, dirofs + 16 * i)
        name = name.rstrip(b'\0')
        if any(p.search(name.decode('latin-1')) for p in pats):
            continue
        lumps.append((name, data[pos:pos + size]))
    out = bytearray(12)
    dir_ = bytearray()
    for name, body in lumps:
        dir_ += struct.pack('<ii8s', len(out), len(body), name)
        out += body
        out += b'\0' * (-len(out) % 4)
    struct.pack_into('<4sii', out, 0, ident, len(lumps), len(out))
    out += dir_
    open(dst, 'wb').write(out)
    print('%s: %d -> %d lumps, %d -> %d bytes (%d blocks of 4 KB)'
          % (dst, n, len(lumps), len(data), len(out), (len(out) + 4095) // 4096))

main()
