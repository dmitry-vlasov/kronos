#!/bin/bash
# GHDL: the card's console -> modelled slot -> the host's video_in (tb_video_in).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim; STD="--std=08 -fsynopsys -O2"
mkdir -p $W
$GHDL -a $STD --workdir=$W ../card/font_rom.vhdl ../card/vga_console.vhdl ../card/con_rx.vhdl ../card/vid_console.vhdl video_in.vhdl tb_video_in.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_video_in tb_video_in
$W/tb_video_in --ieee-asserts=disable-at-0 --stop-time=400ms 2>&1 | grep -E "PASS|FAIL|error" | sed -E 's/.*\(report note\): //'
