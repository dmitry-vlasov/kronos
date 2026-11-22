#!/bin/bash
# The walking-zero interconnect test, both halves:
#   ./build_walk.sh   -> work/ocb/output_files/walk_ocb.pof   (host, Quartus 11.0)
#                        work/20k/impl/pnr/walk_20k.fs         (20K, Gowin gw_sh)
set -e
cd "$(dirname "$0")"
Q=${QUARTUS_BIN:-$HOME/altera/11.0/quartus/bin}
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
# ---- host: w(k) <-> FPGA pin, the same order as PINS in walk_ocb.vhdl
HOSTPINS=(144 162 163 164 165 166 167 168 169 175 176 177 178 122 123 124 128 131 132 133 134 135 136 137 138 139 140 141)
W=work/ocb; rm -rf "$W"; mkdir -p "$W"
{
cat <<'Q'
set_global_assignment -name FAMILY "Cyclone"
set_global_assignment -name DEVICE EP1C12Q240C8
set_global_assignment -name TOP_LEVEL_ENTITY walk_ocb
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
set_global_assignment -name RESERVE_ALL_UNUSED_PINS_NO_OUTPUT_GND "AS INPUT TRI-STATED"
set_global_assignment -name VHDL_FILE ../../walk_ocb.vhdl
set_global_assignment -name SDC_FILE walk.sdc
set_location_assignment PIN_28  -to clk
set_location_assignment PIN_3   -to uart_txd
set_location_assignment PIN_43  -to led[0]
set_location_assignment PIN_44  -to led[1]
set_location_assignment PIN_45  -to led[2]
set_location_assignment PIN_46  -to led[3]
set_location_assignment PIN_47  -to led[4]
set_location_assignment PIN_48  -to led[5]
set_location_assignment PIN_49  -to led[6]
set_location_assignment PIN_50  -to led[7]
set_location_assignment PIN_240 -to led[8]
Q
for i in "${!HOSTPINS[@]}"; do echo "set_location_assignment PIN_${HOSTPINS[$i]} -to w[$i]"; done
} > "$W/walk_ocb.qsf"
printf 'create_clock -name clk -period 46.560 [get_ports {clk}]\nderive_clock_uncertainty\n' > "$W/walk.sdc"
echo 'PROJECT_REVISION = "walk_ocb"' > "$W/walk_ocb.qpf"
( cd "$W" && "$Q/quartus_sh" --flow compile walk_ocb > build.log 2>&1 ) || { grep -a "^Error" "$W/build.log" | head; exit 1; }
( cd "$W" && "$Q/quartus_cpf" -c -d EPCS4 output_files/walk_ocb.sof output_files/walk_ocb.pof > cpf.log 2>&1 )
echo "== host built -> $W/output_files/walk_ocb.pof"
# ---- 20K: w(i) <-> pad, the same order as PADS in walk_20k.vhdl
PADS=(77 76 75 74 73 72 71 27 28 29 30 31 41 42 48 86 26 49 15 16 17 18 19 20 25 79 54 55 80 85 52 53 56 51)
W=work/20k; rm -rf "$W"; mkdir -p "$W"
{
    echo 'IO_LOC "clk" 4;      IO_PORT "clk" IO_TYPE=LVCMOS33 PULL_MODE=NONE;'
    echo 'IO_LOC "uart_tx" 69; IO_PORT "uart_tx" IO_TYPE=LVCMOS33;'
    for i in "${!PADS[@]}"; do echo "IO_LOC \"w[$i]\" ${PADS[$i]}; IO_PORT \"w[$i]\" IO_TYPE=LVCMOS33 PULL_MODE=UP;"; done
} > "$W/walk_20k.cst"
printf 'create_clock -name clk -period 37.037 [get_ports {clk}]\n' > "$W/walk.sdc"
{
    echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
    echo "add_file -type vhdl ../../walk_20k.vhdl"
    echo "add_file -type cst walk_20k.cst"
    echo "add_file -type sdc walk.sdc"
    echo "set_option -top_module walk_20k"
    echo "set_option -output_base_name walk_20k"
    echo "set_option -vhdl_std vhd2008"
    echo "set_option -use_sspi_as_gpio 1"       # pads 54/55 are SSPI configuration pins
    echo "run all"
} > "$W/build.tcl"
( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
[ -f "$W/impl/pnr/walk_20k.fs" ] || { echo "== 20K FAILED"; grep -aiE "^ERROR" "$W/build.log" | head; exit 1; }
echo "== 20K built -> $W/impl/pnr/walk_20k.fs"
