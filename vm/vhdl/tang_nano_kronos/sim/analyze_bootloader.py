#!/usr/bin/env python3
"""
Analyze bootloader execution to understand the memory test loop
"""

import re

print("=" * 80)
print("BOOTLOADER EXECUTION ANALYSIS")
print("=" * 80)

# Parse UART output sequence
uart_chars = []
uart_times = []

with open('sim_bootloader_full.txt', 'r') as f:
    for line in f:
        # Extract UART output
        match = re.search(r'@(\d+)ps:.*UART OUTPUT.*: \'(.)\' \(0x([0-9A-Fa-f]+)\)', line)
        if match:
            time_ps = int(match.group(1))
            char = match.group(2)
            hex_val = match.group(3)

            # Skip duplicates (testbench logs twice)
            if not uart_chars or uart_chars[-1] != (time_ps, char):
                uart_chars.append((time_ps, char))
                uart_times.append(time_ps)

# Build output string
output = ''
for time_ps, char in uart_chars:
    if char == '\r':
        output += '[CR]'
    elif char == '\n':
        output += '[LF]\n'
    elif ord(char) < 32:
        output += f'<{ord(char):02X}>'
    else:
        output += char

print("\nComplete bootloader UART output:")
print("-" * 80)
print(output)
print("-" * 80)

# Analyze the pattern
print(f"\nTotal characters output: {len(uart_chars)}")
print(f"Execution time: {uart_times[-1]/1_000_000:.2f} us" if uart_times else "N/A")

# Find where the loop starts
print("\nSearching for loop pattern...")
for i in range(len(uart_chars) - 10):
    # Look for repeating sequences
    seq = ''.join([c for t, c in uart_chars[i:i+20]])
    if '?0100000000=00000040' in seq:
        time_us = uart_chars[i][0] / 1000_000
        print(f"Loop pattern starts around character {i}, time {time_us:.2f} us")
        print(f"  Context: {seq[:50]}...")
        break

# Count how many times the loop repeats
loop_pattern = '?0100000000=00000040'
loop_count = output.count(loop_pattern)
print(f"\nLoop pattern repeats: {loop_count} times")

# Analyze timing between loops
print("\nTiming analysis:")
loop_indices = []
for i, (time_ps, char) in enumerate(uart_chars):
    if char == '?' and i < len(uart_chars) - 1:
        # Check if this starts the pattern
        next_chars = ''.join([c for t, c in uart_chars[i:min(i+19, len(uart_chars))]])
        if next_chars.startswith('?0100000000=00000040'):
            loop_indices.append((i, time_ps))

if len(loop_indices) > 1:
    print(f"Found {len(loop_indices)} loop iterations")
    for j in range(min(5, len(loop_indices) - 1)):
        i1, t1 = loop_indices[j]
        i2, t2 = loop_indices[j+1]
        delta_us = (t2 - t1) / 1000_000
        print(f"  Loop {j} to {j+1}: {delta_us:.2f} us")

# Estimate if this would fill 16 lines of LCD
chars_per_line = 30
lines = 16
lcd_capacity = chars_per_line * lines
visible_output = output[:lcd_capacity]

print(f"\nWhat would appear on LCD (first {lcd_capacity} chars / 16 lines):")
print("-" * 80)
# Split into lines
for line_num in range(lines):
    start = line_num * chars_per_line
    end = start + chars_per_line
    line_content = visible_output[start:end] if start < len(visible_output) else ""
    print(f"Line {line_num:2d}: {line_content}")
print("-" * 80)

# Calculate how much of the loop appears on screen
loop_start_pos = output.find(loop_pattern)
if loop_start_pos >= 0:
    if loop_start_pos < lcd_capacity:
        print(f"\n⚠ Loop VISIBLE on LCD starting at position {loop_start_pos}")
        loop_line = loop_start_pos // chars_per_line
        print(f"   Loop begins on line {loop_line}")
    else:
        print(f"\n✓ Loop starts AFTER visible area (position {loop_start_pos})")
        print(f"   Would need to scroll {(loop_start_pos - lcd_capacity) // chars_per_line + 1} lines to see it")

print("\n" + "=" * 80)
print("CONCLUSION")
print("=" * 80)

if loop_count > 0:
    print(f"❌ Bootloader is STUCK in infinite loop")
    print(f"   Pattern '{loop_pattern}' repeats {loop_count} times")
    print(f"   Never reaches disk mount or 'failed to mount XD0'")
else:
    print(f"✓ No obvious loop detected (yet)")
    print(f"   May need longer simulation to see full behavior")
