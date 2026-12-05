#!/usr/bin/env python3
"""mk_quot_tb.py -- a GHDL bench for the QUOT (E3h) sub-operations of the OneChipBook/20K
microcode (2026-11-25). Writes quot_mem.vhdl (a warm-boot memory image: descriptor chain,
then straight-line code that runs each case and stores the result at RES+k, then halts) and
quot_expect.txt. Semantics = the 1987 microcode (fw/2.6ws/kr6main.mas :QUOT_1):
  0 SHRQ  x / 2^n, toward zero (n = count)      1 QUOT  x / y, toward zero
  2 ANDQ  x REM (m+1), m = 2^k-1 mask, sign of x 3 REM   x REM y, sign of x"""
import sys
M32 = 0xFFFFFFFF
def tz_div(a, b):
    q = abs(a) // abs(b); return q if (a >= 0) == (b > 0) else -q
def ref(op, a, b):
    if op == 0:
        if b >= 32: return 0
        return tz_div(a, 1 << b)
    if op == 1: return tz_div(a, b)
    if op == 2:
        r = (a & M32) & b
        if a < 0 and r != 0: r |= (~b) & M32
        return r - (1 << 32) if r & 0x80000000 else r
    if op == 3: return a - tz_div(a, b) * b
CASES = []
for a in (450, -450, 7, -7, 1, -1, 0, 0x7FFFFFFF, -0x80000000, 1000001, -1000001):
    for n in (0, 1, 2, 3, 5, 31):
        CASES.append((0, a, n))
    for m in (0, 1, 3, 7, 255):
        CASES.append((2, a, m))
    for y in (2, 3, -4, 7):
        CASES.append((1, a, y)); CASES.append((3, a, y))
RES = 0x800
code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
for k, (op, a, b) in enumerate(CASES):
    liw(RES + k); liw(a); liw(b); code.extend([0xE3, op, 0x70])   # STW 0: mem[adr]:=val
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])            # li0 SETM IDLE
while len(code) % 4: code.append(0)
F = 64; P = 16; G = 32
mem = {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x400, P+5: 0x700, G: F}
for i in range(0, len(code), 4):
    mem[F + i // 4] = int.from_bytes(bytes(code[i:i+4]), 'little')
assert F + len(code) // 4 < 0x400
with open('quot_mem.vhdl', 'w') as f:
    f.write('library ieee; use ieee.std_logic_1164.all;\npackage quot_mem is\n')
    f.write('  constant NCASE : integer := %d;\n  constant RES : integer := %d;\n' % (len(CASES), RES))
    f.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    f.write('  constant INIT : init_t(0 to 4095) := (\n')
    f.write(',\n'.join('    %d => x"%08X"' % (a, v) for a, v in sorted(mem.items())))
    f.write(',\n    others => x"00000000");\nend quot_mem;\n')
with open('quot_expect.txt', 'w') as f:
    for k, (op, a, b) in enumerate(CASES):
        f.write('%d %d %d %d %d\n' % (k, op, a, b, ref(op, a, b)))
print(len(CASES), 'cases,', len(code), 'code bytes')
