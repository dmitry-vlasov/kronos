import sys

# Extract lines 249-251 (0-indexed = 273-275 from start of rom array)
with open('../src/Microcode.vhdl', 'r') as f:
    lines = f.readlines()
    in_rom = False
    count = 0
    for line in lines:
        if 'constant rom : rom_type :=(' in line:
            in_rom = True
            continue
        if in_rom:
            if '"' in line:
                if count >= 249 and count <= 251:
                    # Extract the binary string
                    import re
                    match = re.search(r'"([01]+)"', line)
                    if match:
                        bits = match.group(1)
                        print(f"0x{count:03X} ({count:3d}): {bits}")
                count += 1
                if count > 251:
                    break
