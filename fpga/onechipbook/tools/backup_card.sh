#!/bin/bash
# backup_card.sh -- image the whole OneChipBook SD card and carve its
# partitions out of the image, so the board's CURRENT state is kept before
# anything is written to the card.
#
#   sudo bash tools/backup_card.sh /dev/sdX [DEST_DIR]
#   bash tools/backup_card.sh card.img [DEST_DIR]        # an image file works too
#
# DEST_DIR defaults to ~/dev/kronos-backups/<date>/card.  Produces:
#   card.img                  the whole card, byte for byte (dd, conv=fsync)
#   card.img.sha256
#   partitions.txt            the MBR table: index, type, start LBA, sectors
#   p1_xd0.dsk p2_xd1.dsk p3_xd2.dsk p4_fat.img   each primary partition
#   p*_info.txt               `mkxd.py info` of the Excelsior volumes (a
#                             sanity check that the carve-out is right)
#
# The card is identified by hand (lsblk), never guessed: a wrong /dev name
# would image the wrong disk.  Reading a block device needs root, hence sudo;
# the files are chowned back to the invoking user.
set -eu
SRC=${1:?usage: backup_card.sh /dev/sdX|card.img [DEST_DIR]}
ME=${SUDO_USER:-$USER}
HOME_DIR=$(getent passwd "$ME" | cut -d: -f6)
DEST=${2:-$HOME_DIR/dev/kronos-backups/$(date +%F)/card}
HERE=$(cd "$(dirname "$0")" && pwd)
MKXD="$HERE/../mkxd.py"

if [ -b "$SRC" ]; then
    case "$SRC" in /dev/sd?|/dev/mmcblk?|/dev/nvme?n?) ;; *) echo "refusing: $SRC is not a whole-disk device" >&2; exit 2 ;; esac
    if grep -qs "^$SRC" /proc/mounts; then echo "refusing: a partition of $SRC is mounted; umount it first" >&2; exit 2; fi
    SECS=$(blockdev --getsz "$SRC")
elif [ -f "$SRC" ]; then
    SECS=$(( $(stat -c %s "$SRC") / 512 ))
else
    echo "no such device or file: $SRC" >&2; exit 2
fi
echo "== $SRC: $SECS sectors ($(( SECS / 2048 )) MiB) -> $DEST"
mkdir -p "$DEST"

if [ ! -f "$DEST/card.img" ]; then
    dd if="$SRC" of="$DEST/card.img" bs=4M status=progress conv=fsync
else
    echo "card.img already there -- not overwriting; carving from it"
fi
( cd "$DEST" && sha256sum card.img > card.img.sha256 )

python3 - "$DEST" <<'EOF'
import os, struct, sys
D = sys.argv[1]; img = os.path.join(D, "card.img")
with open(img, "rb") as f:
    mbr = f.read(512)
if mbr[510:512] != b"\x55\xaa":
    sys.exit("no MBR signature at sector 0 -- not a partitioned Kronos card")
names = {1: "xd0", 2: "xd1", 3: "xd2", 4: "fat"}
lines = []
for i in range(4):
    e = mbr[446 + 16 * i: 462 + 16 * i]
    ptype = e[4]; start, count = struct.unpack_from("<II", e, 8)
    if count == 0:
        continue
    lines.append("p%d type=%02x start_lba=%d sectors=%d (%.1f MiB)" % (i + 1, ptype, start, count, count / 2048))
    out = os.path.join(D, "p%d_%s.%s" % (i + 1, names[i + 1], "dsk" if ptype == 0xDA else "img"))
    with open(img, "rb") as f, open(out, "wb") as o:
        f.seek(start * 512); left = count * 512
        while left:
            chunk = f.read(min(left, 1 << 22)); o.write(chunk); left -= len(chunk)
open(os.path.join(D, "partitions.txt"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
EOF

for p in "$DEST"/p*_xd?.dsk; do
    [ -f "$p" ] || continue
    python3 "$MKXD" info "$p" > "${p%.dsk}_info.txt" 2>&1 || true
    grep -E 'label|magic|blocks ' "${p%.dsk}_info.txt" | sed "s#^#  $(basename "$p"): #"
done
[ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER" "$DEST"
ls -la "$DEST"
echo "== done: $DEST"
