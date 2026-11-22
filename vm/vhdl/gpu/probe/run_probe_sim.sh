#!/bin/bash
# The video probe pair in GHDL: vid_probe_20k -> modelled slot -> vid_probe_ocb,
# three phases (clean, one flipped bit, one stuck line), see tb_vid_probe.vhdl.
# ghdl-llvm with -O2, not mcode: the mcode back end leaks on long runs (vhdl-sim).
#   ./run_probe_sim.sh
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}
W=work/sim; rm -rf $W; mkdir -p $W
STD="--std=08 -O2"
$GHDL -a $STD --workdir=$W ../../tang_nano_20k/sim/rPLL_sim.vhdl probe_uart_tx.vhdl \
      vid_probe_20k.vhdl vid_probe_ocb.vhdl tb_vid_probe.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_vid_probe tb_vid_probe
# --stop-time is the safety net: a check that never comes must not run for ever
out=$($W/tb_vid_probe --ieee-asserts=disable-at-0 --stop-time=250ms 2>&1 | grep -aE 'PASS|FAIL|host:|card:|error' || true)
echo "$out" | sed 's/^.*):@[0-9a-z.]*:(report note): //; s/^.*):@[0-9a-z.]*:(report error): //'
echo "$out" | grep -q 'ALL PASS'
