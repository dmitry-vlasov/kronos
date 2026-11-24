#!/bin/bash
# GHDL: the scanout engine on the real sdram20k + the strict SDRAM model (tb_vid_scan).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim_scan; STD="--std=08 -fsynopsys -frelaxed -O2"
T=../../tang_nano_20k
mkdir -p $W
$GHDL -a $STD --workdir=$W ../../kbus/rtl/kbus_dpram.vhdl $T/src/sdram20k.vhdl $T/sim/sdram20k_model.vhdl vid_scan.vhdl igd_regs.vhdl tb_vid_scan.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_vid_scan tb_vid_scan
$W/tb_vid_scan --ieee-asserts=disable-at-0 --stop-time=600ms 2>&1 | grep -E "PASS|FAIL|mismatch|written|error|PROTOCOL" | sed -E 's/.*\(report (note|failure|error)\): //' | head -40
