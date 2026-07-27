set_device -name GW2A-18C GW2A-LV18PG256C8/I7
add_file -type verilog src/psram_ip/psram_memory_interface_hs_2ch/psram_memory_interface_hs_2ch.v
add_file -type vhdl src/psram_controller.vhdl
add_file -type vhdl probes/probe_pc.vhdl
set_option -top_module probe_pc
set_option -output_base_name p_pc
run syn
