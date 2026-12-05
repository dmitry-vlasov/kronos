#!/bin/bash
# run_dcol.sh [MKAS] -- assemble MKAS (default ../../src/Kronos.mkas) into a private
# Microcode.vhdl, build the core + tb_dcol, run DOOM's column/span cases (SYS 10h / 11h)
# and compare every destination word and every sentinel with dcol_expect.txt (the VM's
# semantics, mk_dcol_tb.py). Prints the cycles each case took. 2026-11-27.
# Negative control: a microcode without SYS 10h / 11h (git show HEAD~N:...) must FAIL.
# CORE=20k (2026-11-29): the Tang Nano 20K's core instead -- its forks of the ALU,
# DataStorage and Kronos, which have the BYTE STORE (mem_wbyte), and its generated cache
# (DWAYS/FASTST/NOTLB/BYTEST as build.sh builds it; BYTEST=0 = no byte stores, so the
# drawers must take their read-merge-write loops) on the Gowin RAM model; CACHE_SED=
# a sed expression applied to that cache (a mutation: a negative control).
# DLINE=1 (CORE=20k, 2026-12-03): the 4-word data lines -- the shipped data side
# plus DCLEAN, and a private copy of tb_dcol whose memory answers the core's bl_o
# bursts as the SDRAM controller does (the OneChipBook core has no bl_o port, so
# the shared bench cannot map it).
set -e
cd "$(dirname "$0")"
MK=${1:-../../src/Kronos.mkas}
CPU=../../../../vm/vhdl/5.0/cpu; S=..
python3 mk_dcol_tb.py
python3 $CPU/mkas.py $MK Microcode_d.vhdl > /dev/null
DL=; [ "${DLINE:-0}" = 1 ] && DL=_dl; [ "${WBUF:-0}" = 1 ] && DL=${DL}_wb
WD=work${CORE:+_$CORE}$DL; OUT=dcol_out${CORE:+_$CORE}$DL.txt
rm -rf $WD && mkdir $WD
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
W=--workdir=$WD
if [ "${CORE:-}" = 20k ]; then
    T=../../../tang20k
    export DWAYS=${DWAYS:-2}; export FASTST=${FASTST:-1}; export NOTLB=${NOTLB:-1}; export BYTEST=${BYTEST:-1}
    # PF=1: the prefetching fetcher (direction 8 phase 2 step 1);
    # FUSE=1: + the imm8 fuse (step 2; implies PF);
    # TAKE=1: + the branch commits and target hints (step 3; implies FUSE)
    [ "${TAKE:-0}" = 1 ] && FUSE=1
    [ "${FUSE:-0}" = 1 ] && PF=1
    [ "${PF:-0}" = 1 ] && export PREFETCH=1
    [ "${DLINE:-0}" = 1 ] && export DLINE DCLEAN=1
    [ "${WBUF:-0}" = 1 ] && export WBUF
    python3 $T/src/mk_datacache_split.py 2 $WD/dc20k_sim.vhdl > /dev/null
    if [ -n "${CACHE_SED:-}" ]; then sed -i "$CACHE_SED" $WD/dc20k_sim.vhdl; fi
    for f in Kronos DataStorage Decode; do   # the trace writes GHDL cannot resolve, as in ../*_sim.vhdl
        sed 's/^\([[:space:]]*\)write(ln, "/\1-- COMMENTED FOR GHDL: write(ln, "/' $T/src/$f.vhdl > $WD/${f}_20k_sim.vhdl
    done
    if [ "${PF:-0}" = 1 ]; then
        sed -i 's/PREFETCH     : integer := 0;/PREFETCH     : integer := 1;/' $WD/Kronos_20k_sim.vhdl
        grep -q 'PREFETCH     : integer := 1;' $WD/Kronos_20k_sim.vhdl || { echo "PF: generic edit failed"; exit 1; }
    fi
    if [ "${FUSE:-0}" = 1 ]; then
        sed -i 's/FUSE         : integer := 0;/FUSE         : integer := 1;/' $WD/Kronos_20k_sim.vhdl
        grep -q 'FUSE         : integer := 1;' $WD/Kronos_20k_sim.vhdl || { echo "FUSE: generic edit failed"; exit 1; }
    fi
    if [ "${TAKE:-0}" = 1 ]; then
        sed -i 's/TAKE         : integer := 0)/TAKE         : integer := 1)/' $WD/Kronos_20k_sim.vhdl
        grep -q 'TAKE         : integer := 1)' $WD/Kronos_20k_sim.vhdl || { echo "TAKE: generic edit failed"; exit 1; }
    fi
    $G -a $STD  $W $T/sim/BlockRam_gowin_sim.vhdl ../../src/DistrRam.vhdl
    $G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_d.vhdl
    if grep -q FetchUnit $T/src/DataStorage.vhdl; then $G -a $STD $W $T/src/Fetch.vhdl; fi
    $G -a $STD  $W $T/src/KronosALU.vhdl $WD/Decode_20k_sim.vhdl $S/InstructionCache_sim.vhdl \
                  $WD/dc20k_sim.vhdl $WD/DataStorage_20k_sim.vhdl $WD/Kronos_20k_sim.vhdl
else
    $G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
    $G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_d.vhdl
    $G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                  ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
fi
$G -a $STD $W dcol_mem.vhdl
TB=tb_dcol.vhdl
if [ "${CORE:-}" = 20k ] && [ "${DLINE:-0}" = 1 ]; then
    TB=$WD/tb_dcol_bl.vhdl
    python3 - tb_dcol.vhdl $TB <<'PY'
import sys
s = open(sys.argv[1]).read()
def sub(a, b):
    global s
    assert s.count(a) == 1, a
    s = s.replace(a, b)
sub("    signal we, stb, cyc, ack : std_logic := '0';",
    "    signal we, stb, cyc, ack : std_logic := '0';\n    signal bl : std_logic_vector(1 downto 0);")
sub("ack_i => ack, err_i => '0', lock_o => lock);", "ack_i => ack, err_i => '0', lock_o => lock, bl_o => bl);")
sub("        variable a : integer;\n        variable ln : line;",
    "        variable a : integer;\n        variable ln : line;\n        variable beat, blen : integer := 0;")
sub("            if stb = '1' and cyc = '1' and ack = '0' then\n                a := to_integer(unsigned(adr(14 downto 0)));",
    "            if stb = '1' and cyc = '1' and (ack = '0' or beat > 0) then\n"
    "                if beat = 0 then blen := 0; if we = '0' then blen := to_integer(unsigned(bl)); end if; end if;\n"
    "                a := to_integer(unsigned(adr(14 downto 0))) + beat;")
sub("                di <= mem(a);\n                ack <= '1';",
    "                di <= mem(a);\n                ack <= '1';\n"
    "                if beat < blen then beat := beat + 1; else beat := 0; end if;")
# the core clocks its cache a DELTA after clk (it is passed through the
# hierarchy): a word that changes every cycle, as a burst's does, would be
# sampled one beat late -- so the memory's outputs settle 1 ns after the edge
sub("            ack <= '0';\n", "            ack <= '0' after 1 ns;\n")
sub("                di <= mem(a);\n", "                di <= mem(a) after 1 ns;\n")
sub("                ack <= '1';\n", "                ack <= '1' after 1 ns;\n")
open(sys.argv[2], 'w').write(s)
PY
fi
$G -a $STD $W $TB
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
    *)               $G -e $STD $W -o $WD/tb_dcol tb_dcol; RUN="$WD/tb_dcol" ;;
esac
$RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > $OUT || true
OUT=$OUT python3 - <<'PY'
M32 = 0xFFFFFFFF
exp, kinds = {}, {}
for l in open('dcol_expect.txt'):
    p = l.split()
    if p[0] in 'RD': exp[(p[0], int(p[1]))] = int(p[2]) & M32
    elif p[0] == 'C': kinds[int(p[1])] = (p[2], int(p[3]))
got, marks = {}, {}
import os
for l in open(os.environ['OUT']):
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
