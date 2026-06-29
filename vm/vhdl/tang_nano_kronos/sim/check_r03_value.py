#!/usr/bin/env python3
"""
Check what value R03 actually contains during execution
"""

import re

# We need to track when x_addr or y_addr = 0x03 and see what x_bus/y_bus shows

current_time = 0
x_addr = None
y_addr = None  
x_bus = None
y_bus = None

print("=" * 100)
print("READING REGISTER R03 (address 0x03)")
print("=" * 100)
print()
print(f"{'Time (ps)':<12} {'x_addr':<8} {'y_addr':<8} {'x_bus':<12} {'y_bus':<12} {'Event'}")
print("-" * 100)

def parse_value(line):
    if line.startswith('b'):
        match = re.match(r'b([01xz]+)\s+(.+)', line)
        if match:
            return match.group(1), match.group(2)
    return None, None

events = []

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.strip()
        
        if line.startswith('#'):
            current_time = int(line[1:])
            continue
        
        value, sig_id = parse_value(line)
        if value is None:
            continue
        
        # Track signals (from Kronos top level)
        if sig_id == 'W':  # x_addr
            x_addr = value
        elif sig_id == 'X':  # y_addr  
            y_addr = value
        elif sig_id == 'M':  # x_bus
            x_bus = value
        elif sig_id == 'O':  # y_bus
            y_bus = value
        
        # Check if reading R03
        if x_addr and int(x_addr, 2) == 0x03:
            if x_bus:
                val = int(x_bus, 2) if 'x' not in x_bus.lower() else -1
                if val >= 0:
                    events.append((current_time, 'X', f"0x{val:08X}"))
        
        if y_addr and int(y_addr, 2) == 0x03:
            if y_bus:
                val = int(y_bus, 2) if 'x' not in y_bus.lower() else -1
                if val >= 0:
                    events.append((current_time, 'Y', f"0x{val:08X}"))
        
        if current_time > 5000000:
            break

# Print unique events
seen = set()
for time, reg, value in events:
    key = (reg, value)
    if key not in seen:
        print(f"{time:<12} R03 read via {reg} = {value}")
        seen.add(key)

if not events:
    print("No R03 reads detected!")
else:
    print()
    print(f"Total R03 read events: {len(events)}")
