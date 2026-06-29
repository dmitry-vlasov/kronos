#!/usr/bin/env python3
"""
Trace ALL register writes - VCD parser version 2
"""

import re

current_time = 0
z_addr2 = None
z_bus = None
last_z_addr2 = None

print("=" * 100)
print("TRACING ALL REGISTER WRITES (via z_addr2 signal)")
print("=" * 100)
print()

write_events = []

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.rstrip('\n')

        if line.startswith('#'):
            current_time = int(line[1:])
            continue

        # Match binary value changes: "b01010 SIGNAL_ID"
        match = re.match(r'^b([01xzXZ]+)\s+(.+)$', line)
        if match:
            value = match.group(1)
            sig_id = match.group(2)

            # Check for z_addr2 (signal K")
            if 'K' in sig_id and '"' in sig_id:
                last_z_addr2 = z_addr2
                z_addr2 = value

                # Detect address change
                if last_z_addr2 is not None and z_addr2 != last_z_addr2:
                    try:
                        addr_val = int(z_addr2, 2)

                        # Get bus value if available
                        bus_val = int(z_bus, 2) if z_bus and 'x' not in z_bus.lower() and 'z' not in z_bus.lower() else -1

                        event = f"WRITE to R{addr_val:02X}"
                        if addr_val == 0x03:
                            event = "*** WRITE to R03 ***"
                        elif addr_val == 0x1F:
                            event = "WRITE to CONST"
                        elif addr_val == 0x18:
                            event = "WRITE to TLB"

                        write_events.append({
                            'time': current_time,
                            'addr': addr_val,
                            'value': bus_val,
                            'event': event
                        })
                    except:
                        pass

            # Check for z_bus from DataStorage (signal )")
            elif ')' in sig_id and '"' in sig_id:
                z_bus = value

        if current_time > 5000000000:  # 5 microseconds in picoseconds
            break

# Print write events
print(f"{'Time (ps)':<12} {'Register':<10} {'Value':<14} {'Event'}")
print("-" * 100)

for evt in write_events[:100]:
    val_str = f"0x{evt['value']:08X}" if evt['value'] >= 0 else "INVALID"
    print(f"{evt['time']:<12} R{evt['addr']:02X}        {val_str:<14} {evt['event']}")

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
    elif addr == 0x0F:
        reg_name = "F (flags)"
    print(f"  {reg_name}: {reg_counts[addr]} writes")
