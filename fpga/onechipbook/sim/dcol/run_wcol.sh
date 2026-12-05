#!/bin/bash
# run_wcol.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_dcol on mk_wcol_tb.py's image, run R_RenderSegLoop's
# texture-column-and-light cases (SYS 16h) and compare every result with wcol_expect.txt
# (the C of apps/doom/src/r_segs.c). Prints the cycles a case (including about 60 cycles of
# LIW/SWAP/STW around each SYS). 2026-11-28.
# Negative control: a microcode without SYS 16h must FAIL.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_wcol_tb.py
python3 $CPU/mkas.py $MK Microcode_w.vhdl > /dev/null
rm -rf work_w && mkdir work_w
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=work_w
$G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_w.vhdl
$G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
              ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
$G -a $STD $W wcol_mem.vhdl
$G -a $STD $W tb_dcol.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
    *)               $G -e $STD $W -o work_w/tb_dcol tb_dcol; RUN="work_w/tb_dcol" ;;
esac
$RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > wcol_out.txt || true
python3 - <<'PY'
M32 = 0xFFFFFFFF
exp, n = {}, None
for l in open('wcol_expect.txt'):
    p = l.split()
    if p[0] == 'R': exp[int(p[1])] = (int(p[2]) & M32, p[3], p[4:])
    elif p[0] == 'N': n = int(p[1])
got, marks = {}, {}
for l in open('wcol_out.txt'):
    p = l.split()
    if len(p) == 3 and p[0] == 'R': got[int(p[1])] = int(p[2]) & M32
    elif len(p) == 3 and p[0] == 'mark': marks[int(p[1])] = int(p[2])
    elif p and p[0] == 'cycles': print(l.strip())
bad = [a for a in exp if got.get(a) != exp[a][0]]
if 0 in marks and 1 in marks: print('SYS 16h: %d cases, %.1f cycles a case' % (n, (marks[1] - marks[0]) / n))
for a in bad[:12]:
    w, k, args = exp[a]
    g = got.get(a)
    print('  %s (off %s scale %s sum %s dist %s): got %s want %08X' % (k, *args, 'none' if g is None else '%08X' % g, w))
print('%d of %d results right' % (len(exp) - len(bad), len(exp)))
print('ALL PASS' if not bad and len(marks) == 2 else 'FAIL')
PY
