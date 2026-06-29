#!/usr/bin/env python3
"""
Analyze the bus transaction pattern to understand the post-init loop
"""

import re

current_time = 0
bus_transactions = []

# VCD signal IDs from header inspection
# STB signal, CYC signal, address, data, WE, ACK

print("=" * 100)
print("ANALYZING BUS TRANSACTION PATTERN")
print("=" * 100)
print()

# Parse VCD to extract bus transactions
with open('kronos.vcd', 'r') as f:
    # First, find signal IDs
    signals = {}
    in_header = True

    for line in f:
        line = line.rstrip('\n')

        if line.startswith('$enddefinitions'):
            in_header = False
            continue

        if in_header:
            # Parse signal definitions
            if '$var' in line:
                match = re.search(r'\$var \w+ \d+ (\S+) (\S+)', line)
                if match:
                    sig_id = match.group(1)
                    sig_name = match.group(2)
                    signals[sig_id] = sig_name
            continue

        # Parse value changes
        if line.startswith('#'):
            current_time = int(line[1:])
            continue

# Print discovered signals
print("Discovered signals:")
for sig_id, sig_name in sorted(signals.items(), key=lambda x: x[1]):
    if any(x in sig_name for x in ['stb', 'cyc', 'adr', 'dat', 'we', 'ack', 'STB', 'CYC', 'ADR', 'DAT', 'WE', 'ACK']):
        print(f"  {sig_id:10} -> {sig_name}")
