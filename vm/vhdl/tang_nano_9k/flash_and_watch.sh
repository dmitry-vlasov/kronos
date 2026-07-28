#!/bin/bash
# ===========================================================================
# Flash a Tang Nano 9K bitstream and capture the Kronos console, in that order
# and without a race.
#
# WHY A SCRIPT. The boot chain prints its first line once, seconds after the
# load, and then may go quiet. A capture opened afterwards sees nothing, which
# looks exactly like a dead board -- that misreading cost a whole session and
# a rebuilt bitstream. So: the capture is opened FIRST, and only then is the
# board programmed. The top level also holds the CPU in reset for
# BOOT_DELAY_S (5 s) after reset for the same reason, so there is margin on
# top of margin.
#
#   ./flash_and_watch.sh                 # fast build, load to SRAM, watch 90 s
#   ./flash_and_watch.sh slow            # 120 MHz memory clock fallback
#   ./flash_and_watch.sh fast flash      # write the on-board SPI flash instead
#   SECS=180 ./flash_and_watch.sh        # watch longer
#
# SRAM vs flash: without `flash` the bitstream is loaded into SRAM and a power
# cycle reverts to whatever is in the on-board flash. That is what you want
# while testing.
#
# The console is 57600 8N1 on the FT2232's SECOND interface (/dev/ttyUSB1 by
# default); interface 0 is the JTAG channel openFPGALoader uses -- do not open
# it as a terminal.
# ===========================================================================
set -u
cd "$(dirname "$0")"

VARIANT=${1:-fast}
MODE=${2:-sram}
SECS=${SECS:-90}
PORT=${PORT:-/dev/ttyUSB1}
LOG=${LOG:-/tmp/kronos_boot.log}

case "$VARIANT" in
    fast) FS=impl/pnr/kronos9k_fixed.fs ;;
    slow) FS=impl/pnr/kronos9k_fixed_slow.fs ;;
    *)    FS=$VARIANT ;;                      # or an explicit path
esac

[ -f "$FS" ] || { echo "no such bitstream: $FS"; exit 1; }
[ -e "$PORT" ] || { echo "no serial device $PORT (set PORT=...)"; exit 1; }

LOAD=(openFPGALoader -b tangnano9k)
[ "$MODE" = "flash" ] && LOAD+=(-f)

echo "bitstream : $FS  ($(md5sum "$FS" | cut -c1-12), $(date -r "$FS" '+%H:%M'))"
echo "mode      : $([ "$MODE" = flash ] && echo 'WRITE ON-BOARD FLASH (persistent)' || echo 'load to SRAM (reverts on power cycle)')"
echo "console   : $PORT 57600 8N1 -> $LOG"
echo

# console.py, NOT `stty` + `cat`. ModemManager is running on this machine and
# programming the board re-enumerates the FT2232, so MM re-probes the device and
# reconfigures the port -- landing exactly in the gap between stty exiting and
# cat opening it. The result is a capture sampled at twice the board's rate,
# which reads as a broken board and has already cost two sessions. console.py
# sets the line in the same process that reads it, holds the port open, and
# re-asserts the settings while it runs.
./console.py --port "$PORT" --baud 57600 --seconds "$SECS" --log "$LOG" &
CAP=$!
sleep 1                                        # let the reader attach

"${LOAD[@]}" "$FS" || { echo "PROGRAMMING FAILED"; kill $CAP 2>/dev/null; exit 1; }

echo
echo "--- programmed; watching the console for ${SECS}s ---"
echo "--- expect: '7936KB memory' (7.75 MB = RAM_TOP 0x1F0000) ---"
echo "--- LEDs (active low, so lit = asserted):"
echo "---   0 PSRAM calibrated   1 boot sector loaded   2 SD FAILED"
echo "---   3 disk transfer      4 console traffic      5 CPU halted"
echo "--- the CPU is held in reset for the first 5 s: LED0+LED1 lit, LED4 dark"
echo
wait $CAP

echo
echo "--- capture ended; $(wc -c < "$LOG") bytes in $LOG ---"
if [ ! -s "$LOG" ]; then
    echo "NOTHING WAS RECEIVED. Check in this order:"
    echo "  * LED2 lit -> the SD card did not init or read; reseat/re-image it"
    echo "  * LED0 dark -> the PSRAM IP never calibrated; try the slow variant"
    echo "  * LED1 dark -> no boot sector; the card is there but unreadable"
    echo "  * all of 0,1 lit and still silent -> the CPU ran and said nothing,"
    echo "    which is the failure worth reporting (it is NOT a capture miss:"
    echo "    this script opened the port before programming)"
fi
