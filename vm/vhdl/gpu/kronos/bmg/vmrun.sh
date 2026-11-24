#!/bin/bash
# vmrun.sh LOG 'cmd;cmd' file.cod...  -- run commands in the VM (the December world,
# user sys) with the given files staged at /usr1/u; prints the console log, cleaned.
# WAIT (default 120 s) bounds each command, TMO (default 600 s) the whole run.
set -e
log=${1:?log}; shift; cmd=${1:?cmd}; shift
cd /home/dmitry/dev/kronos
W=$(mktemp -d); M=${WORLD:-$HOME/dev/kronos-migration/world}
mkdir -p "$W/stage/u" "$W/vm"
cp "$@" "$W/stage/u/"; cp -p "$M/xd0.dsk" "$M/xd1.dsk" "$W/vm/"
X=vm/vhdl/onechipbook_kronos/mkxd.py
python3 $X create "$W/stage.dsk" --size-mb 8 --label stage >/dev/null
python3 $X import "$W/stage.dsk" "$W/stage" >/dev/null
KUSER=sys YES=1 KRONOS_YEAR=real XD0="$W/vm/xd0.dsk" XD1="$W/vm/xd1.dsk" XD2="$W/stage.dsk" \
  WAIT=${WAIT:-120} LOG="$log" CMDS="cd /usr1/u;$cmd;delay 3" timeout ${TMO:-600} python3 vm/int/tools/vmdrive.py >/dev/null 2>&1 || true
sed 's/\x1b\[[0-9;]*[A-Za-z@]//g' "$log" | tr -d '\r'
rm -rf "$W"
