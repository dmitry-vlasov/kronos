#!/bin/bash

# GHDL compilation script for UART decode test

echo "=== UART Decode Test Compilation ==="
echo ""

# Clean previous compilation
echo "Cleaning previous build..."
rm -rf work/
mkdir -p work/

# Set error handling
set -e

# Compile UARTtoLCD component
echo ""
echo "Compiling UART components..."

echo "  - UARTtoLCD.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work ../src/UARTtoLCD.vhdl

# Compile testbench
echo ""
echo "Compiling testbench..."
echo "  - tb_uart_decode.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_decode.vhdl

# Elaborate
echo ""
echo "Elaborating design..."
ghdl -e --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_decode

echo ""
echo "=== Compilation successful! ==="
echo ""
echo "Run simulation with: ghdl -r --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_decode --stop-time=2ms"
echo ""
