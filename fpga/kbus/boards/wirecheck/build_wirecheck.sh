#!/bin/bash
# The wiring self-test of the internal-slot carrier (Tang Nano 20K), see README.md.
#   ./build_wirecheck.sh            -> work/wirecheck_20k/impl/pnr/wirecheck_20k.fs
#   openFPGALoader -b tangnano20k work/wirecheck_20k/impl/pnr/wirecheck_20k.fs   (SRAM)
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
W=work/wirecheck_20k; rm -rf "$W"; mkdir -p "$W"
echo "create_clock -name clk -period 37.037 [get_ports {clk}]" > "$W/wirecheck.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    echo "add_file -type vhdl ../../beacon_rx.vhdl"
    echo "add_file -type vhdl ../../wirecheck_20k.vhdl"
    echo "add_file -type cst ../../wirecheck_20k.cst"
    echo "add_file -type sdc wirecheck.sdc"
    echo "set_option -top_module wirecheck_20k"
    echo "set_option -output_base_name wirecheck_20k"
    echo "set_option -vhdl_std vhd2008"
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
if [ -f "$W/impl/pnr/wirecheck_20k.fs" ]; then
    echo "== built -> $W/impl/pnr/wirecheck_20k.fs"
    grep -aE "^ *(Logic|Register) " "$W/impl/pnr/wirecheck_20k.rpt.txt" | head -2
else
    echo "== FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -8; exit 1
fi
