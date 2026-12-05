#!/bin/bash
# The bare console card for the Tang Nano 20K (vid_card_top): SRAM only.
#   ./build_card.sh            -> work/card/impl/pnr/vid_card.fs
#   openFPGALoader -b tangnano20k work/card/impl/pnr/vid_card.fs
# Pins = GPU.md 10 / doc/CARRIER-WIRING.md as wired: PCLK 49, HS 54, VS 55,
# VD0-7 = 15 16 17 18 19 20 26 79, CON_TX in on 25, PA_EN 51, the UART on 69.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
W=work/card; rm -rf "$W"; mkdir -p "$W"
VD=(15 16 17 18 19 20 26 79)
{
    echo 'IO_LOC "clk_27mhz" 4; IO_PORT "clk_27mhz" IO_TYPE=LVCMOS33 PULL_MODE=NONE;'
    echo 'IO_LOC "uart_txd" 69; IO_PORT "uart_txd" IO_TYPE=LVCMOS33;'
    echo 'IO_LOC "pclk" 49;  IO_PORT "pclk" IO_TYPE=LVCMOS33 DRIVE=8;'
    echo 'IO_LOC "hs" 54;    IO_PORT "hs" IO_TYPE=LVCMOS33 DRIVE=8;'
    echo 'IO_LOC "vs" 55;    IO_PORT "vs" IO_TYPE=LVCMOS33 DRIVE=8;'
    echo 'IO_LOC "con_rx" 25; IO_PORT "con_rx" IO_TYPE=LVCMOS33 PULL_MODE=UP;'
    echo 'IO_LOC "pa_en" 51; IO_PORT "pa_en" IO_TYPE=LVCMOS33;'
    for i in "${!VD[@]}"; do echo "IO_LOC \"vd[$i]\" ${VD[$i]}; IO_PORT \"vd[$i]\" IO_TYPE=LVCMOS33 DRIVE=8;"; done
} > "$W/vid_card.cst"
printf 'create_clock -name clk_27mhz -period 37.037 [get_ports {clk_27mhz}]\ncreate_clock -name vclk -period 15.432 [get_nets {vclk}]\n' > "$W/vid_card.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    for f in ../../../probe/probe_uart_tx.vhdl ../../font_rom.vhdl ../../vga_console.vhdl ../../con_rx.vhdl ../../vid_console.vhdl ../../vid_card_top.vhdl; do echo "add_file -type vhdl $f"; done
    echo "add_file -type cst vid_card.cst"
    echo "add_file -type sdc vid_card.sdc"
    echo "set_option -top_module vid_card_top"
    echo "set_option -output_base_name vid_card"
    echo "set_option -vhdl_std vhd2008"
    echo "set_option -use_sspi_as_gpio 1"       # pads 54/55 are SSPI configuration pins
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
[ -f "$W/impl/pnr/vid_card.fs" ] || { echo "== card FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -12; exit 1; }
grep -a -E "LUT|Register |BSRAM" "$W/impl/pnr/vid_card.rpt.txt" | head -4
grep -a -A3 "Max Frequency Summary" "$W/impl/pnr/vid_card_tr_content.html" 2>/dev/null | head -2
echo "== card built -> $W/impl/pnr/vid_card.fs"
