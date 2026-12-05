#!/usr/bin/env python3
"""Byte-compare natively built .o/.cod against the cross-built references,
ignoring the 4-byte build timestamp word at offset 4..7.

    cmpobj.py <refdir> <nativedir> mod1 mod2 ...
"""
import os, sys

def same(a, b, ext):
    if len(a) != len(b):
        return False
    # .o: the build timestamp at 4..7; .cod: def_time (4..7) and imp_time (8..11)
    n = 12 if ext == ".cod" else 8
    return a[:4] == b[:4] and a[n:] == b[n:]

def main():
    ref, nat = sys.argv[1], sys.argv[2]
    mods = sys.argv[3:]
    ok = bad = missing = 0
    for m in mods:
        for ext in (".o", ".cod"):
            r = os.path.join(ref, m + ext)
            n = os.path.join(nat, m + ext)
            if not os.path.exists(r):
                continue
            if not os.path.exists(n):
                print("  MISSING native %s%s" % (m, ext)); missing += 1; continue
            a = open(r, "rb").read(); b = open(n, "rb").read()
            if same(a, b, ext):
                ok += 1
            else:
                bad += 1
                # first differing offset
                off = next((i for i in range(min(len(a), len(b))) if a[i] != b[i] and not 4 <= i < (12 if ext == '.cod' else 8)), min(len(a), len(b)))
                print("  DIFF %s%s: ref %d bytes, native %d bytes, first diff at %d" % (m, ext, len(a), len(b), off))
    print("closure: %d identical, %d differ, %d missing" % (ok, bad, missing))
    sys.exit(1 if bad or missing else 0)

if __name__ == "__main__":
    main()
