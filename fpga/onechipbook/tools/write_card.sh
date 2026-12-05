#!/bin/bash
# write_card.sh -- write Excelsior volumes into the SD card's partitions,
# refusing anything that is not the card, and reading them back afterwards.
#
#   sudo bash tools/write_card.sh /dev/sdX [xd1.dsk] [xd2.dsk]
#
# Partition 2 (unit 1, /dev/xd1) gets xd1.dsk, partition 3 (unit 2, /dev/xd2)
# gets xd2.dsk; pass - to skip one.  Each target must be a BLOCK DEVICE whose
# sector count equals the image's -- `dd of=/dev/sdX2` with the card absent
# silently creates a regular file in /dev at RAM speed, which is exactly the
# mistake this script exists to prevent.  After writing, the partition is read
# back and compared with the image.
set -eu
DEV=${1:?usage: write_card.sh /dev/sdX [xd1.dsk|-] [xd2.dsk|-]}
XD1=${2:--}; XD2=${3:--}
[ -b "$DEV" ] || { echo "refusing: $DEV is not a block device (card not inserted? run lsblk)" >&2; exit 2; }
case "$DEV" in /dev/sd?|/dev/mmcblk?) ;; *) echo "refusing: $DEV is not a whole-disk device" >&2; exit 2 ;; esac
if grep -qs "^$DEV" /proc/mounts; then echo "refusing: a partition of $DEV is mounted; umount it first" >&2; exit 2; fi
part() { case "$DEV" in /dev/mmcblk?) echo "${DEV}p$1" ;; *) echo "${DEV}$1" ;; esac; }
for stray in "$(part 2)" "$(part 3)"; do
    if [ -e "$stray" ] && [ ! -b "$stray" ]; then
        echo "refusing: $stray exists but is a regular file (a previous dd with the card absent); remove it: sudo rm $stray" >&2; exit 2
    fi
done
write_one() {   # $1 = partition number, $2 = image
    local p img secs want
    p=$(part "$1"); img=$2
    [ -b "$p" ] || { echo "refusing: $p is not a block device" >&2; exit 2; }
    secs=$(blockdev --getsz "$p"); want=$(( $(stat -c %s "$img") / 512 ))
    [ "$secs" -eq "$want" ] || { echo "refusing: $p has $secs sectors, $img needs $want (rebuild the card with mkcard.py instead)" >&2; exit 2; }
    echo "== $img -> $p ($secs sectors)"
    dd if="$img" of="$p" bs=1M conv=fsync status=progress
    sync
    echo -n "   read-back check: "
    if cmp -s <(dd if="$p" bs=1M count=$(( want / 2048 + 1 )) 2>/dev/null | head -c "$(stat -c %s "$img")") "$img"; then
        echo "identical"
    else
        echo "MISMATCH -- the card does not hold the image" >&2; exit 1
    fi
}
[ "$XD1" != - ] && write_one 2 "$XD1"
[ "$XD2" != - ] && write_one 3 "$XD2"
sync; eject "$DEV" && echo "== done, card ejected"
