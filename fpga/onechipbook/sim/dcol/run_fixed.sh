#!/bin/bash
# run_fixed.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_dcol on mk_fixed_tb.py's image, run DOOM's FixedMul
# and FixedDiv cases (SYS 12h / 13h) and compare every result with fixed_expect.txt (the
# C of apps/doom/src/m_fixed.c). Prints the cycles per case of each group (including about
# 20 cycles of LIW/SWAP/STW around each SYS). 2026-11-27.
# Negative control: a microcode without SYS 12h / 13h must FAIL.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_fixed_tb.py
python3 $CPU/mkas.py $MK Microcode_f.vhdl > /dev/null
rm -rf work_f && mkdir work_f
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=work_f
$G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_f.vhdl
$G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
              ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
$G -a $STD $W fixed_mem.vhdl
$G -a $STD $W tb_dcol.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
    *)               $G -e $STD $W -o work_f/tb_dcol tb_dcol; RUN="work_f/tb_dcol" ;;
esac
$RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > fixed_out.txt || true
python3 - <<'PY'
M32 = 0xFFFFFFFF
exp, nm = {}, None
for l in open('fixed_expect.txt'):
    p = l.split()
    if p[0] == 'R': exp[int(p[1])] = (int(p[2]) & M32, p[3], int(p[4]), int(p[5]))
    elif p[0] == 'N': nm, nd = int(p[1]), int(p[2])
got, marks = {}, {}
for l in open('fixed_out.txt'):
    p = l.split()
    if len(p) == 3 and p[0] == 'R': got[int(p[1])] = int(p[2]) & M32
    elif len(p) == 3 and p[0] == 'mark': marks[int(p[1])] = int(p[2])
    elif p and p[0] == 'cycles': print(l.strip())
bad = [a for a in exp if got.get(a) != exp[a][0]]
if 0 in marks and 1 in marks: print('FixedMul: %d cases, %.1f cycles a case' % (nm, (marks[1] - marks[0]) / nm))
if 1 in marks and 2 in marks: print('FixedDiv: %d cases, %.1f cycles a case' % (nd, (marks[2] - marks[1]) / nd))
for a in bad[:12]:
    w, k, x, y = exp[a]
    g = got.get(a)
    print('  %s(%d, %d): got %s want %08X' % (k, x, y, 'none' if g is None else '%08X' % g, w))
print('%d of %d results right' % (len(exp) - len(bad), len(exp)))
print('ALL PASS' if not bad and len(marks) == 3 else 'FAIL')
PY
