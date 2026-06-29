#!/usr/bin/env python3
"""
Create minimal bootloader that skips memory test and goes straight to disk mount attempt
"""

# Read original boot sector
with open('/home/dmitry/dev/kronos/xd0.dsk', 'rb') as f:
    boot_sector = bytearray(f.read(2048))

print("Original boot sector loaded: 2048 bytes")

# The bootloader starts executing at address 0
# We need to patch it to skip the memory test loop and jump to disk mount code

# Strategy: Find where "failed to mount XD0" message printing code is,
# and create a jump to that location early in the boot

# The messages are at these offsets (from earlier analysis):
# - "failed to mount XD0" at offset 0x0354

# From simulation, the diagnostic header ("G 00000050...") prints first,
# then the memory test starts. We want to skip from after the header
# to the disk mount attempt.

# For now, let's just document what we found:
print("\nBoot sector structure:")
print(f"  Word 0-5: Initial boot code (first 24 bytes)")
print(f"  Word 316 (offset 0x4F0): {int.from_bytes(boot_sector[0x4F0:0x4F4], 'little'):08X} (RAM size parameter)")

# Search for the 16MB constant (0x01000000)
target = 0x01000000
for i in range(0, 2048-4, 4):
    word = int.from_bytes(boot_sector[i:i+4], 'little')
    if word == target:
        print(f"  Found 0x01000000 at offset 0x{i:04X} (word {i//4})")

print("\nNote: Changing word 316 didn't work because it's the expected RAM size,")
print("not the memory test step size. The test interval (16MB) appears to be hardcoded.")
print("\nTo fix this properly, we need to:")
print("1. Disassemble the boot code to find the memory test loop")
print("2. Patch it to either skip the test or use 8KB intervals")  
print("3. Or replace with a completely new minimal bootloader")
