#!/bin/bash
# What does the host's bus node cost on the EP1C12?   bash fit/fit_host.sh [TXAW RXAW]
# Standalone synthesis + fit with Quartus 11.0 (the only version with Cyclone I),
# in a scratch directory; prints logic elements, registers and M4Ks, per block.
# KBUS_FIT_AREA=1 asks Quartus to optimise for area with binary state machines.
# The host FPGA had 763 LE and 0 M4K free on 2026-09-14.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
Q=${QUARTUS_BIN:-$HOME/altera/11.0/quartus/bin}
TX=${1:-0}; RX=${2:-0}
W=${KBUS_FIT_WORK:-$HERE/work_fit}/tx${TX}_rx${RX}
rm -rf "$W" && mkdir -p "$W" && cd "$W"
cp "$HERE"/../rtl/*.vhdl "$HERE"/kbus_host_fit.vhdl .
{
  echo 'set_global_assignment -name FAMILY "Cyclone"'
  echo 'set_global_assignment -name DEVICE EP1C12Q240C8'
  echo 'set_global_assignment -name TOP_LEVEL_ENTITY kbus_host_fit'
  echo 'set_global_assignment -name VHDL_INPUT_VERSION VHDL93'
  echo "set_parameter -name TX_BUF_AW $TX"
  echo "set_parameter -name RX_BUF_AW $RX"
  for f in kbus_pkg kbus_arbiter kbus_engine kbus_sync kbus_dpram kbus_regs kbus_node kbus_host_fit; do
      echo "set_global_assignment -name VHDL_FILE $f.vhdl"
  done
  echo 'set_global_assignment -name FMAX_REQUIREMENT "25.77 MHz" -section_id cclk'
  echo 'set_instance_assignment -name CLOCK_SETTINGS cclk -to cclk'
  [ "${KBUS_FIT_AREA:-0}" = 1 ] && {
      echo 'set_global_assignment -name CYCLONE_OPTIMIZATION_TECHNIQUE AREA'
      echo 'set_global_assignment -name STATE_MACHINE_PROCESSING "MINIMAL BITS"'
  }
} > kbus_host_fit.qsf
"$Q/quartus_map" kbus_host_fit > map.log 2>&1 || { tail -20 map.log; exit 1; }
"$Q/quartus_fit" kbus_host_fit > fit.log 2>&1 || { tail -20 fit.log; exit 1; }
echo "== host bus node, TX_BUF_AW=$TX RX_BUF_AW=$RX"
grep -E "Total logic elements|Total memory bits|Total pins" kbus_host_fit.fit.summary
grep -E "^; +(Total registers|M4Ks|I/O registers|Dedicated logic registers) " kbus_host_fit.fit.rpt | head -4
awk -F';' '/Compilation Hierarchy Node/{f=1;next} f && /^\+/{c++; if(c>2) exit} f && /\|kbus_(arbiter|engine|regs)/ {n=$2; gsub(/^ +| +$/,"",n); gsub(/ +/,"",$3); gsub(/ +/,"",$4); gsub(/ +/,"",$6); printf "   %-40s LE %-10s reg %-6s M4K %s\n",n,$3,$4,$6}' kbus_host_fit.fit.rpt
