set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl probes/probe_bram.vhdl
set_option -top_module probe_bram26
set_option -output_base_name p_b26
run syn
