#!/bin/bash
# The split data cache's unit test (sim/tb_datacache_split.vhdl) against the
# generator's output, in the mode the machine runs: the TLB off, write-back.
# Then the negative controls -- a cache WITHOUT the FLUSH/snoop fix and the
# write-through variant -- each of which must fail exactly the checks it is
# expected to fail. A check that has never fired has not been tested.
#   sim/run_cache_checks.sh
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
W=work_cache; rm -rf $W && mkdir $W
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
gen() {   # <env...> -> DataCacheFM_split_ut.vhdl
    env "$@" python3 ../src/mk_datacache_split.py 31 DataCacheFM_split_ut.vhdl >/dev/null
}
run() {   # <label> <expected failing checks>
    local label=$1 expect=$2
    ghdl -a $STD --workdir=$W $OCB/sim/BlockRam_sim.vhdl $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl \
         DataCacheFM_split_ut.vhdl tb_datacache_split.vhdl
    ghdl -e $STD --workdir=$W tb_datacache_split
    local out; out=$(ghdl -r $STD --workdir=$W tb_datacache_split 2>&1 | grep -aE 'PASS|FAIL|errors' || true)
    local nfail; nfail=$(echo "$out" | grep -c 'FAIL: ' || true)
    if [ "$nfail" = "$expect" ]; then echo "ok    $label ($nfail failing checks, as expected)"
    else echo "WRONG $label: $nfail failing checks, expected $expect"; echo "$out" | sed 's/^/        /'; return 1; fi
    echo "$out" | grep -a 'FAIL: ' | sed 's/^/        /' || true
}
st=0
gen                      ; run "write-back, TLB off (the shipped mode)"              0 || st=1
gen WRITETHROUGH=1       ; run "write-through (CACHE=wt): its four absorb checks must fail" 4 || st=1
gen                      ; sed -i "s/                elsif a0_write1 = '1' and snoop_pend = '1' then/                elsif false then/" DataCacheFM_split_ut.vhdl
                           sed -i "s/absorb0 <= '0' when snoop_hit = '1' or snoop_pend = '1' else/absorb0 <= '0' when snoop_hit = '1' else/" DataCacheFM_split_ut.vhdl
                           run "NEG: without the FLUSH\/snoop fix: the snooped store is lost" 2 || st=1
rm -f DataCacheFM_split_ut.vhdl
exit $st
