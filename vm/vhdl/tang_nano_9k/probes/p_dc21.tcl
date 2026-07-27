set_device -name GW2A-18C GW2A-LV18PG256C8/I7
add_file -type vhdl ../onechipbook_kronos/src/KronosTypes.vhdl
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl ../onechipbook_kronos/src/DataCacheFM.vhdl
add_file -type vhdl probes/probe_dcache21.vhdl
set_option -top_module probe_dcache21
set_option -output_base_name p_dc21
run syn
