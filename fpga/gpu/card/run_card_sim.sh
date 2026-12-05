#!/bin/bash
# GHDL: the card's console block over a modelled CON_TX wire (tb_vid_console).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim; STD="--std=08 -fsynopsys -O2"
mkdir -p $W
$GHDL -a $STD --workdir=$W font_rom.vhdl vga_console.vhdl con_rx.vhdl vid_console.vhdl tb_vid_console.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_vid_console tb_vid_console
$W/tb_vid_console --ieee-asserts=disable-at-0 --stop-time=120ms 2>&1 | grep -E "PASS|FAIL|error" | sed -E 's/.*\(report note\): //'
