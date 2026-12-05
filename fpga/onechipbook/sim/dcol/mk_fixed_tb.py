#!/usr/bin/env python3
"""mk_fixed_tb.py -- a GHDL bench for SYS 12h / 13h, DOOM's FixedMul and FixedDiv
(2026-11-27, ROADMAP direction 6), in the OneChipBook/20K microcode. Writes
fixed_mem.vhdl (package dcol_mem, so tb_dcol.vhdl runs it unchanged: a warm-boot image
whose straight-line code pushes a, b, runs SYS 12h or 13h and stores the result at RES+k,
with timing marks between the groups, then flushes the data cache and halts) and
fixed_expect.txt. The reference is apps/doom/src/m_fixed.c's C, transcribed below with
C's 32-bit wrapping and C's abs (abs(MININT) = MININT); FixedMul is also checked against
the 64-bit formula it stands for.
"""
import random
M32 = 0xFFFFFFFF
MININT, MAXINT = -0x80000000, 0x7FFFFFFF
def s32(x):
    x &= M32
    return x - (1 << 32) if x & 0x80000000 else x

def fixedmul(a, b):                         # m_fixed.c FixedMul
    ah, bh = a >> 16, b >> 16
    al, bl = a & 0xFFFF, b & 0xFFFF
    r = s32(((ah * bh) << 16) + ah * bl + al * bh + ((al * bl) >> 16))
    assert r == s32((a * b) >> 16)          # = the 64-bit original
    return r

def cabs(x): return x if x >= 0 else s32(-x)
def fixeddiv(a, b):                         # m_fixed.c FixedDiv + FixedDiv2
    if (cabs(a) >> 14) >= cabs(b):
        return MININT if (a ^ b) < 0 else MAXINT
    neg = (a ^ b) < 0
    ua, ub = cabs(a), cabs(b)
    assert ub != 0
    if ua < 0: ua = MAXINT
    q, r = ua // ub, ua % ub
    for _ in range(16):
        q = (q << 1) & M32
        if r >= ub - r: r -= ub - r; q |= 1
        else: r += r
    return s32(-q) if neg else s32(q)

rnd = random.Random(1127)
def r32(): return s32(rnd.getrandbits(32))
SPECIAL = [0, 1, -1, 2, -2, 0x8000, -0x8000, 0xFFFF, -0xFFFF, 0x10000, -0x10000, 0x10001,
           0x7FFF0000, -0x7FFF0000, MAXINT, MININT, MININT + 1, 0x12345678, -0x12345678]
mul, div = [], []
for a in SPECIAL:
    for b in SPECIAL:
        mul.append((a, b))
        if not (a == MININT and b == 0): div.append((a, b))
for _ in range(150):
    mul.append((r32(), r32()))
    mul.append((s32(rnd.randrange(-1 << 22, 1 << 22)), s32(rnd.randrange(-1 << 22, 1 << 22))))
    mul.append((s32(rnd.randrange(-1 << 18, 1 << 18)), r32()))
for _ in range(120):
    div.append((r32(), r32()))
    b = s32(rnd.randrange(-1 << 22, 1 << 22)) or 1
    div.append((s32(rnd.randrange(-1 << 26, 1 << 26)), b))
    b = s32(rnd.randrange(1, 1 << 30)) * rnd.choice((1, -1))
    k = (cabs(b) << 14) + rnd.randrange(-3, 3)           # around the saturation edge
    if -0x80000000 <= k <= MAXINT: div.append((s32(k * rnd.choice((1, -1))), b))
CASES = [(0x12, a, b, fixedmul(a, b)) for a, b in mul] + [(0x13, a, b, fixeddiv(a, b)) for a, b in div]
NCASE = len(CASES)

NW = 16384 + 4096
F, P, G = 64, 16, 32
RES, MARK, SCRATCH = 0x3000, 0x2FFF, 16384
DEST = DEND = 0x3800                        # tb_dcol's destination dump: empty
assert RES + NCASE < DEST <= 0x3A00

code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
def mark(k): liw(MARK); liw(k); code.append(0x70)                 # STW 0: mem[MARK] := k
mark(0)
for k, (op, a, b, _) in enumerate(CASES):
    if k == len(mul): mark(1)
    liw(a); liw(b); code.extend([0xFC, op])                        # SYS 12h / 13h
    liw(RES + k); code.extend([0xF0, 0x70])                        # SWAP; STW 0
mark(2)
liw(SCRATCH); liw(0); liw(4096); code.append(0xC0)                 # MOVE: flush the cache
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])            # li0 SETM IDLE
while len(code) % 4: code.append(0)
assert F + len(code) // 4 < MARK, 'code too long'

# The process descriptor: G, L, PC, M, then S and H, the procedure stack: above the
# results here (tb_dcol's own image keeps its code below 400h, where its stack starts).
mem = {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x3A00, P+5: 0x3F00, G: F}
for i in range(0, len(code), 4):
    mem[F + i // 4] = int.from_bytes(bytes(code[i:i+4]), 'little')
with open('fixed_mem.vhdl', 'w') as fh:
    fh.write('library ieee; use ieee.std_logic_1164.all;\npackage dcol_mem is\n')
    fh.write('  constant NW : integer := %d;\n  constant NCASE : integer := %d;\n' % (NW, NCASE))
    fh.write('  constant RES : integer := %d;\n  constant MARK : integer := %d;\n' % (RES, MARK))
    fh.write('  constant DEST : integer := %d;\n  constant DEND : integer := %d;\n' % (DEST, DEND))
    fh.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    fh.write('  constant INIT : init_t(0 to %d) := (\n' % (NW - 1))
    fh.write(',\n'.join('    %d => x"%08X"' % (a, v & M32) for a, v in sorted(mem.items()) if v))
    fh.write(',\n    others => x"00000000");\nend dcol_mem;\n')
with open('fixed_expect.txt', 'w') as fh:
    for k, (op, a, b, want) in enumerate(CASES):
        fh.write('R %d %d %s %d %d\n' % (RES + k, want & M32, 'mul' if op == 0x12 else 'div', a, b))
    fh.write('N %d %d\n' % (len(mul), len(div)))
print(len(mul), 'FixedMul and', len(div), 'FixedDiv cases,', len(code), 'code bytes')
