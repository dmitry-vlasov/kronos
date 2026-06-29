#!/bin/bash
# Script to fix the synthesis project file by removing references to renamed Xilinx files

PRJ_FILE="/home/dmitry/dev/kronos/vm/vhdl/tang_nano_kronos/impl/gwsynthesis/tang_nano_kronos.prj"

# Make file writable
chmod +w "$PRJ_FILE"

# Remove the problematic file references
sed -i '/BlockRam\.vhdl/d' "$PRJ_FILE"
sed -i '/DistrRam\.vhdl/d' "$PRJ_FILE"
sed -i '/SerialPortSym\.vhdl/d' "$PRJ_FILE"

# Make file read-only
chmod 444 "$PRJ_FILE"

echo "Project file fixed. Removed references to:"
echo "  - BlockRam.vhdl"
echo "  - DistrRam.vhdl"
echo "  - SerialPortSym.vhdl"
