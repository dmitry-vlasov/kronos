#!/usr/bin/env python3
"""Build the two-world C-toolchain XD volume:

    /c    the LEGACY native toolchain (ktool/, July world, old ABI) --
          untouched semantics, plus its cc.@/co.@ command scripts
    /c2   the OPTIMIZED world: campaign codegen + aopt in the pipeline
          (17 new .cod), new-ABI clib.cod/clib.lib, the July runtime trio
          (c_run/k_run/env -- bridge is ABI-neutral, campaign-proven),
          cc.@/co.@/cw.@ with the aopt pass, C headers, the toolchain
          sources + headers for the native bootstrap closure, and the
          test-suite sources (strtest..wptest, dry3, kmm).

Everything C-related is stored RAW (LF).  The .@ command files are
RS(0x1e)-delimited as the Excelsior shell requires.

Usage:  ./mkvol2.py [--out ctool2.dsk] [--size-mb 24]
"""
import argparse, importlib.util, os

HERE = os.path.dirname(os.path.abspath(__file__))
PH = os.path.normpath(os.path.join(HERE, ".."))            # vm/pcc-host
ROOT = os.path.normpath(os.path.join(PH, "..", ".."))      # repo root
PRIST = os.path.join(ROOT, "excelsior/src/users/misc/pcc")

_spec = importlib.util.spec_from_file_location(
    "mkxd", os.path.join(ROOT, "vm/vhdl/onechipbook_kronos/mkxd.py"))
mk = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(mk)

RS = b"\x1e"
def script(*lines):
    return RS.join(l.encode() for l in lines) + RS

CC_OLD = script("cpp $1.c -o $1.i", "p_code $1.i $1.a", "a_asm $1.a", "lnk $1.o")
CO_OLD = script("cpp $1.c -o $1.i", "p_code $1.i $1.a", "a_asm $1.a")
# -I. : angle includes (<stdio.h>) resolve in the cwd -- the headers are
# staged flat next to the sources.  -Dkronos -DexcII: the platform defines
# every host-side build uses; preprocessing without them diverges the
# closure (July lesson: pass defines must match the host build exactly).
CPPLINE = "cpp -I. -Dkronos -DexcII $1.c -o $1.i"
CC_NEW = script(CPPLINE, "p_code $1.i $1.a", "aopt $1.a",
                "a_asm $1.a", "lnk $1.o")
CO_NEW = script(CPPLINE, "p_code $1.i $1.a", "aopt $1.a",
                "a_asm $1.a")
# whole-program cc: single-file programs only (R11) -- never libraries
CW_NEW = script(CPPLINE, "p_code $1.i $1.a", "aopt -w $1.a",
                "a_asm $1.a", "lnk $1.o")
# compile-toolchain: the pcc modules build with -DKRONOS2 -DBUG4 on top
CT_NEW = script("cpp -I. -DKRONOS2 -DBUG4 -Dkronos -DexcII $1.c -o $1.i",
                "p_code $1.i $1.a", "aopt $1.a", "a_asm $1.a")
# native closure: relink every toolchain program from the natively-built .o
# (run AFTER all the `co <module>` compiles; lnk lnk.o goes last)
LINKC2 = script(
    "lnk cpp.o cpy.o",
    "lnk p_cgram.o p_code.o p_common.o p_local2.o p_match.o p_order.o p_pftn.o p_reader.o p_scan.o p_trees.o",
    "lnk a_asm.o a_asm1.o a_asm2.o",
    "lnk aopt.o",
    "lnk lnk.o")


def rd(p):
    return open(p, "rb").read()


def lf(p):
    """host text -> LF bytes (strip CR)"""
    return rd(p).replace(b"\r\n", b"\n").replace(b"\r", b"\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="ctool2.dsk")
    ap.add_argument("--size-mb", type=int, default=24)
    ap.add_argument("--flat-src", action="store_true",
                    help="store the toolchain sources+headers FLAT in /c2 "
                         "(the native closure rebuild compiles from cwd)")
    args = ap.parse_args()

    t = mk.now_ktime()
    v = mk.Volume.blank(args.size_mb, "ctool2", t)

    def put_dir(parent_ino, items, ino=None):
        """items: list of (name, bytes) or (name, ino, D_DIR)"""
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

    # ---- /c : the legacy ktool world, verbatim -------------------------
    legacy = []
    for sub in ("bin", "lib", "include", "examples"):
        d = os.path.join(PH, "ktool", sub)
        for name in sorted(os.listdir(d)):
            legacy.append((name, rd(os.path.join(d, name))))
    legacy.append(("cc.@", CC_OLD))
    legacy.append(("co.@", CO_OLD))
    c_ino = put_dir(0, legacy)

    # ---- /c2 : the optimized world -------------------------------------
    B2 = os.path.join(HERE, "build")
    c2 = []
    for name in sorted(os.listdir(B2)):
        if name.endswith(".cod"):
            c2.append((name, rd(os.path.join(B2, name))))
    c2.append(("clib.cod", rd(os.path.join(PH, "crts/build/clib.cod"))))
    c2.append(("clib.lib", rd(os.path.join(PH, "crts/build/clib.lib"))))
    for name in ("c_run.cod", "k_run.cod", "env.cod"):
        c2.append((name, rd(os.path.join(PH, "ktool/bin", name))))
    c2.append(("cc.@", CC_NEW))
    c2.append(("co.@", CO_NEW))
    c2.append(("cw.@", CW_NEW))
    c2.append(("ct.@", CT_NEW))
    c2.append(("linkc2.@", LINKC2))
    # host-built gate programs (tests/build_tests.sh) -- the reference
    # binaries; a native `cc <test>` overwrites them deliberately
    tb = os.path.join(PH, "tests", "build")
    for name in sorted(os.listdir(tb)):
        if name.endswith(".cod"):
            c2.append((name, rd(os.path.join(tb, name))))
    # C headers for native #include
    inc = [(n, lf(os.path.join(PH, "include", n)))
           for n in sorted(os.listdir(os.path.join(PH, "include")))
           if n.endswith(".h")]
    # toolchain sources + the headers they include (for the closure)
    src = []
    for n in sorted(os.listdir(HERE)):
        if n.endswith(".c") or n == "mfile1.h":
            src.append((n, lf(os.path.join(HERE, n))))
    for d, names in ((os.path.join(PRIST, "dopcc"), None),
                     (os.path.join(PH, "doasm"), None),
                     (os.path.join(PRIST, "docpp"), None)):
        for n in sorted(os.listdir(d)):
            if n.endswith(".h") and n not in [s[0] for s in src]:
                src.append((n, lf(os.path.join(d, n))))
    # test sources
    tests = []
    tdir = os.path.join(PH, "tests")
    for n in sorted(os.listdir(tdir)):
        if n.endswith(".c"):
            tests.append((n, lf(os.path.join(tdir, n))))
    tests.append(("dry3.c", lf(os.path.join(ROOT, "vm/uart/dry_ext.c.example"))))
    tests.append(("kmm.c", lf(os.path.join(PH, "mmbuild/mmverify.c"))))

    c2_ino = v.alloc_inode()
    inc_ino = put_dir(c2_ino, inc)
    c2_items = c2 + [("include", inc_ino, mk.D_DIR)]
    if args.flat_src:
        c2_items += src                # sources+headers flat: cwd compiles
        seen = set(s[0] for s in src)  # C headers flat too (angle includes)
        c2_items += [h for h in inc if h[0] not in seen]
    else:
        src_ino = put_dir(c2_ino, src)
        c2_items += [("src", src_ino, mk.D_DIR)]
    c2_items += tests                  # test sources flat in /c2
    put_dir(0, c2_items, ino=c2_ino)

    v._extend_root([("c", c_ino, mk.D_DIR), ("c2", c2_ino, mk.D_DIR)])
    v.save(args.out)
    print("built %s: /c legacy (%d files) + /c2 new (%d files, %d hdrs, %d src, %d tests)"
          % (args.out, len(legacy), len(c2), len(inc), len(src), len(tests)))
    print("blocks free: %d / %d ; inodes free: %d / %d"
          % (v.blocks_free(), v.b_no, v.inodes_free(), v.i_no))


if __name__ == "__main__":
    main()
