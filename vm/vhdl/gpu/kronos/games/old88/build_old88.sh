#!/bin/bash
# build_old88.sh OUTDIR -- the 1987-88 compatibility modules + udav, against the games set's
# LabtamVDU.sym (../out). The originals of oStdIO/oTerminal/oKeyboard (the old StdIO, Terminal,
# Keyboard) and of Clock, Image, Edit, Args are lost; these are rebuilt from the call sites.
set -e
out=${1:?outdir}
H=$(cd "$(dirname "$0")" && pwd); R=$H/../../../../../..
B=$R/vm/vhdl/kbus/kronos/build_kronos.sh
EXTRA="$H/../out/LabtamVDU.sym" TMO=${TMO:-900} WAIT=${WAIT:-300} $B "$out" \
  $H/oStdIO.d $H/oTerminal.d $H/oKeyboard.d $H/Clock.d $H/Image.d $H/Edit.d $H/Args.d \
  $H/oStdIO.m $H/oTerminal.m $H/oKeyboard.m $H/Clock.m $H/Image.m $H/Edit.m $H/Args.m \
  $H/../udav.m || echo "(some module failed: see $out/compile.log)"
