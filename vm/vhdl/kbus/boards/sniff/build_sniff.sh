#!/bin/bash
# The 20K's passive bus sniffer (sniff_20k.vhdl): ./build_sniff.sh -> work/impl/pnr/sniff_20k.fs
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
# VLD_PAD=48: VLD# on the 20K's spare pad 48 instead of pad 75 (2026-10-24: is pad 75 the slow one?)
vp=${VLD_PAD:-48}; tag=sniff_20k; [ "$vp" != 48 ] && tag=sniff_20k_vld$vp
[ -n "${SWAP:-}" ] && tag0=${tag}_swap || tag0=$tag
W=work/$tag0; rm -rf "$W"; mkdir -p "$W"
sed -E "s/^IO_LOC \"vld_n\" [0-9]+;/IO_LOC \"vld_n\" $vp;/" sniff_20k.cst > "$W/pins.cst"
grep -q "\"vld_n\" $vp;" "$W/pins.cst" || { echo "could not move vld_n"; exit 1; }
# SWAP=1: read VLD# on BD0's pad (73) and BD0 on the VLD# pad above (matches build_ocb.sh SWAP=1)
if [ -n "${SWAP:-}" ]; then
    sed -i -E "s/^IO_LOC \"vld_n\" [0-9]+;/IO_LOC \"vld_n\" 73;/; s/^IO_LOC \"bd\[0\]\" 73;/IO_LOC \"bd[0]\" $vp;/" "$W/pins.cst"
    tag=${tag}_swap
    grep -q '"bd\[0\]" '$vp';' "$W/pins.cst" || { echo "could not swap"; exit 1; }
fi
printf 'create_clock -name clk -period 37.037 [get_ports {clk}]\ncreate_clock -name bclk -period 74 [get_ports {bclk}]\n' > "$W/sniff.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    echo "add_file -type vhdl ../../sniff_20k.vhdl"
    echo "add_file -type cst pins.cst"
    echo "add_file -type sdc sniff.sdc"
    echo "set_option -top_module sniff_20k"
    echo "set_option -output_base_name $tag"
    echo "set_option -vhdl_std vhd2008"
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
if [ -f "$W/impl/pnr/$tag.fs" ]; then echo "== built -> $W/impl/pnr/$tag.fs"
else echo "== FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -8; exit 1; fi
