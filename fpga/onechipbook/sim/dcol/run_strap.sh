#!/bin/bash
# run_strap.sh -- the S > H check (trap 40h) on four cores (2026-11-29): mk_strap_tb.py's
# four processes -- an S LOADED at the limit, an S loaded over it, an ALU-sourced S over
# it -- on the OneChipBook's core (ocb), the Tang Nano 20K's core as committed at REF
# (ref, default HEAD), the 20K's core in the working tree (new, its S check from
# registers), and pf = the working tree with direction 8's front end (PREFETCH+FUSE+TAKE;
# its cache is built with IWAYS=2, NOT the flash's BURST/DLINE/WBUF). Each must write its
# marks in order and record both traps; the low 4096 words of memory (every descriptor,
# saved stack and trap number) must be the SAME on all four. Prints the cycles between
# marks (the 20K's new check costs a cycle a process switch).
#   ./run_strap.sh            REF=<commit> for another reference; NEG=1 then runs the
#                             negative controls (three mutations, each must FAIL)
# CACHE_SED= a sed expression applied to the working tree's 20K cache, K20_SED= one
# applied to its DataStorage (mutations: negative controls).
set -e
cd "$(dirname "$0")"
CPU=../../../../vm/vhdl/5.0/cpu; S=..; T=../../../tang20k
python3 mk_strap_tb.py
python3 $CPU/mkas.py ../../src/Kronos.mkas Microcode_s.vhdl > /dev/null
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"; STD0="--std=93 -fsynopsys -frelaxed $OPT"
REF=${REF:-HEAD}
build_run() {   # <tag> ocb | <tag> 20k <dir with the 20K's Kronos/DataStorage/KronosALU>
    local tag=$1 core=$2 src=${3:-} WD=work_s_$1; rm -rf $WD && mkdir $WD; local W=--workdir=$WD
    if [ "$core" = 20k ]; then
        # tag pf: the prefetching fetcher (direction 8 phase 2 step 1) -- the
        # PREFETCH=1 cache, the FetchUnit, and the core's generic flipped
        if [ "$tag" = pf ]; then
            DWAYS=2 FASTST=1 NOTLB=1 BYTEST=1 PREFETCH=1 IWAYS=2 python3 $T/src/mk_datacache_split.py 2 $WD/dc.vhdl > /dev/null
        else
            DWAYS=2 FASTST=1 NOTLB=1 BYTEST=1 python3 $T/src/mk_datacache_split.py 2 $WD/dc.vhdl > /dev/null
        fi
        if [ "$tag" = new ] && [ -n "${CACHE_SED:-}" ]; then sed -i "$CACHE_SED" $WD/dc.vhdl; fi
        for f in Kronos DataStorage Decode; do
            sed 's/^\([[:space:]]*\)write(ln, "/\1-- COMMENTED FOR GHDL: write(ln, "/' $src/$f.vhdl > $WD/${f}_sim.vhdl
        done
        if [ "$tag" = new ] && [ -n "${K20_SED:-}" ]; then sed -i "$K20_SED" $WD/DataStorage_sim.vhdl; fi
        if [ "$tag" = pf ]; then
            # the pf core = the working tree's direction-8 config: the
            # prefetching fetcher, the imm8 fuse (step 2) AND the branch
            # commits (step 3)
            sed -i -e 's/PREFETCH     : integer := 0;/PREFETCH     : integer := 1;/' \
                   -e 's/FUSE         : integer := 0;/FUSE         : integer := 1;/' \
                   -e 's/TAKE         : integer := 0)/TAKE         : integer := 1)/' $WD/Kronos_sim.vhdl
            grep -q 'PREFETCH     : integer := 1;' $WD/Kronos_sim.vhdl &&
            grep -q 'FUSE         : integer := 1;' $WD/Kronos_sim.vhdl &&
            grep -q 'TAKE         : integer := 1)' $WD/Kronos_sim.vhdl || { echo "pf: generic edit failed"; exit 1; }
        fi
        $G -a $STD  $W $T/sim/BlockRam_gowin_sim.vhdl ../../src/DistrRam.vhdl
        $G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_s.vhdl
        # the 20K's DataStorage names FetchUnit (direction 8; not elaborated
        # here, PREFETCH stays 0) -- GHDL wants the entity analyzed anyway
        if grep -q FetchUnit $src/DataStorage.vhdl; then $G -a $STD $W $T/src/Fetch.vhdl; fi
        $G -a $STD  $W $src/KronosALU.vhdl $WD/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                      $WD/dc.vhdl $WD/DataStorage_sim.vhdl $WD/Kronos_sim.vhdl
    else
        $G -a $STD  $W $S/BlockRam_sim.vhdl ../../src/DistrRam.vhdl
        $G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl Microcode_s.vhdl
        $G -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                      ../../src/DataCacheFM.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
    fi
    $G -a $STD $W strap_mem.vhdl tb_dcol.vhdl
    case $G in
        ghdl|ghdl-mcode) $G -e $STD $W tb_dcol; RUN="$G -r $STD $W tb_dcol" ;;
        *)               $G -e $STD $W -o $WD/tb_dcol tb_dcol; RUN="$WD/tb_dcol" ;;
    esac
    $RUN --asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -v "^ghdl\|warning\|metavalue\|NUMERIC_STD" > strap_out_$tag.txt || true
}
R=work_s_refsrc; rm -rf $R && mkdir $R
for f in Kronos DataStorage KronosALU Decode; do git show $REF:fpga/tang20k/src/$f.vhdl > $R/$f.vhdl 2>/dev/null || git show $REF:vm/vhdl/tang_nano_20k/src/$f.vhdl > $R/$f.vhdl; done   # (the path before the 2026-12-05 restructure)
build_run ocb ocb 2>/dev/null &
build_run ref 20k $R 2>/dev/null &
build_run new 20k $T/src 2>/dev/null &
build_run pf  20k $T/src 2>/dev/null &
wait
python3 - <<'PY'
exp_marks, exp_w = None, {}
for l in open('strap_expect.txt'):
    p = l.split()
    if p[0] == 'marks': exp_marks = [int(x) for x in p[1:]]
    elif p[0] == 'W': exp_w[int(p[1])] = int(p[2])
dumps, ok = {}, True
for tag in ('ocb', 'ref', 'new', 'pf'):
    marks, words = [], {}
    for l in open('strap_out_%s.txt' % tag):
        p = l.split()
        if len(p) == 3 and p[0] == 'mark': marks.append((int(p[1]), int(p[2])))
        elif len(p) == 3 and p[0] == 'D': words[int(p[1])] = int(p[2]) & 0xFFFFFFFF
    dumps[tag] = words
    got = [m for m, c in marks]
    steps = ' '.join('%d->%d %d' % (marks[i][0], marks[i+1][0], marks[i+1][1] - marks[i][1])
                     for i in range(len(marks) - 1))
    bad = [(a, v, words.get(a)) for a, v in exp_w.items() if words.get(a) != v]
    good = got == exp_marks and not bad and len(words) > 0
    ok = ok and good
    print('%-3s marks %s  cycles %s  %s' % (tag, got, steps, 'ok' if good else 'WRONG'))
    for a, v, g in bad: print('    word %03Xh: got %s want %08X' % (a - 0x4000, 'none' if g is None else '%08X' % g, v))
for tag in ('ref', 'new', 'pf'):
    diff = [a for a in dumps['ocb'] if dumps[tag].get(a) != dumps['ocb'][a]]
    ok = ok and not diff and len(dumps[tag]) == len(dumps['ocb'])
    print('%s vs ocb: %d of %d words differ%s' % (tag, len(diff), len(dumps['ocb']),
          ''.join(' %03Xh:%08X/%08X' % (a - 0x4000, dumps['ocb'][a], dumps[tag].get(a, -1)) for a in diff[:6])))
print('ALL PASS' if ok else 'FAIL')
PY
# NEG=1: three mutations of the working tree's S check, each of which must FAIL here
if [ "${NEG:-}" = 1 ]; then
    st=0
    while IFS='|' read -r label expr; do
        if out=$(NEG= K20_SED="$expr" ./run_strap.sh 2>&1) && echo "$out" | grep -q '^FAIL'; then
            echo "ok    NEG $label (caught)"
        else
            echo "WRONG NEG $label: NOT caught"; st=1
        fi
    done <<'MUT'
no hold cycle: an S load compared from the PREVIOUS latched word|s/s_hold <= s_wr and mem_dat and not s_ld_w;/s_hold <= '0';/
an S load compared against the ALU's value|s/s_src  <= d0_hold when mem_dat = '1' else z_alu;/s_src  <= z_alu;/
the ALU-sourced S never checked|s/s_over <= '1' when s_wr = '1' and s_hold = '0'/s_over <= '1' when s_wr = '1' and mem_dat = '1' and s_hold = '0'/
MUT
    exit $st
fi
