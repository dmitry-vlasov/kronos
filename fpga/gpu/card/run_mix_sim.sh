#!/bin/bash
# GHDL: the card's 8-voice mixer (gpu_aud source 3, GPU.md 8 step 2e (2)) behind
# the real line-port arbiters, with a fake scanout and blitter competing for the
# port; tb_mix's register checks, then mix_model.py compares every line.
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/mix; STD="--std=08 -fsynopsys -frelaxed -O2"
mkdir -p $W
$GHDL -a $STD --workdir=$W ../../kbus/rtl/kbus_dpram.vhdl gpu_arb.vhdl gpu_fm.vhdl gpu_aud.vhdl tb_mix.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_mix tb_mix
(cd $W && ./tb_mix --ieee-asserts=disable-at-0 --stop-time=300ms 2>&1 | grep -E "PASS|FAIL|records|error|bound|range" | sed -E 's/.*\(report note\): //')
python3 mix_model.py $W/mix_out.txt
