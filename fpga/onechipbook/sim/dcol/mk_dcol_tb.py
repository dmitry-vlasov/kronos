#!/usr/bin/env python3
"""mk_dcol_tb.py -- a GHDL bench for SYS 10h / 11h, DOOM's column and span (2026-11-27,
ROADMAP direction 6), in the OneChipBook/20K microcode. Writes dcol_mem.vhdl (a warm-boot
memory image: descriptor chain, colormaps, a texture, a 64x64 flat, parameter blocks, a
prefilled destination area, and straight-line code that runs each case between two
timing marks, then halts) and dcol_expect.txt (every destination word afterwards, and the
sentinel each case must leave on the E-stack). The reference is the VM's FC 10h / 11h
(vm/int/src/VM.cpp), transcribed below.

    column: {dest, n, frac, step, source, colormap, stride}
        n x: byte[dest] = byte[(colormap & ~3) + byte[source + ((frac >> 16) & 127)]]
             dest += stride; frac += step
    span:   {dest, n, xfrac, yfrac, xstep, ystep, source, colormap}
        n x: spot = ((yfrac >> 16) & 63) * 64 + ((xfrac >> 16) & 63)
             byte[dest] = byte[(colormap & ~3) + byte[(source & ~3) + spot]]
             dest += 1; xfrac += xstep; yfrac += ystep
    fuzz (SYS 15h, 2026-11-28): dest, n, colormap, table, pos, size, stride on the E-stack
        n x: byte[dest] = byte[(colormap & ~3) + byte[dest + table[pos]]]
             pos += 1, 0 at size; dest += stride
        pushes pos (stored into the destination area's last words, so the word-by-word
        comparison checks it too)
"""
import random
M32 = 0xFFFFFFFF
NW = 16384 + 4096                           # words of memory in the bench
DEND = 16384                                # the destination area ends here; then SCRATCH
F, P, G = 64, 16, 32                        # code, process descriptor, globals
MARK, RES = 0x7FF, 0x780                    # timing marks, sentinels
CMAP0, CMAP1, TEX, BLK, FLAT, DEST = 0x800, 0x840, 0x880, 0x8C0, 0xC00, 0x1000
FZT64, FZT320 = 0xB00, 0xB40                # fuzz tables: DOOM's pattern of +-stride
PRES = DEND - 16                            # the fuzz cases' returned pos (in the dest area)
FUZZ = [1,-1,1,-1,1,1,-1,1,1,-1,1,1,1,-1,1,1,1,-1,-1,-1,-1,1,-1,-1,1,1,1,1,-1,1,-1,1,1,-1,
        -1,1,1,-1,-1,-1,-1,1,1,1,1,-1,1,1,-1,1]          # r_draw.c's fuzzoffset / FUZZOFF
SCRATCH = DEND                              # the flush's MOVE writes here (not compared)

mem = bytearray(NW * 4)                     # the byte view (byte 0 = bits 7..0)
def wset(a, v): mem[4*a:4*a+4] = (v & M32).to_bytes(4, 'little')
def wget(a): return int.from_bytes(mem[4*a:4*a+4], 'little')

for i in range(256):
    mem[4*CMAP0 + i] = (i * 7 + 3) & 255
    mem[4*CMAP1 + i] = 255 - i
for j in range(256):
    mem[4*TEX + j] = (j * 13 + 5) & 255
for s in range(4096):
    mem[4*FLAT + s] = (s * 29 + (s >> 6) * 7 + 11) & 255
for a in range(DEST, DEND):
    wset(a, 0xA5000000 | (a * 0x9E37) & 0xFFFFFF)
for i, f in enumerate(FUZZ):
    wset(FZT64 + i, 64 * f)
    wset(FZT320 + i, 320 * f)

rnd = random.Random(27)
CASES = []                                  # (sub-op, block fields)
nxt = [4 * DEST]
def region(nbytes, off):                    # a fresh destination area, `off` bytes in
    base = (nxt[0] + 3) & ~3
    nxt[0] = base + nbytes + off + 8
    return base + off
def col(n, frac, step, soff, cmap, stride, off):
    CASES.append((0x10, [region((max(n, 1) - 1) * stride + 1, off), n, frac & M32, step & M32,
                         4 * TEX + soff, cmap, stride]))
def col14(n, frac, step, soff, cmap, stride, off):   # SYS 14h: the same, on the E-stack
    CASES.append((0x14, [region((max(n, 1) - 1) * stride + 1, off), n, frac & M32, step & M32,
                         4 * TEX + soff, cmap, stride]))
nfz = [0]
def fuzz(n, pos, cmap, stride, off):        # a row of margin above (the first read)
    t = FZT64 if stride == 64 else FZT320
    CASES.append((0x15, [region((max(n, 1) + 1) * stride + 1, off + stride), n, cmap, t, pos,
                         len(FUZZ), stride, PRES + nfz[0]]))
    nfz[0] += 1
def span(n, xf, yf, xs, ys, src, cmap, off):
    CASES.append((0x11, [region(max(n, 1), off), n, xf & M32, yf & M32, xs & M32, ys & M32, src, cmap]))

col(1, 0, 1 << 16, 0, 4 * CMAP0, 320, 0)
col(12, -(5 << 16) - 0x8000, 0xC000, 3, 4 * CMAP1, 320, 1)
col(37, (120 << 16) + 0x1234, (3 << 16) + 0x4321, 1, 4 * CMAP0 + 2, 64, 3)     # colormap & ~3
col(0, 0, 1 << 16, 0, 4 * CMAP0, 64, 2)                                         # n = 0: nothing
col(150, 0x12345, 0x9000, 2, 4 * CMAP0, 64, 0)                                  # timing
col(9, -0x7FFF0000, -0x2F000, 0, 4 * CMAP1, 320, 2)                             # negative step
col14(1, 0, 1 << 16, 0, 4 * CMAP0, 320, 3)
col14(23, (7 << 16) + 0x777, 0x18000, 2, 4 * CMAP1 + 1, 320, 2)                 # colormap & ~3
col14(0, 0, 1 << 16, 0, 4 * CMAP0, 320, 1)                                      # n = 0: nothing
col14(120, -0x31234, 0xA000, 1, 4 * CMAP0, 64, 0)                               # timing
span(1, 0, 0, 1 << 16, 1 << 16, 4 * FLAT, 4 * CMAP0, 0)
span(70, (10 << 16) + 0x8000, (60 << 16) + 0x1111, 0x14000, 0x9000, 4 * FLAT, 4 * CMAP1, 2)
span(33, -(3 << 16), -(70 << 16) - 0x4444, -0x23456, -0x10001, 4 * FLAT + 1, 4 * CMAP0 + 3, 1)
span(0, 0, 0, 1 << 16, 1 << 16, 4 * FLAT, 4 * CMAP0, 3)                         # n = 0
span(320, rnd.getrandbits(32), rnd.getrandbits(32), rnd.getrandbits(20) - (1 << 19),
     rnd.getrandbits(20) - (1 << 19), 4 * FLAT, 4 * CMAP1, 3)                   # timing
fuzz(1, 0, 4 * CMAP0, 64, 1)
fuzz(37, 13, 4 * CMAP1 + 2, 64, 3)                                             # colormap & ~3; pos wraps
fuzz(0, 7, 4 * CMAP0, 64, 2)                                                    # n = 0: pos back
fuzz(120, 45, 4 * CMAP0, 64, 0)                                                 # timing; wraps twice
fuzz(12, 49, 4 * CMAP1, 320, 2)                                                 # DOOM's stride; wraps at once
print('dest bytes used', nxt[0] - 4 * DEST, 'of', 4 * (PRES - DEST))
assert nxt[0] < 4 * PRES, 'destination area too small'
assert len(CASES) <= 32

for k, (op, f) in enumerate(CASES):         # the blocks, then the reference run
    for i, v in enumerate(f):
        wset(BLK + 8 * k + i, v)
def run(op, f):
    if op == 0x15:
        dest, n, cmap, table, pos, size, stride, pres = f
        cmap &= ~3
        for _ in range(n):
            off = wget(table + pos); off = off - (1 << 32) if off & 0x80000000 else off
            mem[dest] = mem[cmap + mem[(dest + off) & M32]]
            pos += 1
            if pos == size: pos = 0
            dest = (dest + stride) & M32
        wset(pres, pos)
    elif op in (0x10, 0x14):
        dest, n, frac, step, src, cmap, stride = f
        cmap &= ~3
        for _ in range(n):
            mem[dest] = mem[cmap + mem[src + ((frac >> 16) & 127)]]
            dest = (dest + stride) & M32; frac = (frac + step) & M32
    else:
        dest, n, xf, yf, xs, ys, src, cmap = f
        src &= ~3; cmap &= ~3
        for _ in range(n):
            spot = ((yf >> 16) & 63) * 64 + ((xf >> 16) & 63)
            mem[dest] = mem[cmap + mem[src + spot]]
            dest += 1; xf = (xf + xs) & M32; yf = (yf + ys) & M32
init = bytes(mem)
for op, f in CASES:
    run(op, f)

code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
# the mark goes to an ALIAS of MARK (word-address bit 19: the bench decodes 15 bits) that
# no cache keeps -- the 20K's write-back cache (run_dcol.sh CORE=20k, RAM top 2 x 64K words)
# would hold a store to MARK itself and the bench would never see it; the OneChipBook's
# writes every store through anyway (2026-11-29)
MARK_ALIAS = 1 << 19
def mark(k): liw(MARK | MARK_ALIAS); liw(k); code.append(0x70)    # STW 0: mem[MARK] := k
for k, (op, f) in enumerate(CASES):
    mark(k)
    liw(0x5A5A0000 + k)                                            # the sentinel
    if op == 0x14:
        for v in f: liw(v)                                         # SYS 14h: on the stack
    elif op == 0x15:
        for v in f[:7]: liw(v)                                     # SYS 15h: on the stack
    else:
        liw(BLK + 8 * k)                                           # SYS 10h / 11h: a block
    code.extend([0xFC, op])
    if op == 0x15:
        liw(f[7]); code.extend([0xF0, 0x70])                       # the returned pos
    liw(RES + k); code.extend([0xF0, 0x70])                        # SWAP; STW 0: RES+k := top
mark(len(CASES))
# The core's data cache is write-back, 2 ways x 256 one-word lines: dirty destination words
# reach the bench's memory only when evicted. One MOVE of 4096 words from 0 to SCRATCH
# puts 16 new tags into every set, so every dirty line is written back before the dump.
liw(SCRATCH); liw(0); liw(4096); code.append(0xC0)                 # MOVE: 16 new tags a set
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])            # li0 SETM IDLE
while len(code) % 4: code.append(0)
assert F + len(code) // 4 < 0x400, 'code too long'

out = bytearray(init)
def oset(a, v): out[4*a:4*a+4] = (v & M32).to_bytes(4, 'little')
for a, v in {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x400, P+5: 0x700, G: F}.items():
    oset(a, v)
for i in range(0, len(code), 4):
    oset(F + i // 4, int.from_bytes(bytes(code[i:i+4]), 'little'))
with open('dcol_mem.vhdl', 'w') as fh:
    fh.write('library ieee; use ieee.std_logic_1164.all;\npackage dcol_mem is\n')
    fh.write('  constant NW : integer := %d;\n  constant NCASE : integer := %d;\n' % (NW, len(CASES)))
    fh.write('  constant RES : integer := %d;\n  constant MARK : integer := %d;\n' % (RES, MARK))
    fh.write('  constant DEST : integer := %d;\n  constant DEND : integer := %d;\n' % (DEST, DEND))
    fh.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    fh.write('  constant INIT : init_t(0 to %d) := (\n' % (NW - 1))
    words = [(a, int.from_bytes(out[4*a:4*a+4], 'little')) for a in range(NW)]
    fh.write(',\n'.join('    %d => x"%08X"' % (a, v) for a, v in words if v))
    fh.write(',\n    others => x"00000000");\nend dcol_mem;\n')
with open('dcol_expect.txt', 'w') as fh:
    for k in range(len(CASES)):
        fh.write('R %d %d\n' % (RES + k, 0x5A5A0000 + k))
    for a in range(DEST, DEND):
        fh.write('D %d %d\n' % (a, wget(a)))
    for k, (op, f) in enumerate(CASES):
        fh.write('C %d %s %d\n' % (k, {0x10: 'col', 0x14: 'c14', 0x11: 'span', 0x15: 'fuzz'}[op], f[1]))
print(len(CASES), 'cases,', len(code), 'code bytes, destination bytes used', nxt[0] - 4 * DEST)
