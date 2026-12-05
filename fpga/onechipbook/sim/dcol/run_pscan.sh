#!/bin/bash
# run_pscan.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_dcol on mk_pscan_tb.py's image, run R_DrawPlanes'
# column-scan cases (SYS 17h) and compare every result with pscan_expect.txt. Prints the
# cycles a column looked at (the LIW/SWAP/STW around each SYS included). 2026-11-28.
# Negative control: a microcode without SYS 17h must FAIL.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_pscan_tb.py
python3 $CPU/mkas.py $MK Microcode_p.vhdl > /dev/null
rm -rf work_p && mkdir work_p
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=work_p
$G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_p.vhdl
$G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
              ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
$G -a $STD $W pscan_mem.vhdl
$G -a $STD $W tb_dcol.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
    *)               $G -e $STD $W -o work_p/tb_dcol tb_dcol; RUN="work_p/tb_dcol" ;;
esac
$RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > pscan_out.txt || true
python3 - <<'PY'
M32 = 0xFFFFFFFF
exp, n = {}, None
for l in open('pscan_expect.txt'):
    p = l.split()
    if p[0] == 'R': exp[int(p[1])] = (int(p[2]) & M32, p[3], p[4:])
    elif p[0] == 'N': n, ncol = int(p[1]), int(p[2])
got, marks = {}, {}
for l in open('pscan_out.txt'):
    p = l.split()
    if len(p) == 3 and p[0] == 'R': got[int(p[1])] = int(p[2]) & M32
    elif len(p) == 3 and p[0] == 'mark': marks[int(p[1])] = int(p[2])
    elif p and p[0] == 'cycles': print(l.strip())
bad = [a for a in exp if got.get(a) != exp[a][0]]
if 0 in marks and 1 in marks: print('SYS 17h: %d cases, %d columns, %.1f cycles a column' % (n, ncol, (marks[1] - marks[0]) / ncol))
for a in bad[:12]:
    w, k, args = exp[a]
    g = got.get(a)
    print('  %s (x %s stop %s t1 %s b1 %s): got %s want %d' % (k, *args, 'none' if g is None else '%d' % g, w))
print('%d of %d results right' % (len(exp) - len(bad), len(exp)))
print('ALL PASS' if not bad and len(marks) == 2 else 'FAIL')
PY
