#!/usr/bin/env python3
"""mk_fp_tb.py -- like mk_quot_tb.py, for the float instructions 98h-9Fh (FADD FSUB FMUL FDIV
FCMP FABS FNEG FFCT 0/1). Writes quot_mem.vhdl + quot_expect.txt (the bench is the same).
Reference = the VM (vm/int/src/VM.cpp): IEEE single, C semantics (FFCT 1 = (int)f, truncation;
FCMP pushes nothing itself in the VM -- not tested here)."""
import struct, math
M32 = 0xFFFFFFFF
def f2i(x): return struct.unpack('<i', struct.pack('<f', x))[0]
def i2f(i): return struct.unpack('<f', struct.pack('<i', i))[0]
def r32(x): return struct.unpack('<f', struct.pack('<f', x))[0]
vals = [0.0, 1.0, -1.0, 0.5, 1.5, -2.5, 3.0, 10.0, 100.25, -1000.75, 12345.678, 1e6, -1e6,
        16777216.0, 3.0e7, -3.0e7, 1e9, 2.1e9, 1e10, -1e10, 1e-3, 3.14159265]
CASES = []   # (code bytes after operands, operands, expected int)
for a in vals:                                     # FFCT 1: trunc
    if abs(a) < 2**31: CASES.append(([0x9F, 1], [f2i(a)], int(a), 'TRUNC %r' % a))
for bits, name in ((f2i(3e9),'3e9'), (f2i(-3e9),'-3e9'), (f2i(1e20),'1e20'), (0x7F800000,'inf'),
                   (0xFF800000-(1<<32),'-inf'), (0x7FC00000,'nan'), (0x7F7FFFFF,'maxfloat'), (1,'denorm')):
    CASES.append(([0x9F, 1], [bits], 0, 'TRUNC-EDGE %s' % name))
for n in (0, 1, -1, 7, 100, -12345, 1 << 20, 16777217, 1 << 30, -(1 << 31), 0x7FFFFFFF):
    CASES.append(([0x9F, 0], [n], f2i(r32(float(n))), 'FLOAT %d' % n))
pairs = [(1.0, 2.0), (3.5, -1.25), (100.0, 0.001), (1e6, 1e-6), (-7.0, 2.0), (12345.678, 9.0),
         (1e10, 3.0), (0.1, 0.2), (2.0, 0.5)]
for a, b in pairs:
    CASES.append(([0x98], [f2i(a), f2i(b)], f2i(r32(r32(a) + r32(b))), 'FADD %r %r' % (a, b)))
    CASES.append(([0x99], [f2i(a), f2i(b)], f2i(r32(r32(a) - r32(b))), 'FSUB %r %r' % (a, b)))
    CASES.append(([0x9A], [f2i(a), f2i(b)], f2i(r32(r32(a) * r32(b))), 'FMUL %r %r' % (a, b)))
    CASES.append(([0x9B], [f2i(a), f2i(b)], f2i(r32(r32(a) / r32(b))), 'FDIV %r %r' % (a, b)))
for a in vals[:10]:
    CASES.append(([0x9D], [f2i(a)], f2i(abs(r32(a))), 'FABS %r' % a))
    CASES.append(([0x9E], [f2i(a)], f2i(-r32(a)) if a != 0 else f2i(-0.0), 'FNEG %r' % a))
CMP = []   # FCMP: (a, b) -> lt then gt, two result words
for a, b in ((2500.12, 16000.0), (2500.12, -16000.0), (-16000.0, 2500.12), (1940.38, 1940.38),
             (0.0, -16000.0), (0.0, 16000.0), (-1.5, -2.5), (-2.5, -1.5), (0.0, -0.0), (1e-3, 0.0),
             (-3.0e7, 3.0e7), (16000.0, 16000.01)):
    CMP.append((a, b))
for a in (2500.12, 1940.38, 0.0, -16000.0, 16000.0, 1e-3, -0.01):
    CASES.append(([0x99], [f2i(a), f2i(0.01)], f2i(r32(r32(a) - r32(0.01))), 'FSUB %r 0.01' % a))
    CASES.append(([0x98], [f2i(a), f2i(0.01)], f2i(r32(r32(a) + r32(0.01))), 'FADD %r 0.01' % a))
RES = 0x800
code = []
def liw(v): code.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
for k, (ops, args, exp, name) in enumerate(CASES):
    liw(RES + k)
    for v in args: liw(v)
    code.extend(ops + [0x70])
for a, b in CMP:
    k = len(CASES)
    liw(f2i(a)); liw(f2i(b)); code.append(0x9C)
    liw(RES + k); code.extend([0xF0, 0x70])          # lt (top): SWAP, STW
    liw(RES + k + 1); code.extend([0xF0, 0x70])      # gt
    ra, rb = r32(a), r32(b)
    CASES.append(([], [], int(ra < rb), 'FCMP-LT %r %r' % (a, b)))
    CASES.append(([], [], int(ra > rb), 'FCMP-GT %r %r' % (a, b)))
code.extend([0x00, 0x83, 0x87, 0x00, 0x00, 0x00, 0x00])
while len(code) % 4: code.append(0)
F = 64; P = 16; G = 32
mem = {0: P, P: G, P+1: 0, P+2: 0, P+3: 0, P+4: 0x400, P+5: 0x700, G: F}
for i in range(0, len(code), 4):
    mem[F + i // 4] = int.from_bytes(bytes(code[i:i+4]), 'little')
assert F + len(code) // 4 < 0x400, len(code)
with open('quot_mem.vhdl', 'w') as f:
    f.write('library ieee; use ieee.std_logic_1164.all;\npackage quot_mem is\n')
    f.write('  constant NCASE : integer := %d;\n  constant RES : integer := %d;\n' % (len(CASES), RES))
    f.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    f.write('  constant INIT : init_t(0 to 4095) := (\n')
    f.write(',\n'.join('    %d => x"%08X"' % (a, v) for a, v in sorted(mem.items())))
    f.write(',\n    others => x"00000000");\nend quot_mem;\n')
with open('fp_expect.txt', 'w') as f:
    for k, (ops, args, exp, name) in enumerate(CASES):
        f.write('%d\t%d\t%s\n' % (k, exp, name))
print(len(CASES), 'cases,', len(code), 'code bytes')
