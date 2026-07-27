# Phase-1 PSRAM soak test -- standalone, no CPU.
#   LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 \
#     ~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh psram_soak.tcl
set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type verilog src/psram_ip/psram_memory_interface_hs_2ch/psram_memory_interface_hs_2ch.v
add_file -type vhdl src/psram_soak.vhdl
add_file -type cst  psram_soak.cst
add_file -type sdc  psram_soak.sdc
set_option -top_module psram_soak
set_option -output_base_name psram_soak
set_option -vhdl_std vhd2008
run all
