#!/usr/bin/env python3
"""mk_pscan_tb.py -- a GHDL bench for SYS 17h, R_DrawPlanes' column scan (2026-11-28, ROADMAP
direction 6), in the OneChipBook/20K microcode. Writes pscan_mem.vhdl (package dcol_mem, so
tb_dcol.vhdl runs it unchanged: a warm-boot image with byte arrays standing for visplanes'
top[] and bottom[], and straight-line code that pushes ptop, pbot, x, stop, t1, b1, runs
SYS 17h and stores the result at RES+k, with timing marks around the cases, then halts) and
pscan_expect.txt. The reference, as the VM's FC 17h and R_DrawPlanes' loop:

    while x <= stop and top[x] == t1 and bottom[x] == b1: x += 1
    -> x   (the first column that differs, or where the scan ended)
"""
import random
M32 = 0xFFFFFFFF
NW = 16384 + 4096
F, P, G = 64, 16, 32
MARK, ARR, RES = 0x0FFF, 0x1000, 0x3000
DEST = DEND = 0x3800

rnd = random.Random(1129)
mem = bytearray(NW * 4)
def runs(n):                                # top/bottom bytes in runs, as visplanes have
    t, b, out = rnd.randrange(256), rnd.randrange(256), []
    while len(out) < n:
        for _ in range(rnd.choice((1, 1, 2, 3, 4, 5, 7, 12, 40))):
            out.append((t, b))
        k = rnd.randrange(4)
        if k in (0, 2): t = (t + rnd.randrange(1, 256)) & 255     # top changes
        if k in (1, 2): b = (b + rnd.randrange(1, 256)) & 255     # bottom changes
        if k == 3: t = (t + rnd.randrange(1, 256)) & 255; b = (b + rnd.randrange(1, 256)) & 255
    return out[:n]
PLANES = []
base = 4 * ARR
for k in range(6):                          # 330 columns a plane, at assorted byte offsets
    pt = base + k % 4; pb = pt + 333 + (k * 3) % 4
    cols = runs(330)
    for x, (t, b) in enumerate(cols):
        mem[pt + x] = t; mem[pb + x] = b
    PLANES.append((pt, pb, cols))
    base = (pb + 340 + 3) & ~3

def pscan(pt, pb, x, stop, t1, b1):
    while stop - x >= 0 and mem[pt + x] == t1 and mem[pb + x] == b1:
        x += 1
    return x

cases = []
for pt, pb, cols in PLANES:
    stop = 321
    x = 1                                   # DOOM's walk: from minx, carrying the last column
    t1, b1 = cols[0]
    while x <= stop:
        cases.append((pt, pb, x, stop, t1, b1))
        x = pscan(pt, pb, x, stop, t1, b1)
        if x > stop: break
        t1, b1 = cols[x]; x += 1
cases += [(PLANES[0][0], PLANES[0][1], 50, 49, 0, 0),        # x > stop: x back
          (PLANES[0][0], PLANES[0][1], 49, 49) + PLANES[0][2][49],   # x = stop, equal: stop + 1
          (PLANES[1][0], PLANES[1][1], 10, 300, 999, 999),   # differs at once
          (PLANES[2][0], PLANES[2][1], 0, 0) + PLANES[2][2][0]]
NCASE = len(cases)
assert RES + NCASE < DEST

code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
def mark(k): liw(MARK); liw(k); code.append(0x70)                 # STW 0: mem[MARK] := k
mark(0)
for k, c in enumerate(cases):
    for v in c: liw(v)                                             # ptop pbot x stop t1 b1
    code.extend([0xFC, 0x17])                                      # SYS 17h
    liw(RES + k); code.extend([0xF0, 0x70])                        # SWAP; STW 0
mark(1)
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])            # li0 SETM IDLE
while len(code) % 4: code.append(0)
assert F + len(code) // 4 < MARK, 'code too long'

words = {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x3A00, P+5: 0x3F00, G: F}
for i in range(0, len(code), 4):
    words[F + i // 4] = int.from_bytes(bytes(code[i:i+4]), 'little')
for a in range(ARR, RES):
    v = int.from_bytes(mem[4*a:4*a+4], 'little')
    if v: words[a] = v
with open('pscan_mem.vhdl', 'w') as fh:
    fh.write('library ieee; use ieee.std_logic_1164.all;\npackage dcol_mem is\n')
    fh.write('  constant NW : integer := %d;\n  constant NCASE : integer := %d;\n' % (NW, NCASE))
    fh.write('  constant RES : integer := %d;\n  constant MARK : integer := %d;\n' % (RES, MARK))
    fh.write('  constant DEST : integer := %d;\n  constant DEND : integer := %d;\n' % (DEST, DEND))
    fh.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    fh.write('  constant INIT : init_t(0 to %d) := (\n' % (NW - 1))
    fh.write(',\n'.join('    %d => x"%08X"' % (a, v & M32) for a, v in sorted(words.items()) if v & M32))
    fh.write(',\n    others => x"00000000");\nend dcol_mem;\n')
cols_scanned = 0
with open('pscan_expect.txt', 'w') as fh:
    for k, (pt, pb, x, stop, t1, b1) in enumerate(cases):
        r = pscan(pt, pb, x, stop, t1, b1)
        cols_scanned += max(0, min(r, stop + 1) - x + 1)
        fh.write('R %d %d scan %d %d %d %d\n' % (RES + k, r, x, stop, t1, b1))
    fh.write('N %d %d\n' % (NCASE, cols_scanned))
print(NCASE, 'cases,', cols_scanned, 'columns looked at,', len(code), 'code bytes')
