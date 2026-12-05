#!/bin/bash
# Unit checks for the ESP-01S link hardware: the DL11 (single-register
# regression + the receive FIFO) and the software reset block.
#   bash sim/run_esp_checks.sh
# Every bench prints "*** PASS" or stops on a failing assertion.
set -e
cd "$(dirname "$0")"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
W="--workdir=work_esp"
rm -rf work_esp && mkdir work_esp
ghdl -a $STD $W ../src/dl11_console.vhdl ../src/esp_reset.vhdl \
              tb_dl11_rx.vhdl tb_dl11_glitch.vhdl tb_dl11_fifo.vhdl tb_esp_reset.vhdl
rc=0
for tb in tb_dl11_rx tb_dl11_glitch tb_dl11_fifo tb_esp_reset; do
    echo "== $tb"
    ghdl -e $STD $W $tb
    if ghdl -r $STD $W $tb --stop-time=200ms 2>&1 | grep -aE 'PASS|FAIL|error|OK|lasted|dropped' | tail -12 | tee /tmp/esp_$tb.out | grep -q 'PASS'; then
        echo "   $tb: PASS"
    else
        echo "   $tb: FAILED"; rc=1
    fi
done
exit $rc
