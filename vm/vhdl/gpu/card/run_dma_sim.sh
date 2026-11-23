#!/bin/bash
# GHDL: the DMA engine on the real sdram20k (write port) + the strict SDRAM model (tb_gpu_dma).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim_dma; STD="--std=08 -fsynopsys -frelaxed -O2"
T=../../tang_nano_20k
mkdir -p $W
$GHDL -a $STD --workdir=$W ../../kbus/rtl/kbus_dpram.vhdl $T/src/sdram20k.vhdl $T/sim/sdram20k_model.vhdl gpu_dma.vhdl tb_gpu_dma.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_gpu_dma tb_gpu_dma
$W/tb_gpu_dma --ieee-asserts=disable-at-0 --stop-time=20ms 2>&1 | grep -E "PASS|FAIL|mismatch|error|PROTOCOL|cpu acc" | sed -E 's/.*\(report (note|failure|error)\): //' | head -60
