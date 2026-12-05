#!/bin/bash
# worldbuild.sh -- rebuild the Excelsior world inside the emulator and compare
# the result, byte for byte, with a reference image.
#
#   [XD1=excelsior/xd/xd1.dsk] [XD0=excelsior/xd/xd0.dsk] [REF=$XD1]
#   [OUT=/tmp/worldbuild] [IMAGE=allx] [KEYS=0] [OVERLAY=dir] [WAIT=1500]
#       bash vm/int/tools/worldbuild.sh
#
# What it does, in order:
#   1. copies XD0/XD1 to OUT/ (the emulator writes to its disks);
#   2. if OVERLAY is given, puts every file under it onto the xd1 copy at the
#      same path (mkxd.py put) -- BEFORE the OS ever boots the copy, which is
#      the only moment host-side writes are safe;
#   3. boots the copy as `sys` with the real clock and runs the OS's own
#      scripts from /sys:  [def.sh if KEYS=1]  comp.sh  then IMAGE (all|allx)
#      -- config system -mc ..., config -b /dev/xd1 system, boo -- answering
#      the `?` prompts;
#   4. exports every /sys/*.cod and /SYSTEM.BOOT from the copy and compares
#      them with REF's /bin /ipr /sys /usr/bin and /SYSTEM.BOOT, ignoring the
#      two timestamp words of each code header and, in the boot image, the
#      assembly time and the embedded modules' timestamps.
#
# KEYS=1 recompiles the definitions first.  That mints new version keys for
# the whole world: expect every .cod to differ from REF, and remember that
# anything not rebuilt in the same pass (the C bridge, drivers/onechipbook, MSDOS) is dead
# until it is.  Without KEYS the pass is implementations-only and, on the
# December-2025 image, reproduces every shipped .cod exactly.
set -u
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
MKXD="$ROOT/fpga/onechipbook/mkxd.py"
XD1=${XD1:-$ROOT/excelsior/xd/xd1.dsk}
XD0=${XD0:-$ROOT/excelsior/xd/xd0.dsk}
REF=${REF:-$XD1}
OUT=${OUT:-/tmp/worldbuild}
IMAGE=${IMAGE:-allx}
KEYS=${KEYS:-0}
OVERLAY=${OVERLAY:-}
WAIT=${WAIT:-1500}

rm -rf "$OUT"; mkdir -p "$OUT"
cp "$XD0" "$OUT/xd0.dsk"; cp "$XD1" "$OUT/xd1.dsk"

if [ -n "$OVERLAY" ]; then
    echo "== overlay: $OVERLAY"
    ( cd "$OVERLAY" && find . -type f | sed 's#^\./##' ) | while read -r f; do
        python3 "$MKXD" put "$OUT/xd1.dsk" "/$f" "$OVERLAY/$f" || exit 1
    done || exit 1
fi

# comp.sh covers api cool def lib os graph pure util/{mx,ex,major} drvVM;
# drv/comp.@ (LEXICON, LD) and /usr/util/comp.@ (senv setkb sort kcScreens kc)
# are run by hand in the OS's recipe, so run them here too.  NB /usr/util's
# script recompiles kcScreens.d, which mints a new key for kc's only import.
CMDS="cd /sys"
[ "$KEYS" = 1 ] && CMDS="$CMDS;def;util/mx/def;util/ex/def"
# PRE: extra ;-separated OS commands run after the definitions and before
# comp.sh -- e.g. compiling modules that no comp.@ covers (the net stack).
# Keep each command short (the console input is paced, but the shell's line
# editor is happiest under ~70 characters): `cd` first, then the mx line.
[ -n "${PRE:-}" ] && CMDS="$CMDS;$PRE;cd /sys"
CMDS="$CMDS;comp;drv/comp;cd /usr/util;comp;cd /sys;delay 10"
# INSTALL=1: cpbin.sh copies the fresh .sym/.ref/.cod over the installed
# ones in /sym /usr/sym /ref /usr/ref /bin /usr/bin /ipr (existing names
# only) and public.sh restores owners/protections -- the "install" step of
# the OS's own recipe, needed for an image that is going to be deployed.
# (public.sh prefixes every path with $1; an argument of "/" makes "//bin"
# and every chmode fails with "bad parameter" -- run it without one.)
[ "${INSTALL:-0}" = 1 ] && CMDS="$CMDS;cpbin;public;delay 10"
CMDS="$CMDS;$IMAGE"
echo "== emulator: $CMDS"
KUSER=sys YES=1 KRONOS_YEAR=real XD0="$OUT/xd0.dsk" XD1="$OUT/xd1.dsk" XD2= \
    WAIT="$WAIT" LOG="$OUT/build.log" CMDS="$CMDS" \
    python3 "$ROOT/vm/int/tools/vmdrive.py" > "$OUT/vmdrive.out" 2>&1
pkill -f 'build/kronos_v[m]' 2>/dev/null
grep -E 'REBOOT|OS DIED|VM EXITED|NO LOGIN' "$OUT/vmdrive.out"
python3 - "$OUT/build.log" <<'EOF'
import re, sys
t = open(sys.argv[1], 'rb').read().decode('latin1')
t = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', t).replace('\r', '\n')
L = [l.rstrip() for l in t.split('\n') if l.strip()]
print("compiled modules: %d" % sum(1 for l in L if re.match(r'lines \d+ +time', l)))
bad = [l for l in L if re.search(r'^\*\*\*|^#|timecheck|inconsistency|time conflict|no such entry|"system\.boot"', l)]
for l in sorted(set(bad))[:30]:
    print("  " + l[:120])
EOF

echo "== harvest"
rm -rf "$OUT/new" "$OUT/ref"
# Without INSTALL every fresh .cod sits in /sys; cpbin.sh moves them into
# /bin /usr/bin /ipr (existing names only), so with INSTALL=1 the installed
# directories are harvested too and compared by name.
for d in bin ipr sys usr/bin; do
    python3 "$MKXD" export "$REF" "/$d" "$OUT/ref/$d" --raw > /dev/null
    if [ "$d" = sys ] || [ "${INSTALL:-0}" = 1 ]; then
        python3 "$MKXD" export "$OUT/xd1.dsk" "/$d" "$OUT/new/$d" --raw > /dev/null
    fi
done
python3 "$MKXD" export "$OUT/xd1.dsk" /SYSTEM.BOOT "$OUT/new" --raw > /dev/null
python3 "$MKXD" export "$REF" /SYSTEM.BOOT "$OUT/ref" --raw > /dev/null

echo "== compare with $REF"
python3 - "$OUT" <<'EOF'
import glob, os, sys
W = sys.argv[1]
ref = {}
for d in ("bin", "ipr", "sys", "usr/bin"):
    for p in glob.glob(os.path.join(W, "ref", d, "*.cod")):
        ref.setdefault(os.path.basename(p), p)
mask = lambda b: b[:4] + b"\0" * 8 + b[12:]        # def_time, imp_time
same = diff = new = 0
fresh = {}
for d in ("bin", "ipr", "sys", "usr/bin"):
    for p in glob.glob(os.path.join(W, "new", d, "*.cod")):
        fresh.setdefault(os.path.basename(p), p)
for n in sorted(fresh):
    p = fresh[n]
    if n not in ref:
        new += 1; print("  NEW     %s" % n); continue
    a = open(p, "rb").read(); b = open(ref[n], "rb").read()
    if mask(a) == mask(b):
        same += 1
    else:
        diff += 1
        nd = sum(1 for i in range(min(len(a), len(b))) if a[i] != b[i]) + abs(len(a) - len(b))
        print("  DIFF    %-16s new %6d ref %6d  differing bytes %d" % (n, len(a), len(b), nd))
print("codes: %d identical (modulo times), %d differ, %d without reference" % (same, diff, new))
try:
    nb = open(os.path.join(W, "new/SYSTEM.BOOT"), "rb").read()
    rb = open(os.path.join(W, "ref/SYSTEM.BOOT"), "rb").read()
    if len(nb) != len(rb):
        print("SYSTEM.BOOT: size %d vs reference %d (different module set or IMAGE=)" % (len(nb), len(rb)))
    else:
        dw = [i // 4 for i in range(0, len(nb), 4) if nb[i:i + 4] != rb[i:i + 4]]
        print("SYSTEM.BOOT: %d bytes, %d words differ (expect 1 + 2 per embedded module)" % (len(nb), len(dw)))
except OSError as e:
    print("SYSTEM.BOOT: %s" % e)
sys.exit(1 if diff else 0)
EOF
