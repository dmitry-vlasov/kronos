#!/usr/bin/env python3
"""Extract files from an Excelsior XD volume to the host.

    xdget.py vol.dsk /c2/foo.a out/           one file
    xdget.py vol.dsk /c2 out/ --glob .a       every *.a in that directory

Used by the native-bootstrap closure: pull the natively-compiled .i/.a/.o/
.cod out of the VM's volume and byte-compare them against the cross-built
references in rt2/build/.
"""
import argparse, importlib.util, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
_spec = importlib.util.spec_from_file_location(
    "mkxd", os.path.join(ROOT, "vm/vhdl/onechipbook_kronos/mkxd.py"))
mk = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(mk)


def resolve(v, path):
    """inode number for an absolute in-volume path ('' or '/' = root)."""
    ino = 0
    for part in path.strip("/").split("/"):
        if not part:
            continue
        for name, num, kind in v.read_dir(v.inode(ino)):
            if name == part:
                ino = num
                break
        else:
            sys.exit("xdget: %s: no entry %r" % (path, part))
    return ino


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("vol"); ap.add_argument("path"); ap.add_argument("out")
    ap.add_argument("--glob", default=None,
                    help="treat PATH as a directory; extract entries whose "
                         "name ends with this suffix")
    args = ap.parse_args()
    v = mk.Volume.load(args.vol)
    os.makedirs(args.out, exist_ok=True)
    ino = resolve(v, args.path)
    node = v.inode(ino)
    if args.glob is not None:
        n = 0
        for name, num, kind in v.read_dir(node):
            if name in (".", "..") or (kind & mk.D_DIR):
                continue
            if not name.endswith(args.glob):
                continue
            open(os.path.join(args.out, name), "wb").write(
                v.read_file(v.inode(num)))
            n += 1
        print("xdget: %d file(s) -> %s" % (n, args.out))
    else:
        name = args.path.rstrip("/").split("/")[-1]
        open(os.path.join(args.out, name), "wb").write(v.read_file(node))
        print("xdget: %s -> %s" % (name, args.out))


if __name__ == "__main__":
    main()
