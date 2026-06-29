#!/usr/bin/env python3
"""
Prepare SPI Flash image for Tang Nano 9K with Kronos boot disk

Flash Layout:
  0x000000 - 0x0FFFFF : FPGA Bitstream (1 MB)
  0x100000 - 0x3FFFFF : xd0.dsk (Boot Disk, 3 MB max)

Total Flash Size: 4 MB (W25Q32)
"""

import sys
import os

def prepare_flash_image(bitstream_file, disk_image_file, output_file):
    """
    Prepare complete flash image with bitstream and disk image

    Args:
        bitstream_file: Path to FPGA bitstream (.fs or .bin)
        disk_image_file: Path to disk image (xd0.dsk)
        output_file: Path to output flash image
    """

    # Flash layout constants
    FLASH_SIZE = 4 * 1024 * 1024  # 4 MB
    BITSTREAM_OFFSET = 0x000000
    BITSTREAM_SIZE = 1 * 1024 * 1024  # 1 MB reserved
    DISK_OFFSET = 0x100000  # 1 MB

    print(f"Creating flash image: {output_file}")
    print(f"Flash size: {FLASH_SIZE} bytes ({FLASH_SIZE // 1024} KB)")

    # Initialize flash image with 0xFF (erased flash state)
    flash_data = bytearray([0xFF] * FLASH_SIZE)

    # Read and insert bitstream
    if os.path.exists(bitstream_file):
        with open(bitstream_file, 'rb') as f:
            bitstream = f.read()

        if len(bitstream) > BITSTREAM_SIZE:
            print(f"ERROR: Bitstream too large: {len(bitstream)} bytes (max {BITSTREAM_SIZE})")
            return False

        flash_data[BITSTREAM_OFFSET:BITSTREAM_OFFSET + len(bitstream)] = bitstream
        print(f"✓ Bitstream: {len(bitstream)} bytes at offset 0x{BITSTREAM_OFFSET:06X}")
    else:
        print(f"WARNING: Bitstream file not found: {bitstream_file}")
        print("         Creating flash image without bitstream (disk only)")

    # Read and insert disk image
    if os.path.exists(disk_image_file):
        with open(disk_image_file, 'rb') as f:
            disk_image = f.read()

        available_space = FLASH_SIZE - DISK_OFFSET
        if len(disk_image) > available_space:
            print(f"WARNING: Disk image too large: {len(disk_image)} bytes (max {available_space})")
            print(f"         Truncating to {available_space} bytes ({available_space // 1024} KB)")
            disk_image = disk_image[:available_space]

        flash_data[DISK_OFFSET:DISK_OFFSET + len(disk_image)] = disk_image
        print(f"✓ Disk image: {len(disk_image)} bytes ({len(disk_image) // 1024} KB) at offset 0x{DISK_OFFSET:06X}")
    else:
        print(f"ERROR: Disk image file not found: {disk_image_file}")
        return False

    # Write flash image
    with open(output_file, 'wb') as f:
        f.write(flash_data)

    print(f"✓ Flash image created: {output_file}")
    print(f"  Total size: {len(flash_data)} bytes ({len(flash_data) // 1024} KB)")

    return True

def main():
    if len(sys.argv) < 3:
        print("Usage: python3 prepare_flash.py <disk_image> <output_flash_image> [bitstream]")
        print("")
        print("Example:")
        print("  python3 prepare_flash.py xd0.dsk flash_image.bin impl/pnr/tang_nano_kronos.fs")
        print("")
        print("Note: Bitstream is optional. If not provided, only disk image will be in flash.")
        sys.exit(1)

    disk_image = sys.argv[1]
    output_file = sys.argv[2]
    bitstream = sys.argv[3] if len(sys.argv) > 3 else None

    if bitstream and not os.path.exists(bitstream):
        # Try alternative bitstream path
        bitstream_alt = "impl/pnr/tang_nano_kronos.fs"
        if os.path.exists(bitstream_alt):
            print(f"Bitstream not found at {bitstream}, using {bitstream_alt}")
            bitstream = bitstream_alt

    if not os.path.exists(disk_image):
        print(f"ERROR: Disk image not found: {disk_image}")
        sys.exit(1)

    # Prepare flash image
    success = prepare_flash_image(
        bitstream if bitstream else "",
        disk_image,
        output_file
    )

    if success:
        print("")
        print("Flash image ready!")
        print("")
        print("To program the flash:")
        print(f"  openFPGALoader -b tangnano9k -f {output_file}")
        print("")
        print("Note: This will take several minutes to program 4 MB of flash.")
    else:
        print("ERROR: Failed to create flash image")
        sys.exit(1)

if __name__ == '__main__':
    main()
