#!/usr/bin/env python3
"""mk_wcol_tb.py -- a GHDL bench for SYS 16h, R_RenderSegLoop's texture column and light
(2026-11-28, ROADMAP direction 6), in the OneChipBook/20K microcode. Writes wcol_mem.vhdl
(package dcol_mem, so tb_dcol.vhdl runs it unchanged: a warm-boot image whose straight-line
code pushes rw_offset, walllights, rw_scale, finetangent, sum, rw_distance, runs SYS 16h and
stores the three results at RES+3k.., with timing marks around the cases, then halts) and
wcol_expect.txt. The reference is apps/doom/src/r_segs.c's C, transcribed below:

    angle  = sum >> 19                                  (angle_t: logical)
    tc     = (rw_offset - FixedMul(finetangent[angle], rw_distance)) >> 16
    index  = rw_scale >> 12, as unsigned; >= 48 -> 47
    cmap   = walllights[index]
    q, r   = MAXINT / rw_scale, MAXINT - q * rw_scale   (truncating)
    iscale = 2q + (r >= rw_scale - r - 1)               (signed compare)

with C's 32-bit wrapping; FixedMul = the 64-bit floor(a * b / 2^16), low 32 bits (SYS 12h).
rw_scale = MININT is left out: the Kronos division (div) cannot take a divisor of 2^31 and
traps 41h there in the C as well; DOOM's rw_scale is >= 256.
"""
import random
M32 = 0xFFFFFFFF
MININT, MAXINT = -0x80000000, 0x7FFFFFFF
def s32(x):
    x &= M32
    return x - (1 << 32) if x & 0x80000000 else x

NW = 16384 + 4096
F, P, G = 64, 16, 32
MARK, WL, FT, RES = 0x0FFF, 0x0F00, 0x1000, 0x3000
DEST = DEND = 0x3800                        # tb_dcol's destination dump: empty

rnd = random.Random(1128)
FTV = [s32(rnd.getrandbits(32)) for _ in range(8192)]
for i, v in enumerate((0, 1, -1, MAXINT, MININT, 0x10000, -0x10000, 0x7FFF0000)):
    FTV[i * 1000 + 7] = v                   # extremes at a few angles
WLV = [rnd.getrandbits(32) for _ in range(48)]

def fixedmul(a, b): return s32((a * b) >> 16)
def wcol(off, wl, scale, ft, sm, dist):
    ang = (sm & M32) >> 19
    fm = fixedmul(FTV[ang], dist)
    tc = s32(off - fm) >> 16
    index = (s32(scale) >> 12) & M32
    if index >= 48: index = 47
    cmap = WLV[index]
    q = abs(MAXINT) // abs(scale)
    if scale < 0: q = -q
    r = s32(MAXINT - q * scale)
    b = s32(scale - r - 1)
    isc = (2 * q + (1 if r >= b else 0)) & M32
    return [tc & M32, cmap & M32, isc]

SCALES = [1, 2, 3, 255, 256, 257, 4095, 4096, 4097, 0x10000, 0x2FFFF, 0x30000, 0x30001,
          0x3FFFFF, 0x400000, 0x12345, MAXINT, MAXINT - 1, 0x40000000, -1, -2, -4096,
          -0x30000, -0x12345, MININT + 1]
cases = []
for sc in SCALES:
    cases.append((s32(rnd.getrandbits(32)), sc, rnd.getrandbits(32), s32(rnd.getrandbits(32))))
for _ in range(70):                         # DOOM's ranges
    cases.append((s32(rnd.randrange(-1 << 30, 1 << 30)), rnd.randrange(256, 1 << 22),
                  rnd.getrandbits(32), s32(rnd.randrange(-1 << 24, 1 << 24))))
for _ in range(25):                         # anything
    sc = s32(rnd.getrandbits(32)) or 1
    if sc == MININT: sc = 1
    cases.append((s32(rnd.getrandbits(32)), sc, rnd.getrandbits(32), s32(rnd.getrandbits(32))))
for ang in (7, 1007, 3007, 7007):           # the extreme tangents
    cases.append((s32(rnd.getrandbits(32)), rnd.randrange(256, 1 << 22), ang << 19,
                  s32(rnd.getrandbits(32))))
NCASE = len(cases)
assert RES + 3 * NCASE < DEST

code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
def mark(k): liw(MARK); liw(k); code.append(0x70)                 # STW 0: mem[MARK] := k
want = []
mark(0)
for k, (off, sc, sm, dist) in enumerate(cases):
    for v in (off, WL, sc, FT, sm, dist): liw(v)
    code.extend([0xFC, 0x16])                                      # SYS 16h
    for j in (2, 1, 0):                                            # iscale, cmap, tc
        liw(RES + 3 * k + j); code.extend([0xF0, 0x70])            # SWAP; STW 0
    want.append(wcol(off, WL, sc, FT, sm, dist))
mark(1)
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])            # li0 SETM IDLE
while len(code) % 4: code.append(0)
assert F + len(code) // 4 < WL, 'code too long'

mem = {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x3A00, P+5: 0x3F00, G: F}
for i in range(0, len(code), 4):
    mem[F + i // 4] = int.from_bytes(bytes(code[i:i+4]), 'little')
for i, v in enumerate(WLV): mem[WL + i] = v
for i, v in enumerate(FTV): mem[FT + i] = v & M32
with open('wcol_mem.vhdl', 'w') as fh:
    fh.write('library ieee; use ieee.std_logic_1164.all;\npackage dcol_mem is\n')
    fh.write('  constant NW : integer := %d;\n  constant NCASE : integer := %d;\n' % (NW, 3 * NCASE))
    fh.write('  constant RES : integer := %d;\n  constant MARK : integer := %d;\n' % (RES, MARK))
    fh.write('  constant DEST : integer := %d;\n  constant DEND : integer := %d;\n' % (DEST, DEND))
    fh.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    fh.write('  constant INIT : init_t(0 to %d) := (\n' % (NW - 1))
    fh.write(',\n'.join('    %d => x"%08X"' % (a, v & M32) for a, v in sorted(mem.items()) if v & M32))
    fh.write(',\n    others => x"00000000");\nend dcol_mem;\n')
with open('wcol_expect.txt', 'w') as fh:
    for k, (off, sc, sm, dist) in enumerate(cases):
        for j, nm in enumerate(('tc', 'cmap', 'iscale')):
            fh.write('R %d %d %s %d %d %d %d\n' % (RES + 3 * k + j, want[k][j], nm, off, sc, sm & M32, dist))
    fh.write('N %d\n' % NCASE)
print(NCASE, 'cases,', len(code), 'code bytes')
