#!/usr/bin/env python3
"""Stage the ANSI gate programs on a small XD volume for the VM:
   /t : clib.cod + clib.lib + the runtime trio + every tests/ansi/build/*.cod
Usage: mkvol.py [--out ansi.dsk] [--size-mb 8]   then
   XD2=ansi.dsk CMDS='cd /usr1/t;anstest' python3 vm/int/tools/vmdrive.py
"""
import argparse, importlib.util, os
HERE = os.path.dirname(os.path.abspath(__file__))
PH = os.path.normpath(os.path.join(HERE, "..", ".."))       # vm/pcc-host
ROOT = os.path.normpath(os.path.join(PH, "..", ".."))       # repo root
_spec = importlib.util.spec_from_file_location(
    "mkxd", os.path.join(ROOT, "vm/vhdl/onechipbook_kronos/mkxd.py"))
mk = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(mk)
rd = lambda p: open(p, "rb").read()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(HERE, "ansi.dsk"))
    ap.add_argument("--size-mb", type=int, default=8)
    ap.add_argument("--extra", default=None, help="stage every file of this directory too")
    ap.add_argument("--clib", default=os.path.join(PH, "crts/build3"),
                    help="dir holding clib.cod/clib.lib (and cmath.cod ...)")
    args = ap.parse_args()
    t = mk.now_ktime()
    v = mk.Volume.blank(args.size_mb, "ansi", t)
    items = []
    for name in ("clib.cod", "clib.lib", "cmath.cod", "setjmp.cod", "matherr.cod"):
        p = os.path.join(args.clib, name)
        if os.path.exists(p): items.append((name, rd(p)))
    for name in ("c_run.cod", "k_run.cod", "env.cod"):
        # the ANSI world's bridge (real unlink/rename, 2026-08) lives next to its clib;
        # the K&R world keeps ktool/bin's
        p = os.path.join(args.clib, name)
        items.append((name, rd(p if os.path.exists(p) else os.path.join(PH, "ktool/bin", name))))
    bd = os.path.join(HERE, "build")
    for name in sorted(os.listdir(bd)):
        if name.endswith(".cod"):
            items.append((name, rd(os.path.join(bd, name))))
    if args.extra:
        for name in sorted(os.listdir(args.extra)):
            p = os.path.join(args.extra, name)
            if os.path.isfile(p): items.append((name, rd(p)))
    ino = v.alloc_inode()
    entries = [("..", 0, mk.D_DIR | mk.D_HIDDEN)]
    for name, data in items:
        entries.append((name, v.store_file(data, t, t), mk.D_FILE))
    v.write_dir(ino, entries, t, t)
    v._extend_root([("t", ino, mk.D_DIR)])
    v.save(args.out)
    print("built %s with %d files in /t" % (args.out, len(items)))

if __name__ == "__main__":
    main()
