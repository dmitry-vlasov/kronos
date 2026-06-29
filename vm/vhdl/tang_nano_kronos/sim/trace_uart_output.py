#!/usr/bin/env python3
"""
Extract UART output from Kronos simulation VCD file
Monitors writes to address 0x7F000 (UART/console)
"""

import re
import sys

# VCD signal tracking
current_time = 0
wb_adr = None
wb_dat_o = None
wb_we = None
wb_stb = None
wb_cyc = None
wb_ack = None

uart_writes = []

print("=" * 80)
print("TRACING UART OUTPUT - Address 0x7F000")
print("=" * 80)

# Read VCD file
try:
    with open('kronos.vcd', 'r') as f:
        for line_num, line in enumerate(f):
            line = line.rstrip('\n')

            # Time marker
            if line.startswith('#'):
                current_time = int(line[1:])
                continue

            # Parse signal changes
            # Binary values: b10101 SIGNAL_ID
            match_bin = re.match(r'^b([01xzXZ]+)\s+(.+)$', line)
            # Single bit: 0SIGNAL_ID or 1SIGNAL_ID
            match_bit = re.match(r'^([01xzXZ])(.+)$', line)

            if match_bin:
                value = match_bin.group(1)
                sig_id = match_bin.group(2)

                # Look for Wishbone signals from testbench
                # You'll need to identify signal IDs from VCD $var section
                # For now, let's try to detect by pattern

            elif match_bit:
                value = match_bit.group(1)
                sig_id = match_bit.group(2)

            # Stop after reasonable time
            if current_time > 100000000:  # 100 microseconds
                break

except FileNotFoundError:
    print("ERROR: kronos.vcd not found")
    print("Please run simulation first with: ./compile.sh && ./run_sim.sh")
    sys.exit(1)

print("\nNOTE: This script needs signal IDs from VCD $var section")
print("Checking VCD file structure...")

# Alternative approach: Parse the sim output log instead
try:
    print("\nChecking simulation output for UART writes...")
    with open('sim_output.txt', 'r') as f:
        uart_output = []
        for line in f:
            # Look for UART write indicators in the log
            if 'UART' in line or '7F000' in line or '0x7F000' in line:
                print(line.rstrip())
            # Look for character output
            if 'Character:' in line or 'TX:' in line:
                print(line.rstrip())

except FileNotFoundError:
    print("sim_output.txt not found")

print("\nTo properly trace UART output, we need to:")
print("1. Run simulation with UART monitoring enabled")
print("2. Or modify testbench to log UART writes")
