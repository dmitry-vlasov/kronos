#!/bin/bash
# The video return-path probe pair (doc/GPU.md step 2b), both halves:
#   ./build_probe.sh        -> work/ocb/output_files/vid_probe_ocb.sof (+ .pof)   host, Quartus 11.0
#                              work/20k/impl/pnr/vid_probe_20k.fs                 20K, Gowin gw_sh
#   ./build_probe.sh host | 20k    one half only
#
# Load them (SRAM on both ends -- a probe is not a bus node and never goes into a flash):
#   20K:  openFPGALoader -b tangnano20k work/20k/impl/pnr/vid_probe_20k.fs
#         (the carrier's USB-C; the host's bus build may stay in the Cyclone meanwhile,
#          the probe drives none of the bus pads)
#   host: "$QUARTUS_BIN/quartus_pgm" -c <cable> -m JTAG -o "P;work/ocb/output_files/vid_probe_ocb.sof"
#         if the Blaster can reach the JTAG header; otherwise the EPCS route of
#         ../../onechipbook_kronos/tools/flash.sh with the .pof, and flash kronos_onechip
#         back afterwards (as the vga_probe was used).
# Then: the console UART (DB9 #1, 57600) prints one line a second,
#   VP l=0540 f=0326 n=XXXXXXXX e=XXXXXXXX XXXXXXXX XXXXXXXX XXXXXXXX
# (l = PCLK per line, f = lines per frame, n = pixels compared, e = mismatches per band,
# hex), the panel shows the four grey bands, the board's reset button zeroes the counters.
# The pins are the PROVISIONAL plan of doc/GPU.md 10, each in ONE place below.
set -e
cd "$(dirname "$0")"
Q=${QUARTUS_BIN:-$HOME/altera/11.0/quartus/bin}
GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
WHAT=${1:-all}

build_host() {
    local W=work/ocb; rm -rf "$W"; mkdir -p "$W"
    # slot contact -> Cyclone pin (doc/ONECHIPBOOK_PINOUT.md): VD0..7 on contacts 9-14, 16, 17
    local VD=(132 133 134 135 136 137 138 139)
    {
cat <<'Q'
set_global_assignment -name FAMILY "Cyclone"
set_global_assignment -name DEVICE EP1C12Q240C8
set_global_assignment -name TOP_LEVEL_ENTITY vid_probe_ocb
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
set_global_assignment -name RESERVE_ALL_UNUSED_PINS_NO_OUTPUT_GND "AS INPUT TRI-STATED"
set_global_assignment -name VHDL_FILE ../../probe_uart_tx.vhdl
set_global_assignment -name VHDL_FILE ../../vid_probe_ocb.vhdl
set_global_assignment -name SDC_FILE vid_probe_ocb.sdc
set_location_assignment PIN_28  -to clk
set_location_assignment PIN_153 -to rst_n
set_location_assignment PIN_3   -to uart_txd
# the video bundle from the slot: PCLK on contact 8 = DPCLK5, HS/VS on contacts 18/19
set_location_assignment PIN_131 -to pclk
set_location_assignment PIN_140 -to hs_i
set_location_assignment PIN_141 -to vs_i
set_instance_assignment -name FAST_INPUT_REGISTER ON -to hs_i
set_instance_assignment -name FAST_INPUT_REGISTER ON -to vs_i
set_instance_assignment -name FAST_INPUT_REGISTER ON -to vd_i[*]
set_location_assignment PIN_43  -to led[0]
set_location_assignment PIN_44  -to led[1]
set_location_assignment PIN_45  -to led[2]
set_location_assignment PIN_46  -to led[3]
set_location_assignment PIN_47  -to led[4]
set_location_assignment PIN_48  -to led[5]
set_location_assignment PIN_49  -to led[6]
set_location_assignment PIN_50  -to led[7]
set_location_assignment PIN_240 -to led[8]
# the VGA DAC, as kronos_onechip.qsf
set_location_assignment PIN_75 -to vga_hsync
set_location_assignment PIN_74 -to vga_vsync
set_location_assignment PIN_104 -to vga_r[5]
set_location_assignment PIN_101 -to vga_r[4]
set_location_assignment PIN_100 -to vga_r[3]
set_location_assignment PIN_99 -to vga_r[2]
set_location_assignment PIN_98 -to vga_r[1]
set_location_assignment PIN_95 -to vga_r[0]
set_location_assignment PIN_94 -to vga_g[5]
set_location_assignment PIN_93 -to vga_g[4]
set_location_assignment PIN_88 -to vga_g[3]
set_location_assignment PIN_87 -to vga_g[2]
set_location_assignment PIN_86 -to vga_g[1]
set_location_assignment PIN_85 -to vga_g[0]
set_location_assignment PIN_84 -to vga_b[5]
set_location_assignment PIN_83 -to vga_b[4]
set_location_assignment PIN_82 -to vga_b[3]
set_location_assignment PIN_79 -to vga_b[2]
set_location_assignment PIN_78 -to vga_b[1]
set_location_assignment PIN_77 -to vga_b[0]
Q
    for i in "${!VD[@]}"; do echo "set_location_assignment PIN_${VD[$i]} -to vd_i[$i]"; done
    } > "$W/vid_probe_ocb.qsf"
    cat > "$W/vid_probe_ocb.sdc" <<'S'
create_clock -name clk  -period 46.560 [get_ports {clk}]
create_clock -name pclk -period 15.380 [get_ports {pclk}]
set_clock_groups -asynchronous -group {clk} -group {pclk}
# centre-aligned at the source: the data changes on PCLK's FALLING edge (plus 1.5-2.5 ns
# of pad, 100 R and trace), the host samples on the rising edge half a period later
set_input_delay -clock pclk -clock_fall -max 2.5 [get_ports {hs_i vs_i vd_i[*]}]
set_input_delay -clock pclk -clock_fall -min 1.5 [get_ports {hs_i vs_i vd_i[*]}]
set_false_path -from [get_ports {rst_n}] -to *
set_false_path -from * -to [get_ports {led[*] uart_txd vga_*}]
S
    echo 'PROJECT_REVISION = "vid_probe_ocb"' > "$W/vid_probe_ocb.qpf"
    ( cd "$W" && "$Q/quartus_sh" --flow compile vid_probe_ocb > build.log 2>&1 ) \
        || { grep -a "^Error" "$W/build.log" | head; return 1; }
    ( cd "$W" && "$Q/quartus_cpf" -c -d EPCS4 output_files/vid_probe_ocb.sof output_files/vid_probe_ocb.pof > cpf.log 2>&1 )
    grep -a "Total logic elements  \|Total memory bits     \|; M4Ks   " "$W/output_files/vid_probe_ocb.fit.rpt" | head -3
    echo "== host built -> $W/output_files/vid_probe_ocb.sof (and .pof)"
}

build_20k() {
    local W=work/20k; rm -rf "$W"; mkdir -p "$W"
    local VD=(15 16 17 18 19 20 26 79)       # VD0..7 on the module's header: LED0-5, LCD_VS, WS2812 (GPU.md 10; 26 as wired 2026-11-22)
    {
        echo 'IO_LOC "clk_27mhz" 4; IO_PORT "clk_27mhz" IO_TYPE=LVCMOS33 PULL_MODE=NONE;'
        echo 'IO_LOC "uart_txd" 69; IO_PORT "uart_txd" IO_TYPE=LVCMOS33;'
        echo 'IO_LOC "pclk" 49;  IO_PORT "pclk" IO_TYPE=LVCMOS33 DRIVE=8;'
        echo 'IO_LOC "hs" 54;    IO_PORT "hs" IO_TYPE=LVCMOS33 DRIVE=8;'
        echo 'IO_LOC "vs" 55;    IO_PORT "vs" IO_TYPE=LVCMOS33 DRIVE=8;'
        echo 'IO_LOC "pa_en" 51; IO_PORT "pa_en" IO_TYPE=LVCMOS33;'
        for i in "${!VD[@]}"; do echo "IO_LOC \"vd[$i]\" ${VD[$i]}; IO_PORT \"vd[$i]\" IO_TYPE=LVCMOS33 DRIVE=8;"; done
    } > "$W/vid_probe_20k.cst"
    printf 'create_clock -name clk_27mhz -period 37.037 [get_ports {clk_27mhz}]\ncreate_clock -name vclk -period 15.432 [get_nets {vclk}]\n' > "$W/vid_probe_20k.sdc"
    {
        echo "set_device -name GW2AR-18C GW2AR-LV18QN88C8/I7"
        echo "add_file -type vhdl ../../probe_uart_tx.vhdl"
        echo "add_file -type vhdl ../../vid_probe_20k.vhdl"
        echo "add_file -type cst vid_probe_20k.cst"
        echo "add_file -type sdc vid_probe_20k.sdc"
        echo "set_option -top_module vid_probe_20k"
        echo "set_option -output_base_name vid_probe_20k"
        echo "set_option -vhdl_std vhd2008"
        # pads 54/55/56 (HS, VS, later AUDIO) are the package's SSPI configuration
        # pins -- plain IO once the option is set, as in Sipeed's own audio demo
        echo "set_option -use_sspi_as_gpio 1"
        echo "run all"
    } > "$W/build.tcl"
    ( cd "$W" && LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" build.tcl > build.log 2>&1 ) || true
    [ -f "$W/impl/pnr/vid_probe_20k.fs" ] || { grep -ai "error" "$W/build.log" | head; return 1; }
    grep -a "Logic\|Register\|BSRAM\|Max Frequency\|vclk" "$W"/impl/pnr/vid_probe_20k.rpt.txt "$W"/impl/pnr/vid_probe_20k_tr_content.html 2>/dev/null | sed 's/<[^>]*>//g' | grep -v "^\s*$" | head -8
    echo "== 20K built -> $W/impl/pnr/vid_probe_20k.fs"
}

st=0
case "$WHAT" in
    host) build_host || st=1 ;;
    20k)  build_20k  || st=1 ;;
    all)  build_20k  || st=1; build_host || st=1 ;;
    *) echo "usage: $0 [host|20k|all]"; exit 2 ;;
esac
exit $st
