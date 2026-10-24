#!/bin/bash
# The 20K's passive bus sniffer (sniff_20k.vhdl): ./build_sniff.sh -> work/impl/pnr/sniff_20k.fs
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
W=work; rm -rf "$W"; mkdir -p "$W"
printf 'create_clock -name clk -period 37.037 [get_ports {clk}]\ncreate_clock -name bclk -period 74 [get_ports {bclk}]\n' > "$W/sniff.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    echo "add_file -type vhdl ../sniff_20k.vhdl"
    echo "add_file -type cst ../sniff_20k.cst"
    echo "add_file -type sdc sniff.sdc"
    echo "set_option -top_module sniff_20k"
    echo "set_option -output_base_name sniff_20k"
    echo "set_option -vhdl_std vhd2008"
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
if [ -f "$W/impl/pnr/sniff_20k.fs" ]; then echo "== built -> $W/impl/pnr/sniff_20k.fs"
else echo "== FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -8; exit 1; fi
