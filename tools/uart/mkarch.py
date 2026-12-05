#!/usr/bin/env python3
"""Build a flat archive for tools/uart/unpack.c:  <name> <len>\n<raw bytes> ...
   mkarch.py out.arc file1 file2 ...        (names are basenames)"""
import os, sys
out = sys.argv[1]
with open(out, 'wb') as o:
    for f in sys.argv[2:]:
        b = open(f, 'rb').read()
        o.write(('%s %d\n' % (os.path.basename(f), len(b))).encode())
        o.write(b)
print('%s: %d files, %d bytes' % (out, len(sys.argv) - 2, os.path.getsize(out)))
