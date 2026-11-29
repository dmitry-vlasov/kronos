#!/bin/bash
# Compile Kronos Modula-2 programs with mx in the emulator, against the board's world,
# REFS=1 also exports each module's .ref (mx creates it HIDDEN, 'hw') so `hi` can map a trap to a line.
# EXTRA="a.sym b.sym" stages existing .sym files without compiling them (an implementation
# compiled against an existing .sym keeps its version key); TMO=seconds bounds the whole run
# (default 400; ~60 modules need 3600); OUTDIR/compile.log keeps the compiler's messages.
# and export the .cod files -- checked, so an empty or missing one can never be pushed.
#   vm/vhdl/kbus/kronos/build_kronos.sh OUTDIR file.m [file.d file.m ...]   (a .d before its .m)
# Needs the world images in ~/dev/kronos-migration/world (copied, never written).
# Two traps this script exists for (2026-10-24/25):
#   * mkxd export to a FILE name creates a directory; export into OUTDIR instead.
#   * a .cod reported as compiled can still be 0 bytes on the image when the
#     emulator stops before the file system writes it back -- wait, then check.
set -e
out=${1:?outdir}; shift
cd "$(dirname "$0")/../../../.."                      # repo root
W=$(mktemp -d); M=${WORLD:-$HOME/dev/kronos-migration/world}
mkdir -p "$W/stage/u" "$W/vm" "$out"
cp "$@" "$W/stage/u/"; for x in ${EXTRA:-}; do cp "$x" "$W/stage/u/"; done   # EXTRA: staged, not compiled (existing .sym files)
cp -p "$M/xd0.dsk" "$M/xd1.dsk" "$W/vm/"
X=vm/vhdl/onechipbook_kronos/mkxd.py
python3 $X create "$W/stage.dsk" --size-mb 8 --label stage >/dev/null
python3 $X import "$W/stage.dsk" "$W/stage" >/dev/null
cmds="cd /usr1/u"
# a .d (definition module) is compiled as `mx name.d` -> name.sym beside the
# .cod files; "." first in SYM so that an implementation finds it (2026-11-24)
for f in "$@"; do
  case "$f" in
    *.d) cmds="$cmds;{ SYM='. /sym /usr/sym /sys' mxOUT=*=. } mx $(basename "$f")";;
    *)   cmds="$cmds;{ SYM='. /sym /usr/sym /sys' mxOUT=*=. } mx $(basename "${f%.m}")";;
  esac
done
cmds="$cmds;delay 20;ls -l /usr1/u;delay 10"      # the write-back race: a .cod reported compiled was empty with 10/5
KUSER=sys YES=1 KRONOS_YEAR=real XD0="$W/vm/xd0.dsk" XD1="$W/vm/xd1.dsk" XD2="$W/stage.dsk" \
  WAIT=${WAIT:-180} LOG="$W/compile.log" CMDS="$cmds" timeout ${TMO:-400} python3 vm/int/tools/vmdrive.py >/dev/null 2>&1 || true
cp "$W/compile.log" "$out/compile.log" 2>/dev/null || true     # the compiler's messages survive the cleanup
sed 's/\x1b\[[0-9;]*[A-Za-z]//g' "$W/compile.log" | grep -a -E 'lines [0-9]+|errors|  [0-9]+: ' || true
rc=0
for f in "$@"; do
  case "$f" in *.d) n=$(basename "${f%.d}"); ext=sym;; *) n=$(basename "${f%.m}"); ext=cod;; esac
  # a previous build's file in OUTDIR would pass the check below when this compile failed
  # (2026-11-29: a RETURN in a module body was reported "built" with the old binary's csum)
  rm -f "$out/$n.$ext"
  python3 $X export "$W/stage.dsk" "/u/$n.$ext" "$out" >/dev/null 2>&1 || true
  [ -n "${REFS:-}" ] && [ "$ext" = cod ] && { python3 $X export "$W/stage.dsk" "/u/$n.ref" "$out" >/dev/null 2>&1 || true; }   # REFS=1: the (hidden) .ref too, for `hi`
  if [ -s "$out/$n.$ext" ]; then
    python3 -c "b=open('$out/$n.$ext','rb').read(); print('built  $n.$ext', len(b), 'bytes, csum', sum(b)%65521)"
  else
    echo "FAILED $n.$ext: missing or empty (compile error, or not written back)"; rm -f "$out/$n.$ext"; rc=1
  fi
done
rm -rf "$W"
exit $rc
