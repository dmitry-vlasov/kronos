set_device -name GW2A-18C GW2A-LV18PG256C8/I7
add_file -type vhdl ../onechipbook_kronos/src/KronosTypes.vhdl
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl src/DistrRam.vhdl
add_file -type vhdl ../5.0/cpu/uCmdBits.vhdl
add_file -type vhdl ../onechipbook_kronos/src/Microcode.vhdl
add_file -type vhdl src/KronosALU.vhdl
add_file -type vhdl ../5.0/cpu/Decode.vhdl
add_file -type vhdl ../5.0/cpu/InstructionCache.vhdl
add_file -type vhdl ../onechipbook_kronos/src/DataCacheFM.vhdl
add_file -type vhdl ../onechipbook_kronos/src/DataStorage.vhdl
add_file -type vhdl src/Kronos.vhdl
add_file -type vhdl probes/probe_cpu.vhdl
set_option -top_module probe_cpu
set_option -output_base_name p_cpubig
run syn
