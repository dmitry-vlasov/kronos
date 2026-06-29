#!/usr/bin/env python3
"""
Trace ALL register writes to understand the write pipeline
"""

import re

current_time = 0
z_addr = None      # Y signal (from Kronos)
z_addr_paren = None  # (" signal
z_addr2 = None     # K" signal (delayed write address)
z_bus_P = None     # P signal (from Kronos)
z_bus_paren = None # )" signal (from DataStorage)

print("=" * 100)
print("TRACING ALL REGISTER WRITES")
print("=" * 100)
print()
print(f"{'Time (ps)':<12} {'z_addr(Y)':<10} {'z_addr(\")':<10} {'z_addr2(K\")':<12} {'z_bus(P)':<12} {'z_bus()\")':<12} {'Event'}")
print("-" * 100)

def parse_value(line):
    if line.startswith('b'):
        match = re.match(r'b([01xz]+)\s+(.+)', line)
        if match:
            return match.group(1), match.group(2)
    return None, None

write_events = []

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.strip()

        if line.startswith('#'):
            current_time = int(line[1:])
            continue

        value, sig_id = parse_value(line)
        if value is None:
            continue

        # Track all z_addr and z_bus signals
        if sig_id == 'Y':  # z_addr from Kronos
            z_addr = value
        elif sig_id == '("':  # z_addr (another instance)
            z_addr_paren = value
        elif sig_id == 'K"' or sig_id == r'K"':  # z_addr2 (delayed)
            old_val = z_addr2
            z_addr2 = value

            # Log whenever z_addr2 changes
            if old_val != z_addr2:
                try:
                    addr_val = int(z_addr2, 2)
                    bus_val = int(z_bus_paren, 2) if z_bus_paren and 'x' not in z_bus_paren.lower() else -1

                    event = f"WRITE to R{addr_val:02X}"
                    if addr_val == 0x03:
                        event = "*** WRITE to R03 ***"
                    elif addr_val == 0x1F:
                        event = "WRITE to CONST"

                    write_events.append({
                        'time': current_time,
                        'addr': addr_val,
                        'value': bus_val,
                        'event': event
                    })

                except:
                    pass

        elif sig_id == 'P':  # z_bus from Kronos
            z_bus_P = value
        elif sig_id == ')"':  # z_bus from DataStorage
            z_bus_paren = value

        if current_time > 5000000:
            break

# Print all write events
for evt in write_events[:100]:  # First 100 writes
    val_str = f"0x{evt['value']:08X}" if evt['value'] >= 0 else "INVALID"
    print(f"{evt['time']:<12} R{evt['addr']:02X} = {val_str:<12}   {evt['event']}")

print()
print(f"Total register writes detected: {len(write_events)}")
print()

# Count writes per register
reg_counts = {}
for evt in write_events:
    addr = evt['addr']
    reg_counts[addr] = reg_counts.get(addr, 0) + 1

print("Register write counts:")
for addr in sorted(reg_counts.keys()):
    reg_name = f"R{addr:02X}"
    if addr == 0x03:
        reg_name = "R03"
    elif addr == 0x1F:
        reg_name = "CONST"
    elif addr == 0x18:
        reg_name = "TLB"
    print(f"  {reg_name}: {reg_counts[addr]} writes")
