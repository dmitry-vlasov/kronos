#!/bin/bash
# THE Tang Nano 9K Kronos build. One script, one bitstream, no variants.
#
#   ./build.sh            # synthesise + place & route
#   ./build.sh --flash    # ...then write it to SPI FLASH (survives power-off)
#   ./build.sh --sram     # ...then load to SRAM (lost on power-off)
#
# The output is ALWAYS impl/pnr/kronos9k_split.fs and it is the only .fs left in
# impl/pnr, so there is nothing to pick from and nothing to confuse. Superseded
# variants live in attic/ -- see attic/README.md for what each was and why it
# lost. They are kept because two of them are the negative controls that make
# the current numbers mean anything, not because they are alternatives.
#
# WHAT THIS BUILD IS
#   split I/D cache, 8 KB, write-back, fully coherent both directions
#   CPU 30.857 MHz (own PLL), memory 166 MHz, 8 MB PSRAM
#   22,831 dhrystones measured on hardware
#
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"

GW=~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh
FS=impl/pnr/kronos9k_split.fs

LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" kronos9k_split.tcl \
    | tail -4
grep -aE "Logic |Register |BSRAM |PLL " impl/pnr/kronos9k_split.rpt.txt | head -6

case "${1:-}" in
    --flash)
        # Persistent: the board comes up running this on its own power.
        openFPGALoader -b tangnano9k -f "$FS"
        echo "written to SPI FLASH -- power-cycle to run it"
        ;;
    --sram)
        openFPGALoader -b tangnano9k "$FS"
        echo "loaded to SRAM -- lost on power-off"
        ;;
    '')
        echo
        echo "built $FS"
        echo "  ./build.sh --flash   to make it permanent"
        ;;
    *)
        echo "unknown option: $1" >&2; exit 2
        ;;
esac
