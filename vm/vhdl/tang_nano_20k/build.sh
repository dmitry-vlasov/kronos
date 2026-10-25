#!/bin/bash
# THE Tang Nano 20K Kronos build.
#
#   ./build.sh            # synthesise + place & route -> impl/pnr/kronos20k.fs
#   ./build.sh --sram     # ...then load it to SRAM (lost on power-off)
#   ./build.sh --flash    # ...then write it to the flash (boots with the host)
#
# The module is slot-powered on the OneChipBook's carrier and comes up before
# the host, so only a bitstream whose every bus output is gated by kbus_alive
# may go into its flash (ROADMAP direction 4, rule for every card bitstream).
# This one is; it has been in the flash since 2026-10-25.
#
# The cache is regenerated first (RAM_TOP_BLK 31 = the top level's default),
# so it cannot drift from src/mk_datacache_dm.py's fix or from 5.0.
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"

GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
FS=impl/pnr/kronos20k.fs

# CACHE=unified builds the 9K's shipped UNIFIED direct-mapped cache instead of the
# split I/D one (same entity, same file name, so the tcl is unchanged) -- a
# bisection knob for the 20K's hang after rx3 transfers (ROADMAP dir 4 q. 6).
if [ "${CACHE:-split}" = unified ]; then
    python3 src/mk_datacache_dm.py 31 src/DataCacheFM_split.vhdl
else
    python3 src/mk_datacache_split.py 31 src/DataCacheFM_split.vhdl
fi
rm -f "$FS"
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" kronos20k.tcl > build.log 2>&1 || true
if [ ! -f "$FS" ]; then
    echo "BUILD FAILED"; grep -aE "^ERROR|ERROR \(" build.log | head -20; exit 1
fi
grep -aE "Logic |Register |BSRAM |PLL " impl/pnr/kronos20k.rpt.txt | head -6
python3 - <<'PY'
import re
t = open('impl/pnr/kronos20k_tr_content.html', errors='replace').read()
t = re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', t))
m = re.search(r'Max Frequency Summary:.*?Entity (.*?)(No timing|Total Negative)', t)
print('  Fmax:', m.group(1).strip() if m else 'no Fmax summary found')
m = re.search(r'cpu_clk Setup (\S+) (\d+)', t)
print('  cpu_clk setup TNS:', m.group(1) + ' ns over ' + m.group(2) + ' endpoints' if m else '?')
PY

case "${1:-}" in
    --sram)
        openFPGALoader -b tangnano20k "$FS"
        echo "loaded to SRAM -- lost on power-off"
        ;;
    --flash)
        openFPGALoader -b tangnano20k -f --verify "$FS"
        echo "written to flash -- the 20K boots it with the host"
        ;;
    '')
        echo "built $FS   (./build.sh --sram to load it)"
        ;;
    *)
        echo "unknown option: $1" >&2; exit 2
        ;;
esac
