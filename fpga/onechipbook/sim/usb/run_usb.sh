#!/bin/bash
# run_usb.sh [TURN10...] -- GHDL: usb_mouse (the UKP low-speed USB host) against a modelled USB
# mouse, once per device turnaround (TENTHS of a bit time, default 40). LOG=1 prints every packet.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); S=$HERE/../../src/usb
W=${W:-/tmp/usb_sim.$$}; mkdir -p "$W"; cd "$W"
G="ghdl-llvm"; F="--std=08 -O2"
$G -a $F "$S/usb_hid_rom.vhdl" "$S/usb_ukp.vhdl" "$S/usb_mouse.vhdl" "$HERE/tb_usb_mouse.vhdl"
$G -e $F tb_usb_mouse
for T in ${@:-40}; do
  echo "== turnaround $T tenths of a bit"
  ./tb_usb_mouse -gTURN10=$T ${LOG:+-gLOG=true} --stop-time=2000ms --ieee-asserts=disable 2>&1 \
     | grep -v "^$" | sed 's/^.*(report \(note\|error\|failure\)): //' || true
done
