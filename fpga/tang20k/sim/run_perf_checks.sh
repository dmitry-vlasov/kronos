#!/bin/bash
# run_perf_checks.sh -- src/perf_ctr.vhdl's unit test and its negative control
cd "$(dirname "$0")"
G=${GHDL:-ghdl-llvm}
W=work_perf; rm -rf $W; mkdir -p $W
$G -a --std=08 --workdir=$W ../src/perf_ctr.vhdl tb_perf_ctr.vhdl || exit 1
$G -e --std=08 --workdir=$W -o $W/tb_perf_ctr tb_perf_ctr || exit 1
echo "== perf_ctr";        $W/tb_perf_ctr 2>&1 | grep -a 'perf_ctr:\|error'
echo "== negative control (an uncounted event must be caught)"
$W/tb_perf_ctr -gBREAK_IT=true 2>&1 | grep -a 'perf_ctr:\|error' | tail -2
rm -rf $W
