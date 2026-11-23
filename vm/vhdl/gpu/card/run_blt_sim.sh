#!/bin/bash
# GHDL: the blitter and the text drawer behind the two arbiters (gpu_arb) on the real sdram20k and the
# strict SDRAM model, with a scanout stand-in on the line port and a DMA stand-in
# on the write port running all the while (tb_gpu_blt).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim_blt; STD="--std=08 -fsynopsys -frelaxed -O2"
T=../../tang_nano_20k
mkdir -p $W
$GHDL -a $STD --workdir=$W ../../kbus/rtl/kbus_dpram.vhdl $T/src/sdram20k.vhdl $T/sim/sdram20k_model.vhdl font_rom.vhdl gpu_arb.vhdl gpu_blt.vhdl tb_gpu_blt.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_gpu_blt tb_gpu_blt
$W/tb_gpu_blt --ieee-asserts=disable-at-0 --stop-time=80ms 2>&1 | grep -E "PASS|FAIL|mismatch|error|PROTOCOL|byte |word |stand-in|written" | sed -E 's/.*\(report (note|failure|error)\): //' | head -80
