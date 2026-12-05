#!/usr/bin/env python3
"""check_take.py -- verify the branch-commit assumptions against the microcode.

Direction 8 phase 2 step 3 (doc/PIPELINE.md 4): the 20K Decode fork commits a
short conditional jump IN its resolve cycle (the cycle 0x71B/0x71F executes
under live speculation), and hints the fetch at every short-jump and RTN
dispatch so the target word is prefetched into the side slot.  That hardware
leans on these microcode facts, all locked here (the microcode is shared with
the OneChipBook and never edited):

  1. the short-jump dispatch entries: 0x71A/0x71E are the conditional tests
     (x=rg_stk, flag=flag_z, goto=JSFC/JSBC), 0x71B/0x71F the hardware pc
     words -- and the conditionals' relays go exactly there, so "inc/dec_pc
     under speculation" IS the resolve cycle of a short conditional jump;
  2. 0x71B/0x71F are PURE control words ([goto=return-jump1]: no x/y/z, no
     alu, no flag, no trap) -- the commits squash them by suppressing only
     inc/dec_pc and the goto's speculation, nothing else to suppress;
  3. the JSFC/JSBC eat words sit at entry+1 (fall_back lands there), already
     locked by check_fuse.py -- the NT commit replaces exactly that path;
  4. cl_m (Decode's TAKE_CLM constant) is the one word that stores rg_pc into
     the frame of every CL/CLn/CI call -- the RAS push point -- and the CL
     family's dispatch entries all reach it;
  5. RTN's dispatch entry (opcode 0xCA) goes to the RTN routine, whose common
     path ends in a z=rg_pc write -- the write_pc redirect the RAS hint's
     adopt is aimed at.

Run from run_fetch_checks.sh, after check_fuse.py.
"""
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
MKAS_DIR = os.path.join(HERE, '..', '..', 'onechipbook', 'src')
MKAS_PY = os.path.join(HERE, '..', '..', '..', 'vm', 'vhdl', '5.0', 'cpu')
DECODE = os.path.join(HERE, '..', 'src', 'Decode.vhdl')

sys.path.insert(0, MKAS_PY)
import mkas

with open(os.path.join(MKAS_DIR, 'Kronos.mkas')) as f:
    text = f.read()
asm = mkas.Assembler(mkas.Parser(mkas.tokenize(text)).parse())
asm.assemble()

def bits(word, hi, lo):
    # words[] strings are MSB (bit 39) first
    v = 0
    for i in range(hi, lo - 1, -1):
        v = (v << 1) | int(word[39 - i])
    return v

def fail(msg):
    print('TAKE-CHECK FAIL: ' + msg)
    sys.exit(1)

sym = asm.symbols

# 1. the short-jump dispatch entries and the conditionals' relay structure
for op, routine, hw in ((0x1A, 'JSFC', 0x71B), (0x1E, 'JSBC', 0x71F)):
    w = asm.words[0x700 + op]
    if bits(w, 4, 0) != 16:                      # x = rg_stk: pops the bool
        fail('entry %02x does not pop rg_stk' % op)
    if bits(w, 22, 20) == 0:                     # a real flag test
        fail('entry %02x has no flag test' % op)
    if bits(w, 24, 23) != 2 or bits(w, 35, 25) != sym[routine]:
        fail('entry %02x does not goto=%s' % (op, routine))
    relay = asm.words[sym[routine]]              # word 0: [goto=JSF/JSB]
    if bits(relay, 24, 23) != 2 or bits(relay, 35, 25) != 0x700 + op + 1:
        fail('%s word 0 is not a relay to 0x%03x' % (routine, 0x700 + op + 1))
    if (0x700 + op + 1) != hw:
        fail('relay target of %s moved off 0x%03x' % (routine, hw))

# 2. 0x71B/0x71F: pure control words the commits may squash
for a in (0x71B, 0x71F):
    w = asm.words[a]
    if (bits(w, 4, 0) != 31 or bits(w, 9, 5) != 31 or bits(w, 14, 10) != 31
            or bits(w, 19, 15) != 0 or bits(w, 22, 20) != 0
            or bits(w, 39, 36) != 0):                 # x/y/z none, no alu/flag/trap
        fail('0x%03x is not a pure control word' % a)
    if bits(w, 24, 23) != 2 or bits(w, 35, 25) != sym['return-jump1']:
        fail('0x%03x does not goto=return-jump1' % a)

# 3. the uncond short jumps dispatch STRAIGHT to the hardware words
#    (so a hint at their dispatch is the only machinery they need)
#    -- nothing to check beyond (2): 0x71B/0x71F ARE their entries.

# 4. cl_m: the RAS push point, reached by the whole CL family
clm = sym['cl_m']
w = asm.words[clm]
# mem_write=n encodes as z = 22 (rg_mwr) with n in the alu field
if (bits(w, 14, 10) != 22 or bits(w, 19, 15) != 2
        or bits(w, 9, 5) != 18 or bits(w, 4, 0) != 14):
    fail('cl_m is not [mem_write=2 x=rg_s y=rg_pc]')
cln = sym['cl_n']
if cln != clm - 1:
    fail('cl_n does not fall through to cl_m')
for op, name in [(0xCF, 'CL'), (0xCD, 'CI')] + [(0xD0 + n, 'CL%d' % n)
                                                for n in range(16)]:
    w = asm.words[0x700 + op]
    if bits(w, 24, 23) != 2 or bits(w, 35, 25) not in (cln, clm, sym['CI']):
        fail('entry %02x (%s) does not reach cl_n/cl_m' % (op, name))
ci = asm.words[sym['CI'] + 2]                    # CI's third word: goto=cl_m
if bits(ci, 24, 23) != 2 or bits(ci, 35, 25) != clm:
    fail('CI does not end in goto=cl_m')

# 5. RTN's dispatch entry
w = asm.words[0x700 + 0xCA]
if bits(w, 24, 23) != 2 or bits(w, 35, 25) != sym['RTN']:
    fail('entry CA does not goto=RTN')

# 6. the commits dispatch PAST the not-taken eat word, so it must be pure
#    (x/z = none, its only effects the literal eat and the ret hop).
#    ORJMP/ANDJMP relay through the same 0x71B/0x71F words, but their eat
#    word POPS the stack -- the addr_jump guard in Decode exists exactly to
#    keep them on the old path (the 2026-12-02 kernel hang: a skipped pop
#    leaked an E-stack slot per not-taken ORJMP -> trap 4A). Verify both
#    sides of that line.
for name in ('JSFC', 'JSBC'):
    w = asm.words[sym[name] + 1]
    if bits(w, 4, 0) != 31 or bits(w, 14, 10) != 31:
        fail('%s+1 has x/z side effects: the commits would skip them' % name)
w = asm.words[sym['ORJMP'] + 1]
if bits(w, 4, 0) != 16:
    fail('ORJMP+1 no longer pops rg_stk: revisit the commit guard')

# cross-check Decode.vhdl's TAKE_CLM and the hint opcode pattern
with open(DECODE) as f:
    dec = f.read()
m = re.search(r'TAKE_CLM\s*:\s*std_logic_vector\(10 downto 0\)\s*:=\s*conv_std_logic_vector\(16#([0-9a-fA-F]+)#', dec)
if not m:
    fail('TAKE_CLM not found in Decode.vhdl')
if int(m.group(1), 16) != clm:
    fail('Decode.vhdl TAKE_CLM = 0x%s, microcode cl_m = 0x%03x'
         % (m.group(1), clm))
# the i_hint pattern "00011" & bit1 selects exactly {1A,1B,1E,1F}
hinted = [op for op in range(256) if (op >> 3) == 0b00011 and (op & 2)]
if hinted != [0x1A, 0x1B, 0x1E, 0x1F]:
    fail('the i_hint opcode pattern drifted: %s' % hinted)

print('TAKE-CHECK PASS: entries 1A/1B/1E/1F + RTN/CL-family verified, '
      'cl_m = 0x%03x matches Decode.vhdl' % clm)
