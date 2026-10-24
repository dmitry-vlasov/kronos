#!/bin/bash
# The OneChipBook's half of the slot bench: bus master + exerciser, no Kronos.
#   ./build_ocb.sh          BCLK 10.7 MHz   -> work/fast/output_files/bench_ocb_fast.pof
#   ./build_ocb.sh slow     BCLK 1.07 MHz   -> work/slow/output_files/bench_ocb_slow.pof
# Flash (EPCS, persistent -- save the .pof you run first):
#   ~/altera/11.0/quartus/bin/quartus_pgm -c USB-Blaster -m AS -o "P;<the .pof>"
# The partner: the 20K on the carrier, `../build_bench.sh tangnano20k card1` with
# DST=0001 (send to node 0 only).
set -e
cd "$(dirname "$0")"
Q=${QUARTUS_BIN:-$HOME/altera/11.0/quartus/bin}
v=${1:-fast}
# VLD_PIN=175: VLD# on contact 37 (FPGA 175) instead of contact 39 (FPGA 177) -- 2026-10-24,
# VLD# on 177 arrives smeared by ~3 us at the 20K (an RC on that path); this tells which side.
vp=${VLD_PIN:-175}          # the carrier has VLD# on contact 37 (FPGA 175) since 2026-10-24
tag=$v; [ "$vp" != 175 ] && tag=${v}_vld$vp
# SWAP=1: VLD# goes out on BD0's pin (162) and BD0 on the VLD# pin above -- the signal on a
# known-good path, and a known-good signal on the suspect path. No soldering needed.
b0=162
if [ -n "${SWAP:-}" ]; then b0=$vp; vp=162; tag=${tag}_swap; fi
case $v in fast) div=1 ;; slow) div=10 ;; *) echo "fast|slow"; exit 1 ;; esac
W=work/$tag; rm -rf "$W"; mkdir -p "$W"
R=../../../../rtl
{
cat <<Q
set_global_assignment -name FAMILY "Cyclone"
set_global_assignment -name DEVICE EP1C12Q240C8
set_global_assignment -name TOP_LEVEL_ENTITY bench_ocb
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
set_global_assignment -name RESERVE_ALL_UNUSED_PINS_NO_OUTPUT_GND "AS INPUT TRI-STATED"
set_global_assignment -name SDC_FILE bench.sdc
set_parameter -name BCLK_DIV $div
Q
for f in kbus_pkg kbus_arbiter kbus_engine kbus_sync kbus_dpram kbus_regs kbus_node \
         kbus_exerciser kbus_bench_report kbus_alive kbus_bench_top; do
    echo "set_global_assignment -name VHDL_FILE $R/$f.vhdl"
done
echo "set_global_assignment -name VHDL_FILE ../../bench_ocb.vhdl"
cat <<Q
set_location_assignment PIN_28  -to clk
set_location_assignment PIN_153 -to rst_n
set_location_assignment PIN_60  -to sw8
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
set_location_assignment PIN_144 -to xb_clk
set_location_assignment PIN_$b0 -to xb_bd[0]
set_location_assignment PIN_163 -to xb_bd[1]
set_location_assignment PIN_164 -to xb_bd[2]
set_location_assignment PIN_165 -to xb_bd[3]
set_location_assignment PIN_166 -to xb_bd[4]
set_location_assignment PIN_167 -to xb_bd[5]
set_location_assignment PIN_168 -to xb_bd[6]
set_location_assignment PIN_169 -to xb_bd[7]
set_location_assignment PIN_178 -to xb_frame_n
set_location_assignment PIN_$vp -to xb_vld_n
set_location_assignment PIN_176 -to xb_rdy_n
set_location_assignment PIN_122 -to xb_req_n[1]
set_location_assignment PIN_123 -to xb_gnt_n[1]
set_location_assignment PIN_124 -to xb_req_n[2]
set_location_assignment PIN_126 -to xb_gnt_n[2]
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_frame_n
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_vld_n
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_rdy_n
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_req_n[1]
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_req_n[2]
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to xb_bd
Q
} > "$W/bench_ocb.qsf"
printf 'create_clock -name clk -period 46.560 [get_ports {clk}]\nderive_clock_uncertainty\n' > "$W/bench.sdc"
echo "PROJECT_REVISION = \"bench_ocb\"" > "$W/bench_ocb.qpf"
( cd "$W" && "$Q/quartus_sh" --flow compile bench_ocb > build.log 2>&1 ) || { grep -a "^Error" "$W/build.log" | head -12; exit 1; }
# --flow compile does not refresh the EPCS image: make it explicitly
( cd "$W" && "$Q/quartus_cpf" -c -d EPCS4 output_files/bench_ocb.sof output_files/bench_ocb_$tag.pof > cpf.log 2>&1 )
echo "== built -> $W/output_files/bench_ocb_$tag.pof"
grep -E "Total logic elements|Total memory bits|Total pins" "$W/output_files/bench_ocb.fit.summary"
grep -a -m1 -i "Fmax\|MHz" "$W/output_files/bench_ocb.sta.rpt" | head -1 || true
