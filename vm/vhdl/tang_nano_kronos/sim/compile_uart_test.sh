#!/bin/bash

# GHDL compilation script for UART test

echo "=== UART Communication Test Compilation ==="
echo ""

# Clean previous compilation
echo "Cleaning previous build..."
rm -rf work/
mkdir -p work/

# Set error handling
set -e

# Compile SerialPort components
echo ""
echo "Compiling UART components..."

echo "  - FIFO.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work ../src/FIFO.vhdl

echo "  - SerialPort.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work ../src/SerialPort.vhdl

echo "  - UARTtoLCD.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work ../src/UARTtoLCD.vhdl

# Compile testbench
echo ""
echo "Compiling testbench..."
echo "  - tb_uart_test.vhdl"
ghdl -a --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_test.vhdl

# Elaborate
echo ""
echo "Elaborating design..."
ghdl -e --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_test

echo ""
echo "=== Compilation successful! ==="
echo ""
echo "Run simulation with: ghdl -r --std=93 -fsynopsys -frelaxed --workdir=work tb_uart_test --stop-time=5ms"
echo ""
