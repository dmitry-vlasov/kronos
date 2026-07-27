set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type vhdl ../5.0/cpu/uCmdBits.vhdl
add_file -type vhdl ../onechipbook_kronos/src/Microcode.vhdl
add_file -type vhdl src/Decode.vhdl
set_option -top_module Decode
set_option -output_base_name p_decpnr
run all
