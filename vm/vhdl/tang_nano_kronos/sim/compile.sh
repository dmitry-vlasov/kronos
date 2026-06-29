#!/bin/bash

# GHDL compilation script for Kronos CPU simulation

echo "=== Kronos CPU Simulation Compilation ==="
echo ""

# Clean previous compilation
echo "Cleaning previous build..."
rm -rf work/
mkdir -p work/

# Set error handling
set -e

# Compile primitive wrappers first
echo ""
echo "Compiling primitive wrappers..."
echo "  - GowinBlockRam.vhdl"
ghdl -a --std=93 -fsynopsys  -frelaxed --workdir=work BlockRam_sim.vhdl

echo "  - GowinDistrRam.vhdl"
ghdl -a --std=93 -fsynopsys  -frelaxed --workdir=work DistrRam_sim.vhdl

# Compile CPU core files (in dependency order)
echo ""
echo "Compiling CPU core files..."
echo "  - uCmdBits.vhdl"
ghdl -a --std=93 -fsynopsys  -frelaxed --workdir=work ../src/uCmdBits.vhdl

echo "  - KronosTypes.vhdl"
ghdl -a --std=93 -fsynopsys  -frelaxed --workdir=work ../src/KronosTypes.vhdl

echo "  - Microcode.vhdl"
ghdl -a --std=93 -fsynopsys  -frelaxed --workdir=work ../src/Microcode.vhdl

echo "  - ALU.vhdl"
ghdl -a --std=93 -fsynopsys  -fexplicit -frelaxed --workdir=work ../src/ALU.vhdl


echo "  - Decode.vhdl"
ghdl -a --std=93 -fsynopsys  -fexplicit -frelaxed --workdir=work Decode_sim.vhdl

echo "  - InstructionCache.vhdl"
ghdl -a --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work InstructionCache_sim.vhdl

echo "  - DataCacheFM.vhdl"
ghdl -a --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work DataCacheFM_sim.vhdl

echo "  - DataStorage.vhdl"
ghdl -a --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work DataStorage_sim.vhdl

echo "  - Kronos.vhdl"
ghdl -a --std=93 -fsynopsys  -fexplicit -frelaxed --workdir=work Kronos_sim.vhdl

# Compile testbench
echo ""
echo "Compiling testbench..."
echo "  - tb_kronos_simple.vhdl"
ghdl -a --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work tb_kronos_simple.vhdl

# Elaborate
echo ""
echo "Elaborating design..."
ghdl -e --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work tb_kronos_simple

echo ""
echo "=== Compilation successful! ==="
echo ""
echo "Run simulation with: ./run_sim.sh"
echo ""
