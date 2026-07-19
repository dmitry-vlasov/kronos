#!/usr/bin/env python3
"""Widen the Excelsior console from 80 columns to the VGA console's full width.

The OS's terminal geometry lives in ONE place: TT2ANSI's tt_reset, which does

    type     :=52;   hbar:=HBAR;
    lines    :=50;   vbar:=VBAR;
    columns  :=80;   back:=-2;

lines:=50 already matches the VGA console's 50 rows, which is why the vertical
size is right. columns:=80 is why 48 of our 128 columns sit unused.

Rebuilding the driver from source is the "proper" route, but it needs write
access to /sys (guest gets "security violation") and a `config -b` that rewrites
the bootable system -- a lot of risk for one constant. In compiled M-code that
constant is a single `lib` immediate, so this patches it directly:

    10 34   lib 52    type:=52
    10 a4   lib 164   hbar:=HBAR
    10 32   lib 50    lines:=50
    10 b3   lib 179   vbar:=VBAR
    10 50   lib 80    columns:=80     <-- the byte this changes

The lib 164 / lib 179 in the same procedure are what prove the immediate is
ZERO-extended, so 128 (0x80) is safe and does not come out negative: those are
the HBAR/VBAR pseudographics codes, and the frames draw correctly.

The site is found by SEARCHING for that signature, not by fixed offsets, so it
works on an image that has been used and written to. Verified in the reference
VM: the shell's command-line clear grows from 70 to 118 spaces (columns-10),
and the boot output is byte-identical otherwise.
"""
import argparse
import shutil
import sys

# lib 52, .., lib 50, .., lib 80 -- the tt_reset constant run
SIG = bytes.fromhex("1034702610a47126058802c2020002d4261032722610b373"
                    "260588018802c2030002d426")
COLS_OFF = len(SIG) + 1          # the byte after the trailing "10"


def sites(d):
    out, i = [], 0
    while True:
        i = d.find(SIG, i + 1)
        if i < 0:
            return out
        if d[i + len(SIG) - 1] == 0x10 or d[i + len(SIG)] == 0x10:
            out.append(i)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("image", help="disk image (patched IN PLACE unless -o)")
    ap.add_argument("-o", "--out", help="write here instead of in place")
    ap.add_argument("-c", "--columns", type=int, default=128,
                    help="new column count, 1..255 (default 128)")
    ap.add_argument("-n", "--dry-run", action="store_true")
    a = ap.parse_args()

    if not 1 <= a.columns <= 255:
        sys.exit("columns must be 1..255 (it is a single lib immediate)")

    d = bytearray(open(a.image, "rb").read())
    found = []
    i = 0
    while True:
        i = d.find(SIG, i + 1)
        if i < 0:
            break
        off = i + len(SIG)
        if d[off] != 0x10:                       # must be the lib opcode
            continue
        found.append(off + 1)

    if not found:
        sys.exit("tt_reset signature not found -- wrong image, or a driver "
                 "build this script does not know")

    old = set(d[p] for p in found)
    print("found %d copies of tt_reset; current columns: %s"
          % (len(found), ", ".join(str(v) for v in sorted(old))))
    if a.dry_run:
        print("dry run, nothing written")
        return

    for p in found:
        d[p] = a.columns

    dst = a.out or a.image
    if a.out:
        shutil.copyfile(a.image, a.out)
    open(dst, "wb").write(bytes(d))
    print("patched %d sites -> columns = %d\nwrote %s" % (len(found), a.columns, dst))


if __name__ == "__main__":
    main()
