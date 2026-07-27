# Phase-0 fit probe -- gw_sh build script.
#
#   cd vm/vhdl/tang_nano_9k
#   ~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh phase0_fit.tcl
#
# Answers one question: total Logic against the GW1NR-9C's 8,640 units.
# Read impl/pnr/phase0_fit.rpt.txt when it finishes. See doc/DESIGN.md section 4.
#
# File order follows onechipbook_kronos/kronos_onechip.qsf -- packages and
# entities before their users. BlockRam and DistrRam are the Tang Nano copies
# (inferred Gowin BSRAM); everything else is shared with the OneChipBook build.

set_device -name GW2A-18C GW2A-LV18PG256C8/I7




# --- CPU core and its storage -------------------------------------------
add_file -type vhdl ../onechipbook_kronos/src/KronosTypes.vhdl
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl src/DistrRam.vhdl
add_file -type vhdl ../5.0/cpu/uCmdBits.vhdl
add_file -type vhdl ../onechipbook_kronos/src/Microcode.vhdl
# KronosALU/Kronos are board-local RENAME-ONLY forks: Gowin's fabric primitive
# is also called `ALU` and the encrypted PSRAM IP instantiates it, so a work.ALU
# shadows it and the IP collapses to a black box. See src/KronosALU.vhdl header.
add_file -type vhdl src/KronosALU.vhdl
add_file -type vhdl ../5.0/cpu/Decode.vhdl
add_file -type vhdl ../5.0/cpu/InstructionCache.vhdl
add_file -type vhdl ../onechipbook_kronos/src/DataCacheFM.vhdl
add_file -type vhdl ../onechipbook_kronos/src/DataStorage.vhdl
add_file -type vhdl src/Kronos.vhdl

# --- peripherals kept in the serial-console configuration ----------------
add_file -type vhdl ../onechipbook_kronos/src/sd_reader.vhdl
add_file -type vhdl ../onechipbook_kronos/src/sd_disk_controller.vhdl
add_file -type vhdl ../onechipbook_kronos/src/dl11_console.vhdl
add_file -type vhdl ../onechipbook_kronos/src/perf_report.vhdl

# --- generated Gowin PSRAM IP (encrypted core) --------------------------
add_file -type verilog ../tang_nano_9k/src/psram_ip/psram_memory_interface_hs_2ch/psram_memory_interface_hs_2ch.v

# --- probe top and pins --------------------------------------------------
add_file -type vhdl src/phase0_fit.vhdl


set_option -top_module phase0_fit
set_option -output_base_name breakdown
set_option -vhdl_std vhd2008

run syn
