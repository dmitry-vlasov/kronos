set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type vhdl ../onechipbook_kronos/src/sd_reader.vhdl
add_file -type vhdl ../onechipbook_kronos/src/sd_disk_controller.vhdl
set_option -top_module sd_disk_controller
set_option -output_base_name p_disk
run syn
