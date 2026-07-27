set_device -name GW2A-18C GW2A-LV18PG256C8/I7
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl probes/probe_bw41.vhdl
set_option -top_module probe_bw41
set_option -output_base_name p_bw41
run syn
