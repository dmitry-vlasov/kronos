#!/bin/bash
# Flash bitstream and disk image to Tang Nano 9K

echo "Step 1: Flashing bitstream to offset 0x000000..."
openFPGALoader -b tangnano9k -f impl/pnr/tang_nano_kronos.fs

echo ""
echo "Step 2: Flashing disk image to offset 0x100000..."
openFPGALoader -b tangnano9k --external-flash --freq 10M -o 0x100000 ../../../xd0.dsk

echo ""
echo "Done! Power cycle the board (unplug/replug USB)"
