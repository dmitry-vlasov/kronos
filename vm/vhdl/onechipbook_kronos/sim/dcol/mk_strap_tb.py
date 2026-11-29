#!/usr/bin/env python3
"""mk_strap_tb.py -- a GHDL bench for the S > H check (trap 40h), the stack-limit trap
(2026-11-29: the Tang Nano 20K's core moved the check onto registers -- for an S LOADED
from memory a cycle later -- tang_nano_20k/src/DataStorage.vhdl). Writes strap_mem.vhdl
(package dcol_mem, so tb_dcol.vhdl runs it) and strap_expect.txt. run_strap.sh runs it on
several cores and compares the whole low memory between them, word for word.

Four processes (descriptor: G, L, PC, M, S, H + 16, trap number); M bit 31 set, so a
trap >= 40h goes through vector 3Fh (words 7Eh / 7Fh) to the handler D:
    main  TRA -> B          B's S = its H exactly: a load AT the limit, no trap
    B     mark, TRA -> main
    main  load C's saved S  (so that restore_regs's S load HITS the cache -- the path the
                            20K's check now waits a cycle on: its read data from the RAMs)
    main  TRA -> C          C's S = its H + 1: restore_regs LOADS an S over the limit -> trap
    D     mark, TRA -> main (the trap moved C -> D)
    main  ENTR FFh x 3      S 400h -> 6FDh > H = 6F0h: an ALU-sourced S over the limit -> trap
    D     mark, SNAPSHOT words 0..FFFh, IDLE
Each step writes a mark (an uncached alias of MARK, as in mk_dcol_tb.py). The snapshot is a
MOVE of the low 4096 words, read THROUGH the cache, to an alias no cache keeps (word-address
bits 22..16 set: above both RAM tops; the bench decodes 15 bits, so it lands at SNAP) --
a flush by eviction depends on each cache's replacement (the OneChipBook's one global
round-robin bit left dirty lines behind in a big MOVE) and this does not.
"""
M32 = 0xFFFFFFFF
NW = 20480                                  # words of memory in the bench
MARK, RES = 0xF00, 0xE00                    # the marks (no sentinels: NCASE = 0)
DUMP = 0x1000                               # the words compared: 0 .. DUMP-1...
SNAP = 0x4000                               # ...as copied here at the end
SNAP_ALIAS = 0x7F0000 | SNAP                # (uncached in every core's cache)
PM, PB, PCC, PD = 16, 0x100, 0x120, 0x140   # the descriptors
GM, GB, GD = 32, 0x108, 0x148               # their globals (word 0 = the code's F)
FM, FB, FD = 64, 0x180, 0x1C0               # the code
MAINV, BV, CV, BSAVE, DSAVE, TRAPV, SCRW = 0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6
MARK_ALIAS = 1 << 19
M31 = 0x80000000

mem = {}
def desc(p, g, s, h16):
    for i, v in enumerate([g, 0, 0, M31, s, h16, 0]):
        mem[p + i] = v
    mem[s - 1] = 0                          # an empty saved E-stack
desc(PM, GM, 0x400, 0x700)                  # H = 6F0h
desc(PB, GB, 0x800, 0x810)                  # H = 800h = S: at the limit
desc(PCC, GB, 0x901, 0x910)                 # H = 900h < S: over it
desc(PD, GD, 0xA00, 0xB00)                  # H = AF0h
mem[0] = PM
mem[GM], mem[GB], mem[GD] = FM, FB, FD
mem[BV], mem[CV] = PB, PCC
mem[0x7E], mem[0x7F] = PD, TRAPV            # trap vector 3Fh: to D, the trapped P into TRAPV

def code_of():
    c = []
    def liw(v): c.extend([0x12] + list((v & M32).to_bytes(4, 'little')))
    def mark(k): liw(MARK | MARK_ALIAS); liw(k); c.append(0x70)
    def tra(frm, to): liw(frm); liw(to); c.append(0x85)
    return c, liw, mark, tra
cm, liw, mark, tra = code_of()
mark(0); tra(MAINV, BV); mark(2)
liw(PCC + 4); cm.append(0x60); liw(SCRW); cm.extend([0xF0, 0x70])   # LOD; SWAP; STW: C's S warm
tra(MAINV, CV); mark(4)
cm.extend([0xC9, 0xFF, 0xC9, 0xFF, 0xC9, 0xFF])          # ENTR FFh x 3: the third traps
mark(99)                                                 # never reached
cb, liw, mark, tra = code_of()
mark(1); tra(BSAVE, MAINV)
cd, liw, mark, tra = code_of()
mark(3); tra(DSAVE, MAINV); mark(5)
liw(SNAP_ALIAS); liw(0); liw(DUMP); cd.append(0xC0)     # MOVE: the snapshot
cd.extend([0x00, 0x83, 0x87, 0x00])                      # li0 SETM IDLE
for f, c in ((FM, cm), (FB, cb), (FD, cd)):
    while len(c) % 4: c.append(0)
    for i in range(0, len(c), 4):
        mem[f + i // 4] = int.from_bytes(bytes(c[i:i+4]), 'little')
assert FM + len(cm) // 4 < PB and FB + len(cb) // 4 < FD and FD + len(cd) // 4 < 0x200

with open('strap_mem.vhdl', 'w') as fh:
    fh.write('library ieee; use ieee.std_logic_1164.all;\npackage dcol_mem is\n')
    fh.write('  constant NW : integer := %d;\n  constant NCASE : integer := 0;\n' % NW)
    fh.write('  constant RES : integer := %d;\n  constant MARK : integer := %d;\n' % (RES, MARK))
    fh.write('  constant DEST : integer := %d;\n  constant DEND : integer := %d;\n' % (SNAP, SNAP + DUMP))
    fh.write('  type init_t is array (natural range <>) of std_logic_vector(31 downto 0);\n')
    fh.write('  constant INIT : init_t(0 to %d) := (\n' % (NW - 1))
    fh.write(',\n'.join('    %d => x"%08X"' % (a, v & M32) for a, v in sorted(mem.items()) if v))
    fh.write(',\n    others => x"00000000");\nend dcol_mem;\n')
# what must hold whatever the core: the marks in order, both traps recorded as 40h, the
# variables the TRAs and the traps wrote
with open('strap_expect.txt', 'w') as fh:
    fh.write('marks 0 1 2 3 4 5\n')
    for a, v in ((PCC + 6, 0x40), (PM + 6, 0x40), (TRAPV, PM), (BSAVE, PB), (DSAVE, PD), (MAINV, PM),
                 (SCRW, 0x901)):
        fh.write('W %d %d\n' % (SNAP + a, v))
print('code words: main %d, B %d, D %d' % (len(cm) // 4, len(cb) // 4, len(cd) // 4))
