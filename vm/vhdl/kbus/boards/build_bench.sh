#!/bin/bash
# Bench-link bitstreams (no CPU: bus node + exerciser + serial report).
#
#   ./build_bench.sh <board> <role> [slow]
#       board   tangnano20k | tangnano9k | primer25k
#       role    master (node 0: makes BCLK, holds the arbiter) | card1 | card2
#       slow    master only: BCLK ~1 MHz instead of ~13 MHz, for a first bring-up
#               under a logic analyser
#
# Output: work/<board>_<role>[_slow]/impl/pnr/*.fs -- load it with openFPGALoader
# (e.g. `openFPGALoader -b tangnano20k <file>.fs`, SRAM, lost on power-off).
# One master and one or two cards on the 26-way ribbon of doc/BUS.md section 5a.
# Watch each board's UART at 115200: `K1 T.... F0000 R.... B0000 M0000 D0000 ...`
# -- T and R climbing, everything else zero, is a healthy link.
#
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
board=${1:?board}; role=${2:?role}; slow=${3:-}

case $board in
    tangnano20k) name="Tang Nano 20K";  dev="GW2AR-18C"; part="GW2AR-LV18QN88C8/I7"
                 hz=27000000; btn=1; ledact=0; ledhi=5; ledmap="i"; extra="" ;;
    tangnano9k)  name="Tang Nano 9K";   dev="GW1NR-9C";  part="GW1NR-LV9QN88PC6/I5"
                 hz=27000000; btn=0; ledact=0; ledhi=5; ledmap="i"; extra="" ;;
    primer25k)   name="Tang Primer 25K Dock"; dev="GW5A-25A"; part="GW5A-LV25MG121NC1/I0"
                 hz=50000000; btn=0; ledact=0; ledhi=1; ledmap="2 + 2 * i"   # rx activity, sticky error
                 # the 50 MHz clock (E2), the UART and the LEDs sit on dual-purpose configuration pins
                 extra="set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_cpu_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1" ;;
    *) echo "unknown board $board"; exit 1 ;;
esac
case $role in
    master) id=0; master=true;  dst=0006 ;;
    card1)  id=1; master=false; dst=0005 ;;
    card2)  id=2; master=false; dst=0003 ;;
    *) echo "unknown role $role"; exit 1 ;;
esac
dst=${DST:-$dst}            # e.g. DST=0001: a two-node bench, send to node 0 only
div=$(( hz / 26000000 )); [ $div -lt 1 ] && div=1          # ~13 MHz: 27 MHz / 2, 50 MHz / 4
[ "$slow" = slow ] && div=$(( hz / 2000000 ))               # ~1 MHz
tag=${board}_${role}${slow:+_slow}${DST:+_to$DST}${HYST:+_hyst$HYST}${VLD_PAD:+_vld$VLD_PAD}${GAP:+_gap$GAP}
W=work/$tag; rm -rf "$W"; mkdir -p "$W"

# GAP=270000: send only every GAP clocks (default 2000) -- a gentle partner for a Kronos
# HYST=high: input hysteresis on the BCLK pin (against a slow / ringing clock edge)
cp $board.cst "$W/pins.cst"
# VLD_PAD=48: VLD# on another pad (2026-10-24: the 20K carrier's VLD# path moved to pad 48)
if [ -n "${VLD_PAD:-}" ]; then
    # whatever already sits on that pad moves to pad 51 (on the 20K: REQ2#, unused in a
    # two-node bench; 51 = the audio amp's enable, an ordinary I/O -- 52/53 are config pins)
    python3 - "$W/pins.cst" "$VLD_PAD" <<'PY'
import re, sys
p, pad = sys.argv[1], sys.argv[2]
s = open(p).read()
s = re.sub(r'^(IO_LOC "(?!vld_n")[^"]+") ' + pad + ';', r'\1 51;', s, flags=re.M)
open(p, 'w').write(s)
PY
    sed -i -E "s/^IO_LOC \"vld_n\" [0-9A-Z]+;/IO_LOC \"vld_n\" $VLD_PAD;/" "$W/pins.cst"
    grep -q "\"vld_n\" $VLD_PAD;" "$W/pins.cst" || { echo "could not move vld_n"; exit 1; }
fi
if [ -n "${HYST:-}" ]; then
    H=$(echo $HYST | tr a-z A-Z)
    sed -i -E "/^IO_PORT \"bclk\"/ s/;\s*$/ HYSTERESIS=$H;/" "$W/pins.cst"
    grep -q "HYSTERESIS=$H" "$W/pins.cst" || { echo "could not set hysteresis"; exit 1; }
fi
sed -e "s/@BOARD@/$board/g; s/@BOARDNAME@/$name/g; s/@NODE_ID@/$id/g; s/@MASTER@/$master/g" \
    -e "s/@BCLK_DIV@/$div/g; s/@CLK_HZ@/$hz/g; s/@GAP@/${GAP:-2000}/g; s/@DST_MASK@/$dst/g" \
    -e "s/@BTN_ACTIVE@/$btn/g; s/@LED_ACTIVE@/$ledact/g; s/@LED_HI@/$ledhi/g; s/@LED_MAP@/$ledmap/g" \
    bench_board.vhdl.in > "$W/bench_$board.vhdl"
period=$(python3 -c "print(round(1e9/$hz,3))")
{
    echo "create_clock -name clk -period $period [get_ports {clk}]"
    [ $master = false ] && echo "create_clock -name bclk -period 74 [get_ports {bclk}]"
} > "$W/bench.sdc"
{
    echo "set_device -name $dev $part"
    for f in kbus_pkg kbus_arbiter kbus_engine kbus_sync kbus_dpram kbus_regs kbus_node \
             kbus_exerciser kbus_bench_report kbus_alive kbus_bench_top; do
        echo "add_file -type vhdl ../../../rtl/$f.vhdl"
    done
    echo "add_file -type vhdl bench_$board.vhdl"
    echo "add_file -type cst pins.cst"
    echo "add_file -type sdc bench.sdc"
    echo "set_option -top_module bench_$board"
    echo "set_option -output_base_name $tag"
    echo "set_option -vhdl_std vhd2008"
    [ -n "$extra" ] && echo "$extra"
    echo "run all"
} > "$W/build.tcl"

( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
rpt="$W/impl/pnr/$tag.rpt.txt"
if [ -f "$W/impl/pnr/$tag.fs" ]; then
    echo "== $tag: built  ->  $W/impl/pnr/$tag.fs"
    grep -aE "^ *(Logic|Register|BSRAM|  --LUT)" "$rpt" | head -5
    grep -aiE "Max Frequency|clk +[0-9.]+\(MHz\)" "$W/impl/pnr/$tag.tr.html" 2>/dev/null | head -2 || true
else
    echo "== $tag: FAILED"; grep -aiE "^ERROR|error" "$W/build.log" | head -8
    exit 1
fi
