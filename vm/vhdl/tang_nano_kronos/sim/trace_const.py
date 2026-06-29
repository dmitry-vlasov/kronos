#!/usr/bin/env python3
"""
Trace CONST register (0x1F) writes
"""

import re

current_time = 0
z_addr2 = None
z_bus = None

print("=" * 100)
print("TRACING CONST REGISTER (address 0x1F) WRITES")
print("=" * 100)
print()
print(f"{'Time (ps)':<12} {'z_addr2':<10} {'z_bus':<12} {'Decimal'}")
print("-" * 100)

def parse_value(line):
    if line.startswith('b'):
        match = re.match(r'b([01xz]+)\s+(.+)', line)
        if match:
            return match.group(1), match.group(2)
    return None, None

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.strip()
        
        if line.startswith('#'):
            current_time = int(line[1:])
            continue
        
        value, sig_id = parse_value(line)
        if value is None:
            continue
        
        if sig_id == 'K"':  # z_addr2
            z_addr2 = value
        elif sig_id == ')\"':  # z_bus from DataStorage
            z_bus = value
            
            # Check if this is a CONST write
            if z_addr2 and int(z_addr2, 2) == 0x1F:
                try:
                    bus_val = int(z_bus, 2)
                    print(f"{current_time:<12} 0x{int(z_addr2,2):02X}       0x{bus_val:08X}   {bus_val}")
                except:
                    print(f"{current_time:<12} 0x{int(z_addr2,2):02X}       {z_bus:<12}  (invalid)")
        
        if current_time > 5000000:
            break

print()
print("These are the values being loaded into the CONST register")
