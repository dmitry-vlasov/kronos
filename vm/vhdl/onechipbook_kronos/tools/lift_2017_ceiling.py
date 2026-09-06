#!/usr/bin/env python3
"""Install a bootable system image into an XD volume IN PLACE.

!!! READ THIS FIRST -- the obvious use of this tool DOES NOT WORK !!!

    Transplanting the 2025-12 /SYSTEM.BOOT into the shipped Feb-2001 world DOES
    lift the 2017 date ceiling -- `dt` then reports the true year -- and it looks
    like a clean fix, because `dt` and `ls` run fine. But `cat`, `du` and `mou`
    all die with

        #run "cat"(recompile "cat": time conflict with "Terminal")

    since every .cod records the definition timestamp it was compiled against
    and the December world was rebuilt wholesale. Only running more than one
    program catches it. Lifting the ceiling needs a COHERENT WORLD -- the whole
    December xd1, or a full native rebuild -- not a boot image on its own.

    This is kept for the day a COMPATIBLE boot image exists (one built by
    rebuilding the machine's own world). Do NOT point it at a boot image from a
    different build of the world. Investigated 2026-09-06.

WHY THE CEILING EXISTS
    XD.doio calls tim.pack(y,m,d,...) + tim.set_time() on EVERY disk request.
    The Time linked into the SHIPPED boot image has LAST_YEAR = 2017, so pack()
    returns -1 for anything later and set_time(-1) drops the whole machine back
    to the 1986 epoch -- on every single disk access. That is why the RTC has to
    be kept ten years slow.

    The fix already exists: the 2025-12 release rebuilt Time from a source that
    has LAST_YEAR = 2053 (excelsior/src/sys/lib/Time.m) and relinked the boot
    image. This tool transplants ONLY that boot image.

THE ONE THING THAT MATTERS
    The boot image must be written INTO ITS EXISTING BLOCKS. The booter loads it
    from the blocks recorded for it, not by looking the name up -- so creating a
    new /SYSTEM.BOOT file changes nothing at all (verified: the machine still
    reported 1986). This is the same reason patch_columns.py edits the image in
    place. December's image is 298520 bytes against the shipped 298656, so it
    fits the blocks it is replacing.

    Nothing else is touched: no recompile, no .sym regenerated, so every version
    key in the world stays valid and every other file is left alone.

AND THE COLUMN PATCH
    The 128-column console patch lives INSIDE the boot image, so replacing it
    reverts the console to 80 columns. This re-applies patch_columns.py
    afterwards by default (--columns 0 to skip).

VERIFIED IN THE VM before it was ever pointed at a card: an untouched Feb-2001
world reports "Wed Jan 01 00:00.59 1986" and the same world with this one file
swapped reports the true "Sun Sep 06 11:53.43 2026".

USAGE
    # always back up first -- this writes to the volume in place
    lift_2017_ceiling.py CARD_OR_IMAGE --backup xd1_before.bin [--dry-run]
    lift_2017_ceiling.py xd1.dsk --volume        # a bare xd1 volume, no MBR

The default reads the MBR and patches partition 2 (unit 1 = /dev/xd1).
"""
import argparse, importlib.util, os, struct, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
OCB  = os.path.normpath(os.path.join(HERE, ".."))
ROOT = os.path.normpath(os.path.join(OCB, "..", "..", ".."))
DEC  = os.path.join(ROOT, "excelsior/xd/xd1.dsk")     # the 2025-12 release volume

_spec = importlib.util.spec_from_file_location("mkxd", os.path.join(OCB, "mkxd.py"))
mk = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(mk)


def vol_of(raw):
    return mk.Volume(bytearray(raw) + b"\0" * ((-len(raw)) % mk.BLOCK))


def resolve(v, path):
    ino = 0
    for part in [p for p in path.strip("/").split("/") if p]:
        for n, num, k in v.read_dir(v.inode(ino)):
            if n == part:
                ino = num; break
        else:
            return None
    return ino


def partition2(raw):
    """(offset, length) of MBR partition 2, or None if there is no MBR."""
    if raw[510:512] != b"\x55\xaa":
        return None
    off = 446 + 16                      # second entry
    ent = raw[off:off + 16]
    lba, secs = struct.unpack_from("<II", ent, 8)
    if not secs:
        sys.exit("lift: partition 2 is empty -- is this the right device?")
    return lba * 512, secs * 512


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("target", help="SD card device, card image, or xd1 volume")
    ap.add_argument("--volume", action="store_true",
                    help="target is a bare xd1 volume, not a partitioned card")
    ap.add_argument("--backup", help="write the ORIGINAL volume here first (do it)")
    ap.add_argument("--boot-from", default=DEC, help="volume to take /SYSTEM.BOOT from")
    ap.add_argument("--columns", type=int, default=128,
                    help="re-apply the console width patch (0 = skip)")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    whole = open(a.target, "rb").read() if os.path.isfile(a.target) else None
    if whole is None:                                  # a block device
        with open(a.target, "rb") as f:
            whole = f.read()
    if a.volume:
        off, ln = 0, len(whole)
    else:
        p = partition2(whole)
        if p is None:
            sys.exit("lift: no MBR found; pass --volume if this is a bare xd1")
        off, ln = p
    print("target volume: offset %d, %d bytes (%.1f MB)" % (off, ln, ln / 1e6))

    raw = bytearray(whole[off:off + ln])
    if a.backup:
        open(a.backup, "wb").write(bytes(raw))
        print("backed up the ORIGINAL volume -> %s" % a.backup)
    elif not a.dry_run:
        sys.exit("lift: refusing to write without --backup (or pass --dry-run)")

    v = vol_of(raw)
    ino = resolve(v, "/SYSTEM.BOOT")
    if ino is None:
        sys.exit("lift: no /SYSTEM.BOOT on this volume")
    nd = v.inode(ino)
    blocks = v.file_blocks(nd)
    print("current /SYSTEM.BOOT: %d bytes in %d blocks" % (nd.eof, len(blocks)))

    src = vol_of(open(a.boot_from, "rb").read())
    sino = resolve(src, "/SYSTEM.BOOT")
    snode = src.inode(sino)
    data = src.read_file(snode)
    print("replacement:         %d bytes from %s" % (len(data), a.boot_from))
    cap = len(blocks) * mk.BLOCK
    if len(data) > cap:
        sys.exit("lift: replacement needs %d bytes, blocks hold %d" % (len(data), cap))

    if a.dry_run:
        print("dry run: would overwrite %d blocks in place and set eof=%d"
              % (len(blocks), len(data)))
        return

    for k, b in enumerate(blocks):                      # IN PLACE -- see the docstring
        chunk = data[k * mk.BLOCK:(k + 1) * mk.BLOCK]
        v.data[b * mk.BLOCK:(b + 1) * mk.BLOCK] = chunk + b"\0" * (mk.BLOCK - len(chunk))
    v._write_inode(ino, nd.ref, nd.mode, nd.links, len(data), snode.ctime, snode.wtime)
    patched = bytes(v.data)[:ln]

    tmp = (a.backup or a.target) + ".patched"
    open(tmp, "wb").write(patched)
    if a.columns:
        subprocess.check_call([sys.executable,
                               os.path.join(HERE, "patch_columns.py"),
                               tmp, "--columns", str(a.columns)])
        patched = open(tmp, "rb").read()
    os.unlink(tmp)

    with open(a.target, "r+b") as f:
        f.seek(off); f.write(patched); f.flush(); os.fsync(f.fileno())
    print("wrote %d bytes at offset %d in %s" % (len(patched), off, a.target))
    print("Now boot the board and run `dt` -- it should show the real year.")


if __name__ == "__main__":
    main()
