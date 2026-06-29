#!/bin/bash
# Compile + elaborate tb_boot_copy (boot ROM -> RAM -> CPU pipeline test)
set -e
cd "$(dirname "$0")"

rm -rf work_bc/
mkdir -p work_bc/
W="--workdir=work_bc"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
STD0="--std=93 -fsynopsys -frelaxed"   # core files compiled without -fexplicit in compile.sh

echo "Compiling primitive wrappers..."
ghdl -a $STD0 $W BlockRam_sim.vhdl
ghdl -a $STD0 $W DistrRam_sim.vhdl

echo "Compiling CPU core..."
ghdl -a $STD0 $W ../src/uCmdBits.vhdl
ghdl -a $STD0 $W ../src/KronosTypes.vhdl
ghdl -a $STD0 $W ../src/Microcode.vhdl
ghdl -a $STD  $W ../src/ALU.vhdl
ghdl -a $STD  $W Decode_sim.vhdl
ghdl -a $STD  $W InstructionCache_sim.vhdl
ghdl -a $STD  $W DataCacheFM_sim.vhdl
ghdl -a $STD  $W DataStorage_sim.vhdl
ghdl -a $STD  $W Kronos_sim.vhdl

echo "Compiling BootROM..."
ghdl -a $STD $W ../src/BootROM.vhdl

echo "Compiling testbench tb_boot_copy..."
ghdl -a $STD $W tb_boot_copy.vhdl

echo "Elaborating..."
ghdl -e $STD $W tb_boot_copy
echo "=== OK: build complete ==="
