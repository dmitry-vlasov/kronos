#!/bin/bash
# run_dcol.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_dcol, run DOOM's column/span cases (SYS 10h / 11h)
# and compare every destination word and every sentinel with dcol_expect.txt (the VM's
# semantics, mk_dcol_tb.py). Prints the cycles each case took. 2026-11-27.
# Negative control: a microcode without SYS 10h / 11h (git show HEAD~N:...) must FAIL.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../5.0/cpu; S=..
python3 mk_dcol_tb.py
python3 $CPU/mkas.py $MK Microcode_d.vhdl > /dev/null
rm -rf work && mkdir work
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=work
$G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_d.vhdl
$G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
              ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
$G -a $STD $W dcol_mem.vhdl
$G -a $STD $W tb_dcol.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
    *)               $G -e $STD $W -o work/tb_dcol tb_dcol; RUN="work/tb_dcol" ;;
esac
$RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > dcol_out.txt || true
python3 - <<'PY'
M32 = 0xFFFFFFFF
exp, kinds = {}, {}
for l in open('dcol_expect.txt'):
    p = l.split()
    if p[0] in 'RD': exp[(p[0], int(p[1]))] = int(p[2]) & M32
    elif p[0] == 'C': kinds[int(p[1])] = (p[2], int(p[3]))
got, marks = {}, {}
for l in open('dcol_out.txt'):
    p = l.split()
    if len(p) == 3 and p[0] in ('R', 'D'): got[(p[0], int(p[1]))] = int(p[2]) & M32
    elif len(p) == 3 and p[0] == 'mark': marks[int(p[1])] = int(p[2])
    elif p and p[0] == 'cycles': print(l.strip())
bad = [(k, exp[k], got.get(k)) for k in exp if got.get(k) != exp[k]]
for k in sorted(kinds):
    if k in marks and k + 1 in marks:
        kind, n = kinds[k]; c = marks[k + 1] - marks[k]
        print('case %2d %-4s n=%3d  %6d cycles%s' % (k, kind, n, c, ('  %.1f a pixel' % (c / n)) if n >= 30 else ''))
for (t, a), e, g in bad[:12]:
    print('  %s %d: got %s want %08X' % ('sentinel' if t == 'R' else 'word', a, 'none' if g is None else '%08X' % g, e))
print('%d of %d words right' % (len(exp) - len(bad), len(exp)))
print('ALL PASS' if not bad and len(marks) == len(kinds) + 1 else 'FAIL')
PY
