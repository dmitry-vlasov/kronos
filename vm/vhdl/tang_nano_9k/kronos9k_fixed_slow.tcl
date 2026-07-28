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

set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5

set OCB ../onechipbook_kronos/src
set CPU ../5.0/cpu

# --- CPU core and its storage -------------------------------------------
add_file -type vhdl $OCB/KronosTypes.vhdl
add_file -type vhdl src/BlockRam.vhdl
add_file -type vhdl src/DistrRam.vhdl
add_file -type vhdl $CPU/uCmdBits.vhdl
add_file -type vhdl $OCB/Microcode.vhdl
# KronosALU/Kronos are board-local RENAME-ONLY forks: Gowin's fabric primitive
# is also called `ALU` and the encrypted PSRAM IP instantiates it, so a work.ALU
# shadows it and the IP collapses to a black box. See src/KronosALU.vhdl header.
add_file -type vhdl src/KronosALU.vhdl
add_file -type vhdl src/Decode.vhdl
add_file -type vhdl $CPU/InstructionCache.vhdl
add_file -type vhdl src/DataCacheFM_dm_fixed.vhdl
add_file -type vhdl $OCB/DataStorage.vhdl
add_file -type vhdl src/Kronos.vhdl

# --- peripherals kept in the serial-console configuration ----------------
add_file -type vhdl $OCB/sd_reader.vhdl
add_file -type vhdl $OCB/sd_disk_controller.vhdl
add_file -type vhdl $OCB/dl11_console.vhdl
add_file -type vhdl $OCB/perf_report.vhdl

# --- generated Gowin PSRAM IP (encrypted core) --------------------------
add_file -type verilog src/psram_ip/psram_memory_interface_hs_2ch/psram_memory_interface_hs_2ch.v

# --- probe top and pins --------------------------------------------------
add_file -type vhdl src/BlockRamDC.vhdl
add_file -type vhdl src/psram_controller.vhdl
add_file -type vhdl src/TangNano9K_slow.vhdl


add_file -type cst  tangnano9k.cst
add_file -type sdc  kronos9k_slow.sdc
set_option -top_module TangNano9K_slow
set_option -output_base_name kronos9k_fixed_slow
set_option -vhdl_std vhd2008

run all
