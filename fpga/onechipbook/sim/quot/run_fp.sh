#!/bin/bash
# run_fp.sh [MKAS] -- the float instructions (mk_fp_tb.py); otherwise as run_quot.sh.
# run_quot.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_quot, run it and compare against quot_expect.txt.
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_fp_tb.py >/dev/null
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
$G -r $STD  $W tb_quot --asserts=disable-at-0 --stop-time=100ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > fp_out.txt || true
python3 - <<'PY'
import struct
def f(i): return struct.unpack('<f', struct.pack('<i', i))[0]
exp = [l.rstrip('\n').split('\t') for l in open('fp_expect.txt')]
got = {}
for l in open('fp_out.txt'):
    p = l.split()
    if len(p) == 2 and p[0].isdigit(): got[int(p[0])] = int(p[1])
    elif p and p[0] == 'cycles': print(l.strip())
bad = 0
for k, e, name in exp:
    k = int(k); e = int(e); g = got.get(k)
    if g != e:
        bad += 1
        isf = not name.startswith(('TRUNC','FCMP'))
        print('  %-28s got %-12s want %-12s' % (name, ('%g' % f(g)) if (isf and g is not None) else g, ('%g' % f(e)) if isf else e))
print('%d/%d right' % (len(exp) - bad, len(exp)))
PY
