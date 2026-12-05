#!/bin/bash
# The 20K's BCLK edge counter (see bclkcount_20k.vhdl), two variants of the BCLK pin:
#   ./build_bclkcount.sh none    -> work/none/impl/pnr/bclkcount_none.fs    (as card1 had it)
#   ./build_bclkcount.sh high    -> work/high/impl/pnr/bclkcount_high.fs    (input hysteresis on)
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
h=${1:-none}; H=$(echo $h | tr a-z A-Z)
W=work/$h; rm -rf "$W"; mkdir -p "$W"
cat > "$W/bclkcount.cst" <<CST
IO_LOC "clk" 4;      IO_PORT "clk" IO_TYPE=LVCMOS33 PULL_MODE=NONE;
IO_LOC "uart_tx" 69; IO_PORT "uart_tx" IO_TYPE=LVCMOS33;
IO_LOC "bclk" 77;    IO_PORT "bclk" IO_TYPE=LVCMOS33 PULL_MODE=UP HYSTERESIS=$H;
CST
printf 'create_clock -name clk -period 37.037 [get_ports {clk}]\ncreate_clock -name bclk -period 74 [get_ports {bclk}]\n' > "$W/bclkcount.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    echo "add_file -type vhdl ../../bclkcount_20k.vhdl"
    echo "add_file -type cst bclkcount.cst"
    echo "add_file -type sdc bclkcount.sdc"
    echo "set_option -top_module bclkcount_20k"
    echo "set_option -output_base_name bclkcount_$h"
    echo "set_option -vhdl_std vhd2008"
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
if [ -f "$W/impl/pnr/bclkcount_$h.fs" ]; then echo "== built -> $W/impl/pnr/bclkcount_$h.fs"
else echo "== FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -8; exit 1; fi
