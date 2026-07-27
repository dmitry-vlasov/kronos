set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type vhdl ../onechipbook_kronos/src/dl11_console.vhdl
set_option -top_module dl11_console
set_option -output_base_name p_dl11
run syn
