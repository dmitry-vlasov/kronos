#!/bin/bash
# run_quot.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_quot, run it and compare against quot_expect.txt.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_quot_tb.py >/dev/null
python3 $CPU/mkas.py $MK Microcode_q.vhdl
rm -rf work && mkdir work
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=work
$G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_q.vhdl
$G -a $STD  $W $CPU/ALU.vhdl ${DEC:-$S/Decode_sim.vhdl} $S/InstructionCache_sim.vhdl \
              ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl ${KRON:-$S/Kronos_sim.vhdl}
$G -a $STD $W quot_mem.vhdl
$G -a $STD  $W tb_quot.vhdl
$G -e $STD  $W tb_quot
$G -r $STD  $W tb_quot --asserts=disable-at-0 --stop-time=100ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > quot_out.txt || true
python3 - <<'PY'
exp = {int(l.split()[0]): l.split() for l in open('quot_expect.txt')}
got = {}
for l in open('quot_out.txt'):
    p = l.split()
    if len(p) == 2 and p[0].isdigit(): got[int(p[0])] = int(p[1])
    elif p and p[0] == 'cycles': print(l.strip())
names = ['SHRQ', 'QUOT', 'ANDQ', 'REM']
bad = {0: 0, 1: 0, 2: 0, 3: 0}; tot = {0: 0, 1: 0, 2: 0, 3: 0}; shown = 0
for k, (_, op, a, b, r) in exp.items():
    op = int(op); tot[op] += 1
    if got.get(k) != int(r):
        bad[op] += 1
        if shown < 12: print('  %s %s,%s: got %s want %s' % (names[op], a, b, got.get(k), r)); shown += 1
for op in range(4): print('%s %d/%d right' % (names[op], tot[op]-bad[op], tot[op]))
print('ALL PASS' if sum(bad.values()) == 0 else 'FAIL')
PY
