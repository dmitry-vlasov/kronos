#!/bin/bash
# GHDL: the card's sound through the video stream -- console raster -> gpu_aud ->
# modelled slot -> video_in + audio_in -> the DACs (tb_audio, GPU.md 8 step 2e).
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/sim; STD="--std=08 -fsynopsys -frelaxed -O2"
mkdir -p $W
$GHDL -a $STD --workdir=$W ../card/font_rom.vhdl ../card/vga_console.vhdl ../card/con_rx.vhdl ../card/vid_console.vhdl \
    ../../kbus/rtl/kbus_dpram.vhdl ../card/gpu_fm.vhdl ../card/gpu_aud.vhdl video_in.vhdl audio_in.vhdl tb_audio.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_audio tb_audio
$W/tb_audio --ieee-asserts=disable-at-0 --stop-time=200ms 2>&1 | grep -E "PASS|FAIL|error|bound|range" | sed -E 's/.*\(report note\): //'
