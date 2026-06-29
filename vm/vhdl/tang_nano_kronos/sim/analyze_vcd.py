#!/usr/bin/env python3
"""
Simple VCD parser to extract key signals from Kronos CPU simulation
Focuses on microcode execution to find why CPU is stuck
"""

import re
import sys

def parse_vcd(filename, max_time=50000):  # Stop after 50us
    """Parse VCD file and extract key signals"""

    # Signals we care about
    signals_of_interest = [
        'u_adr',      # Microcode address
        'u_cmd',      # Microcode command
        'stall',      # CPU stalled
        'reset',      # Reset signal
        'wb_stb',     # Wishbone strobe
        'wb_cyc',     # Wishbone cycle
        'cpu_halted', # CPU halted
        'ready',      # Decode ready
    ]

    signal_ids = {}
    signal_values = {}
    current_time = 0
    timeline = []

    with open(filename, 'r') as f:
        in_header = True

        for line in f:
            line = line.strip()

            if line.startswith('$var'):
                # Parse variable declaration
                # $var wire 1 ! reset $end
                parts = line.split()
                if len(parts) >= 5:
                    sig_name = parts[4]
                    sig_id = parts[3]

                    for soi in signals_of_interest:
                        if sig_name.endswith(soi) or sig_name == soi:
                            signal_ids[sig_id] = sig_name
                            signal_values[sig_name] = 'x'
                            break

            elif line.startswith('$enddefinitions'):
                in_header = False
                print(f"Found {len(signal_ids)} signals of interest")
                for sid, name in signal_ids.items():
                    print(f"  {sid} -> {name}")
                print()

            elif not in_header:
                if line.startswith('#'):
                    # Time stamp
                    new_time = int(line[1:])

                    if new_time > max_time:
                        break

                    if new_time != current_time and current_time > 0:
                        # Record state at previous time
                        timeline.append((current_time, dict(signal_values)))

                    current_time = new_time

                elif line:
                    # Value change
                    # Format: 0! or b0101 identifier
                    if line[0] in '01xz':
                        value = line[0]
                        sig_id = line[1:]
                        if sig_id in signal_ids:
                            signal_values[signal_ids[sig_id]] = value
                    elif line.startswith('b'):
                        match = re.match(r'b([01xz]+)\s+(.+)', line)
                        if match:
                            value = match.group(1)
                            sig_id = match.group(2)
                            if sig_id in signal_ids:
                                signal_values[signal_ids[sig_id]] = value

    # Add final state
    if current_time > 0:
        timeline.append((current_time, dict(signal_values)))

    return timeline

def format_binary(value, width=None):
    """Format binary value for display"""
    if value == 'x':
        return 'X'
    if value == 'z':
        return 'Z'
    if value in '01':
        return value

    # Already binary string
    if width and len(value) < width:
        value = value.zfill(width)

    # Convert to hex if long enough
    if len(value) >= 8:
        try:
            hex_val = hex(int(value, 2))[2:].upper().zfill(len(value)//4)
            return f"0x{hex_val}"
        except:
            return value

    return value

def main():
    if len(sys.argv) < 2:
        filename = 'kronos.vcd'
    else:
        filename = sys.argv[1]

    print(f"Parsing {filename}...")
    print()

    timeline = parse_vcd(filename, max_time=2000000)  # 2ms

    print(f"Found {len(timeline)} time points")
    print()

    # Find interesting events
    print("=" * 120)
    print("MICROCODE EXECUTION TRACE")
    print("=" * 120)
    print(f"{'Time (ps)':<12} {'uAddr':<8} {'STB':<4} {'CYC':<4} {'Stall':<6} {'Reset':<6} {'Ready':<6} {'Halted':<7}")
    print("-" * 120)

    last_u_adr = None
    event_count = 0

    for time, signals in timeline:
        u_adr = signals.get('u_adr', 'x')
        stall = signals.get('stall', 'x')
        reset = signals.get('reset', 'x')
        wb_stb = signals.get('wb_stb', 'x')
        wb_cyc = signals.get('wb_cyc', 'x')
        cpu_halted = signals.get('cpu_halted', 'x')
        ready = signals.get('ready', 'x')

        # Only print when something interesting changes
        if u_adr != last_u_adr or event_count < 20 or (event_count % 100) == 0:
            u_adr_fmt = format_binary(u_adr, 11)

            print(f"{time:<12} {u_adr_fmt:<8} {wb_stb:<4} {wb_cyc:<4} {stall:<6} {reset:<6} {ready:<6} {cpu_halted:<7}")

            last_u_adr = u_adr
            event_count += 1

    print()
    print(f"Processed {event_count} events")

if __name__ == "__main__":
    main()
