#!/usr/bin/env python3
"""
Detailed bus transaction trace
"""

import re

current_time = 0
stb = None
cyc = None
adr = None
dat_o = None
dat_i = None
we = None
ack = None

transactions = []

print("=" * 120)
print("DETAILED WISHBONE BUS TRACE")
print("=" * 120)
print()

with open('kronos.vcd', 'r') as f:
    for line in f:
        line = line.rstrip('\n')

        if line.startswith('#'):
            current_time = int(line[1:])
            continue

        # Match binary value changes
        match = re.match(r'^b([01xzXZ]+)\s+(.+)$', line)
        if not match:
            # Also handle single-bit signals
            match = re.match(r'^([01xzXZ])(.+)$', line)
            if match and len(match.group(2)) <= 3:
                value = match.group(1)
                sig_id = match.group(2)

                # Track single-bit signals
                if sig_id == '<' or sig_id == 'z' or sig_id == 'h"':  # stb_o
                    stb = value
                elif sig_id == '=' or sig_id == 'y' or sig_id == 'g"':  # cyc_o
                    cyc = value
                elif sig_id == '>' or sig_id == '|' or sig_id == 'j"':  # ack_i
                    old_ack = ack
                    ack = value

                    # Transaction completes on ack edge
                    if stb == '1' and old_ack == '0' and ack == '1':
                        try:
                            addr_val = int(adr, 2) if adr and 'x' not in adr.lower() else -1
                            data_o_val = int(dat_o, 2) if dat_o and 'x' not in dat_o.lower() else -1
                            data_i_val = int(dat_i, 2) if dat_i and 'x' not in dat_i.lower() else -1

                            transactions.append({
                                'time': current_time,
                                'addr': addr_val,
                                'data_o': data_o_val,
                                'data_i': data_i_val,
                                'we': we == '1'
                            })
                        except:
                            pass

                elif sig_id in ['?', 'A']:  # we_o
                    we = value

            continue

        value = match.group(1)
        sig_id = match.group(2)

        # Track multi-bit signals
        if sig_id == '8' or sig_id == 'u' or sig_id == 'c"':  # adr_o
            adr = value
        elif sig_id == ':' or sig_id == 'w' or sig_id == 'e"':  # dat_o
            dat_o = value
        elif sig_id == '9' or sig_id == 'v' or sig_id == 'd"':  # dat_i
            dat_i = value

        # Stop after reasonable time
        if current_time > 150000000000:  # 150 microseconds
            break

# Analyze transactions
print(f"{'Time (ns)':<12} {'Address':<12} {'Data Out':<12} {'Data In':<12} {'Type':<8} {'Notes'}")
print("-" * 120)

for i, txn in enumerate(transactions[:200]):  # First 200 transactions
    time_ns = txn['time'] / 1000000  # ps to ns
    addr_str = f"0x{txn['addr']:06X}" if txn['addr'] >= 0 else "INVALID"
    data_o_str = f"0x{txn['data_o']:08X}" if txn['data_o'] >= 0 else "INVALID"
    data_i_str = f"0x{txn['data_i']:08X}" if txn['data_i'] >= 0 else "INVALID"
    type_str = "WRITE" if txn['we'] else "READ"

    # Add notes for interesting addresses
    notes = ""
    if txn['addr'] == 0x192:
        notes = "Instruction fetch?"
    elif txn['addr'] & 0x7F0000 == 0x520000:
        notes = "I/O space?"
    elif txn['addr'] == 0:
        notes = "Reset vector?"

    print(f"{time_ns:<12.3f} {addr_str:<12} {data_o_str:<12} {data_i_str:<12} {type_str:<8} {notes}")

print()
print(f"Total transactions: {len(transactions)}")
print()

# Analyze address patterns
addr_counts = {}
for txn in transactions:
    addr = txn['addr']
    addr_counts[addr] = addr_counts.get(addr, 0) + 1

print("Address access frequency:")
for addr in sorted(addr_counts.keys()):
    addr_str = f"0x{addr:06X}" if addr >= 0 else "INVALID"
    print(f"  {addr_str}: {addr_counts[addr]} accesses")

print()

# Check for repeating patterns
if len(transactions) > 10:
    print("Pattern analysis:")
    first_addrs = [f"0x{t['addr']:X}" if t['addr'] >= 0 else '?' for t in transactions[:10]]
    last_addrs = [f"0x{t['addr']:X}" if t['addr'] >= 0 else '?' for t in transactions[-10:]]
    print(f"  First 10 addresses: {first_addrs}")
    print(f"  Last 10 addresses:  {last_addrs}")
