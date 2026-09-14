#!/bin/bash
# mkoverlay.sh -- assemble an OVERLAY directory for worldbuild.sh from the
# git tree.  The overlay mirrors the IMAGE's paths (note /sys/drvVM, not
# drvvm) and holds only the files that differ from the December-2025 image.
#
#   bash vm/int/tools/mkoverlay.sh OUTDIR [--net] [--vm-pty [IMAGE]]
#
#   (always)   sys/drvVM/*.m and usr/util/*.m from excelsior/src -- the
#              128-column TT2ANSI, kc's terminal-derived width, etc.
#   --net      sys/os/system.m with `IMPORT osNet` and the reduced
#              sys/net/osNet.m (netKernel + netdrv + ip) from
#              vm/int/tools/overlays/net -- links the network kernel into
#              SYSTEM.BOOT (worldbuild.sh needs PRE= to compile them first,
#              see the runbook).
#   --vm-pty   profile.@ of IMAGE (default excelsior/xd/xd1.dsk) without the
#              tty3 terminal and login, so the emulator's pty line
#              (KRONOS_SLIP_PTY=1, csr 177610b) is free for NETslip.  For the
#              emulator only; the board's link UART is a different device.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
OUT=${1:?usage: mkoverlay.sh OUTDIR [--net] [--vm-pty [IMAGE]]}; shift
NET=0; VMPTY=0; IMAGE="$ROOT/excelsior/xd/xd1.dsk"
while [ $# -gt 0 ]; do
    case "$1" in
        --net) NET=1 ;;
        --vm-pty) VMPTY=1; if [ $# -gt 1 ] && [ -f "$2" ]; then IMAGE=$2; shift; fi ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
    shift
done
rm -rf "$OUT"
mkdir -p "$OUT/sys/drvVM" "$OUT/usr/util" "$OUT/sys/util/major"
cp "$ROOT"/excelsior/src/sys/drvvm/*.m "$OUT/sys/drvVM/"
cp "$ROOT"/excelsior/src/usr/util/*.m "$OUT/usr/util/"
# the six utilities whose git source differs from the December image's:
# decided for git on 2026-09-12 (runbook step 3) -- ls matches util.doc's
# -r/-t, config adds -Rf cnf=, mv/cp/find behave identically, dsu is the
# plain-text version that works over the serial console
for u in config find cp dsu ls mv; do
    cp "$ROOT/excelsior/src/sys/util/major/$u.m" "$OUT/sys/util/major/"
done
if [ "$NET" = 1 ]; then
    cp -r "$ROOT"/vm/int/tools/overlays/net/sys "$OUT/"
    # the tree's netKernel.m: its byte copy is Modula, not the bmv opcode the
    # OneChipBook microcode lacks (the image's copy traps 7h on the board)
    cp "$ROOT"/excelsior/src/sys/net/netKernel.m "$OUT/sys/net/"
    # the tree's ip.m: definepath links the path into the list (the image's
    # copy never did, so no gateway route could work)
    cp "$ROOT"/excelsior/src/sys/net/ip.m "$OUT/sys/net/"
    cp "$ROOT"/excelsior/src/sys/net/udp.m "$OUT/sys/net/"   # network byte order too
    # the tree's tcp.m (2026-09-14): network byte order, real checksum, modular
    # sequence numbers, options skipped, MSS 536, TTL 64. tcp.d is unchanged;
    # a world build compiles `mx tcp.d` to /sys and `mx tcp` to /bin in PRE
    # (like udp), or tcp is compiled per program against the board's world.
    cp "$ROOT"/excelsior/src/sys/net/tcp.m "$OUT/sys/net/"
fi
if [ "$VMPTY" = 1 ]; then
    python3 "$ROOT/vm/vhdl/onechipbook_kronos/mkxd.py" cat "$IMAGE" /profile.@ \
        | grep -v -E 'TT2ANSI 3 177610b|tty3 KEY=/dev/key3' > "$OUT/profile.@"
fi
( cd "$OUT" && find . -type f | sort | sed 's#^\./#  #' )
