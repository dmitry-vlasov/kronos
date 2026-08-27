#!/usr/bin/env python3
"""Build the /c3 (ANSI) C-toolchain XD volume:

    /c3            18 toolchain .cod (cpp cpy p_cparse.. a_asm.. lnk aopt)
                   + the ANSI clib.cod/clib.lib + runtime trio
                   + cc.@ co.@ cw.@ ct.@ linkc3.@
                   + the toolchain sources FLAT (native closure compiles from cwd)
                   + the ANSI gate sources (tests/ansi/*.c) and host-built .cod
    /c3/include    ANSI headers (include3/) -- for user programs (cc/co/cw)
    /c3/knr        K&R headers (include/)   -- for the toolchain (ct)

Usage:  ./mkvol3.py [--out ctool3.dsk] [--size-mb 24]
"""
import argparse, importlib.util, os
HERE = os.path.dirname(os.path.abspath(__file__))
PH = os.path.normpath(os.path.join(HERE, ".."))
ROOT = os.path.normpath(os.path.join(PH, "..", ".."))
_spec = importlib.util.spec_from_file_location(
    "mkxd", os.path.join(ROOT, "vm/vhdl/onechipbook_kronos/mkxd.py"))
mk = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(mk)

RS = b"\x1e"
def script(*lines):
    return RS.join(l.encode() for l in lines) + RS
rd = lambda p: open(p, "rb").read()
def lf(p):
    return rd(p).replace(b"\r\n", b"\n").replace(b"\r", b"\n")

CPPLINE = "cpp -Iinclude -Dkronos -DexcII $1.c -o $1.i"
CC = script(CPPLINE, "p_code $1.i $1.a", "aopt $1.a", "a_asm $1.a", "lnk $1.o")
CO = script(CPPLINE, "p_code $1.i $1.a", "aopt $1.a", "a_asm $1.a")
CW = script(CPPLINE, "p_code $1.i $1.a", "aopt -w $1.a", "a_asm $1.a", "lnk $1.o")
# compile-toolchain: K&R headers.  ct = the pcc modules (p_*: -DKRONOS2
# -DBUG4, exactly like the host build); ck = cpp/cpy, a_asm*, lnk, aopt
# (NO KRONOS2: asm.h sizes its tables on it -- with it the closure diverges)
CT = script("cpp -Iknr -DKRONOS2 -DBUG4 -Dkronos -DexcII $1.c -o $1.i",
            "p_code $1.i $1.a", "aopt $1.a", "a_asm $1.a")
CK = script("cpp -Iknr -Dkronos -DexcII $1.c -o $1.i",
            "p_code $1.i $1.a", "aopt $1.a", "a_asm $1.a")
LINKC3 = script(
    "lnk cpp.o cpy.o",
    "lnk p_cparse.o p_code.o p_common.o p_local2.o p_match.o p_order.o p_pftn.o p_reader.o p_scan.o p_trees.o",
    "lnk a_asm.o a_asm1.o a_asm2.o",
    "lnk aopt.o",
    "lnk lnk.o")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="ctool3.dsk")
    ap.add_argument("--size-mb", type=int, default=24)
    ap.add_argument("--clib", default=os.path.join(PH, "crts/build3"), help="dir with clib.cod/clib.lib (crts/build = the K&R clib)")
    args = ap.parse_args()
    t = mk.now_ktime()
    v = mk.Volume.blank(args.size_mb, "ctool3", t)

    def put_dir(parent_ino, items, ino=None):
        if ino is None:
            ino = v.alloc_inode()
        entries = [("..", parent_ino, mk.D_DIR | mk.D_HIDDEN)]
        for it in items:
            if len(it) == 3:
                entries.append(it)
            else:
                name, data = it
                entries.append((name, v.store_file(data, t, t), mk.D_FILE))
        v.write_dir(ino, entries, t, t)
        return ino

    B3 = os.path.join(HERE, "build")
    c3 = []
    for name in sorted(os.listdir(B3)):
        if name.endswith(".cod"):
            c3.append((name, rd(os.path.join(B3, name))))
    for name in ("clib.cod", "clib.lib", "cmath.cod", "setjmp.cod", "matherr.cod"):
        p = os.path.join(args.clib, name)
        if os.path.exists(p): c3.append((name, rd(p)))
    for name in ("c_run.cod", "k_run.cod", "env.cod"):
        # prefer the bridge next to --clib (the ANSI world's, with real
        # unlink/rename) so the VM matches what the board actually runs
        q = os.path.join(args.clib, name)
        c3.append((name, rd(q if os.path.exists(q) else os.path.join(PH, "ktool/bin", name))))
    c3 += [("cc.@", CC), ("co.@", CO), ("cw.@", CW), ("ct.@", CT), ("ck.@", CK), ("linkc3.@", LINKC3)]
    # toolchain sources + their private headers, flat
    for n in sorted(os.listdir(HERE)):
        if n.endswith(".c") or n.endswith(".h"):
            c3.append((n, lf(os.path.join(HERE, n))))
    # ANSI gate sources and host-built binaries
    ta = os.path.join(PH, "tests", "ansi")
    for n in sorted(os.listdir(ta)):
        if n.endswith(".c"):
            c3.append((n, lf(os.path.join(ta, n))))
    tb = os.path.join(ta, "build")
    if os.path.isdir(tb):
        for n in sorted(os.listdir(tb)):
            if n.endswith(".cod"):
                c3.append((n, rd(os.path.join(tb, n))))
    inc3 = [(n, lf(os.path.join(PH, "include3", n)))
            for n in sorted(os.listdir(os.path.join(PH, "include3"))) if n.endswith(".h")]
    knr = [(n, lf(os.path.join(PH, "include", n)))
           for n in sorted(os.listdir(os.path.join(PH, "include"))) if n.endswith(".h")]

    c3_ino = v.alloc_inode()
    inc_ino = put_dir(c3_ino, inc3)
    knr_ino = put_dir(c3_ino, knr)
    put_dir(0, c3 + [("include", inc_ino, mk.D_DIR), ("knr", knr_ino, mk.D_DIR)], ino=c3_ino)
    v._extend_root([("c3", c3_ino, mk.D_DIR)])
    v.save(args.out)
    print("built %s: /c3 (%d files, %d ansi hdrs, %d knr hdrs)" % (args.out, len(c3), len(inc3), len(knr)))
    print("blocks free: %d / %d ; inodes free: %d / %d"
          % (v.blocks_free(), v.b_no, v.inodes_free(), v.i_no))

if __name__ == "__main__":
    main()
