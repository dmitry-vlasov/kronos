#!/usr/bin/env python3
"""
Trace register R03 operations
R03 = register address 0x03
"""

import re

# Signal IDs
# Y = z_addr (5 bits) - which register is being written
# P = z_bus (32 bits) - value being written
# K" = z_addr2 (5 bits) - delayed write address
# )" = z_bus (32 bits) - in DataStorage

def parse_vcd_value(line):
    """Parse VCD value change"""
    if line.startswith('b'):
        match = re.match(r'b([01xz]+)\s+(.+)', line)
        if match:
            return match.group(1), match.group(2)
    return None, None

current_time = 0
z_addr = None
z_bus = None
z_addr2 = None

print("=" * 100)
print("TRACING REGISTER R03 (address 0x03) WRITES")
print("=" * 100)
print()
print(f"{'Time (ps)':<12} {'z_addr':<8} {'z_addr2':<8} {'z_bus':<12} {'Event'}")
print("-" * 100)

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.strip()
        
        if line.startswith('#'):
            current_time = int(line[1:])
            continue
        
        value, sig_id = parse_vcd_value(line)
        if value is None:
            continue
        
        # Track signals
        if sig_id == 'Y':  # z_addr
            z_addr = value
        elif sig_id == 'P':  # z_bus
            z_bus = value
        elif sig_id == 'K"':  # z_addr2
            old_z_addr2 = z_addr2
            z_addr2 = value
            
            # Check if writing to R03
            if z_addr2 is not None:
                addr_val = int(z_addr2, 2)
                if addr_val == 0x03:
                    bus_val = int(z_bus, 2) if z_bus else 0
                    print(f"{current_time:<12} {z_addr if z_addr else 'N/A':<8} {z_addr2:<8} 0x{bus_val:08X}  WRITE TO R03")
        
        # Stop after 5ms
        if current_time > 5000000:
            break

print()
print("Analysis: If no writes appear, R03 is never being initialized!")
