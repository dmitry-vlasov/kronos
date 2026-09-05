#!/usr/bin/env bash
# Build and flash one of this directory's Quartus projects to the on-board EPCS.
#
#   bash tools/flash.sh rtc_probe            # build + flash the RTC probe
#   bash tools/flash.sh kronos_onechip       # build + flash the workstation back
#   bash tools/flash.sh rtc_probe --no-build # reflash what is already in output_files/
#
# Then UNPLUG THE BLASTER and POWER-CYCLE: the FPGA configures from EPCS at
# power-on, and an attached Blaster holds it in a programming state.
#
# Env overrides: QUARTUS_BIN (default ~/altera/11.0/quartus/bin), CABLE
# (default USB-Blaster -- run `$QUARTUS_BIN/quartus_pgm -l` to list cables).
set -euo pipefail

Q=${QUARTUS_BIN:-$HOME/altera/11.0/quartus/bin}
CABLE=${CABLE:-USB-Blaster}
PROJ=${1:-}
BUILD=1
[ "${2:-}" = "--no-build" ] && BUILD=0

if [ -z "$PROJ" ]; then
    echo "usage: bash tools/flash.sh <project> [--no-build]" >&2
    echo "  projects: kronos_onechip | rtc_probe | expansion_beacon" >&2
    exit 2
fi

cd "$(dirname "$0")/.."
[ -f "$PROJ.qsf" ] || { echo "no such project: $PROJ.qsf" >&2; exit 2; }

if [ "$BUILD" = 1 ]; then
    "$Q/quartus_sh" --flow compile "$PROJ"
fi

# MANDATORY and easy to forget: --flow compile does NOT regenerate the EPCS
# image, so skipping this flashes whatever .pof was left over from last time.
"$Q/quartus_cpf" -c -d EPCS4 "output_files/$PROJ.sof" "output_files/$PROJ.pof"

# The cable's NAME is not stable. Replugging can enumerate the same adapter as
# "USB-Blaster variant [3-2.2]" instead of "USB-Blaster [3-2.2]", and then
# -c USB-Blaster fails with "Programming hardware cable not detected" -- which
# reads like a hardware fault and is not one. So ask jtagd what it actually has
# and use that, unless CABLE was set explicitly.
if [ -z "${CABLE_SET:-}" ] && [ -z "${CABLE+x}" ] || [ "$CABLE" = "USB-Blaster" ]; then
    FOUND=$("$Q/quartus_pgm" -l 2>/dev/null | sed -n 's/^1) //p' | head -1)
    if [ -n "$FOUND" ]; then
        CABLE="$FOUND"
    else
        echo "No programming cable. Is the USB-Blaster plugged in?" >&2
        exit 3
    fi
fi
echo "cable: $CABLE"

# -m AS = Active Serial: the EPCS is programmed through the ASP header, not JTAG.
"$Q/quartus_pgm" -c "$CABLE" -m AS -o "P;output_files/$PROJ.pof"

echo
echo "Programmed $PROJ. Unplug the Blaster, then power-cycle the board."
