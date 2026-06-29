#!/usr/bin/env python3
"""
Convert Excelsior .boot file to VHDL RAM initialization
"""
import sys
import struct

def boot_to_vhdl(boot_file, output_file, max_words=2048):
    """Convert .boot binary to VHDL RAM initialization"""

    with open(boot_file, 'rb') as f:
        boot_data = f.read()

    # Pad to word boundary
    while len(boot_data) % 4 != 0:
        boot_data += b'\x00'

    # Convert to 32-bit words (little-endian)
    words = []
    for i in range(0, len(boot_data), 4):
        if len(words) >= max_words:
            break
        word_bytes = boot_data[i:i+4]
        # Little-endian: byte0=LSB, byte3=MSB
        word = struct.unpack('<I', word_bytes)[0]
        words.append(word)

    # Pad to max_words
    while len(words) < max_words:
        words.append(0)

    # Generate VHDL
    with open(output_file, 'w') as f:
        f.write(f"-- Auto-generated from {boot_file}\n")
        f.write(f"-- {len(boot_data)} bytes ({len(words)} words)\n\n")
        f.write("function init_boot_ram return ram_type is\n")
        f.write("    variable temp : ram_type := (others => (others => '0'));\n")
        f.write("begin\n")

        # Write in chunks of 4 for readability
        for i in range(0, min(len(words), max_words), 4):
            line_words = words[i:i+4]
            hex_words = [f'X"{w:08X}"' for w in line_words]

            if i == 0:
                f.write(f"    temp({i}) := {hex_words[0]};\n")
                for j, hw in enumerate(hex_words[1:], 1):
                    f.write(f"    temp({i+j}) := {hw};\n")
            else:
                for j, hw in enumerate(hex_words):
                    f.write(f"    temp({i+j}) := {hw};\n")

            if (i + 4) % 16 == 0 and i > 0:
                f.write("\n")  # Blank line every 16 words for readability

        f.write("    return temp;\n")
        f.write("end function;\n")

    print(f"Converted {boot_file}")
    print(f"  Size: {len(boot_data)} bytes ({len(words)} words)")
    print(f"  Output: {output_file}")

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: boot_to_vhdl.py <boot_file> [output_file] [max_words]")
        print("Example: boot_to_vhdl.py bootfd.boot boot_init.vhdl 2048")
        sys.exit(1)

    boot_file = sys.argv[1]
    output_file = sys.argv[2] if len(sys.argv) > 2 else "boot_init.vhdl"
    max_words = int(sys.argv[3]) if len(sys.argv) > 3 else 2048

    boot_to_vhdl(boot_file, output_file, max_words)
