#!/bin/bash

# Run GHDL simulation

echo "=== Running Kronos CPU Simulation ==="
echo ""

ghdl -r --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work tb_kronos_simple \
    --stop-time=150us \
    --vcd=kronos.vcd \
    --ieee-asserts=disable

echo ""
echo "=== Simulation complete ==="
echo ""
