#!/usr/bin/env python3
"""check_fuse.py -- derive and verify the imm8-fuse sets against the microcode.

Direction 8 phase 2 step 2 (doc/PIPELINE.md 4.1): the 20K Decode fork fuses the
dispatch of the next instruction into µwords of the shape

    [ ... y_imm8 ... goto=ret ]      -- consume the literal, hop to the skid

so the shared `ret` skid word is skipped: the word consumes its literal byte
AND dispatches on the byte after it (the fetch unit's second lane) in the same
cycle.  A word is fusable only when it is EXACTLY that shape:

    y = rg_imm (19)          -- it reads the literal
    goto bits = "10", addr = ret     -- its only sequencing is the skid hop
    flag = flag_true (0), trap = 0   -- no speculation or trap arming
    z in {none(31), rg_stk(16), rg_s(14)}  -- plain destination, no magic z
    x not in {19 (imm4), 20 (io)}          -- no magic x

Two fuse sets exist in Decode.vhdl, both derived HERE from Kronos.mkas (the
microcode is shared with the OneChipBook and never edited):
  * FUSE_OP   -- opcodes whose dispatch-table entry (0x700+op) is fusable;
  * FUSE_ADDR -- µaddresses of fusable words reached by goto/fall_back
                 (ret_skip1 and the not-taken eat words of JSFC/JSBC).

This script recomputes both sets from the microcode source and FAILS if
Decode.vhdl's constants disagree -- run it from run_fetch_checks.sh.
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

RET = asm.symbols['ret']

def fusable(word):
    if bits(word, 9, 5) != 19:                 # y = rg_imm
        return False
    if bits(word, 24, 24) != 1 or bits(word, 23, 23) != 0:   # goto
        return False
    if bits(word, 35, 25) != RET:              # ...to the skid
        return False
    if bits(word, 22, 20) != 0:                # flag_true
        return False
    if bits(word, 39, 36) != 0:                # no trap
        return False
    if bits(word, 14, 10) not in (31, 16, 14): # z: none / rg_stk / rg_s
        return False
    if bits(word, 4, 0) in (19, 20):           # x: no imm4, no io
        return False
    return True

fuse_op = [op for op in range(256) if fusable(asm.words[0x700 + op])]

# the goto/fall_back-reached eat words: ret_skip1 and the second word of the
# JSFC/JSBC routines (their not-taken paths)
cand = {'ret_skip1': asm.symbols['ret_skip1'],
        'JSFC+1': asm.symbols['JSFC'] + 1,
        'JSBC+1': asm.symbols['JSBC'] + 1}
fuse_addr = {}
for name, a in sorted(cand.items(), key=lambda kv: kv[1]):
    if not fusable(asm.words[a]):
        print('FUSE-CHECK FAIL: %s (0x%03x) is not a fusable word' % (name, a))
        sys.exit(1)
    fuse_addr[name] = a

print('FUSE_OP   =', ' '.join('%02x' % op for op in fuse_op))
print('FUSE_ADDR =', ' '.join('%s=0x%03x' % kv for kv in sorted(fuse_addr.items(), key=lambda kv: kv[1])))

# sanity: the known hot set must be in, and the skid target must be [return]
expect = {0x10, 0x14, 0x15, 0x16}
if not expect <= set(fuse_op):
    print('FUSE-CHECK FAIL: LIB/LLA/LGA/LSA missing from FUSE_OP')
    sys.exit(1)
ret_w = asm.words[RET]
if bits(ret_w, 24, 23) != 0 or bits(ret_w, 14, 10) != 31:
    print('FUSE-CHECK FAIL: ret is not a pure [return]')
    sys.exit(1)

# cross-check Decode.vhdl's constants
with open(DECODE) as f:
    dec = f.read()
m = re.search(r'FUSE_OP_HEX\s*:\s*string\s*:=\s*"([0-9a-f ]+)"', dec)
if not m:
    print('FUSE-CHECK FAIL: FUSE_OP_HEX not found in Decode.vhdl')
    sys.exit(1)
vhdl_ops = [int(x, 16) for x in m.group(1).split()]
if vhdl_ops != fuse_op:
    print('FUSE-CHECK FAIL: Decode.vhdl FUSE_OP_HEX = %s, microcode says %s'
          % (vhdl_ops, fuse_op))
    sys.exit(1)
addrs = sorted(fuse_addr.values())
vhdl_addrs = [int(x, 16) for x in
              re.findall(r'FUSE_A[123]\s*:\s*std_logic_vector\(10 downto 0\)\s*:=\s*conv_std_logic_vector\(16#([0-9a-fA-F]+)#', dec)]
if sorted(vhdl_addrs) != addrs:
    print('FUSE-CHECK FAIL: Decode.vhdl FUSE_A1..3 = %s, microcode says %s'
          % (sorted('0x%03x' % a for a in vhdl_addrs), ['0x%03x' % a for a in addrs]))
    sys.exit(1)
print('FUSE-CHECK PASS: %d opcodes + %d addresses match Decode.vhdl'
      % (len(fuse_op), len(fuse_addr)))
