#!/usr/bin/env python3
"""Report a KRONOS_OPHIST dump: histrep.py FILE [section] [loops]
-> top opcodes, per-iteration counts."""
import os, re, sys
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))
names = {}
for ln in open(os.path.join(ROOT, 'toolchain/pcc/include/instr.h')):
    m = re.match(r'#\s*define\s+(\w+)\s+0x([0-9A-Fa-f]+)', ln)
    if m: names.setdefault(int(m.group(2), 16), m.group(1))
f = sys.argv[1]; want = int(sys.argv[2]) if len(sys.argv) > 2 else 1
loops = int(sys.argv[3]) if len(sys.argv) > 3 else 0
secs = []; cur = None
for ln in open(f):
    if ln.startswith('# section'):
        m = re.search(r'total_instr (\d+) data_rd (\d+) data_wr (\d+)', ln)
        cur = {'total': int(m.group(1)), 'rd': int(m.group(2)),
               'wr': int(m.group(3)), 'ops': {}}
        secs.append(cur)
    elif ln.startswith('#'): continue
    elif cur is not None:
        op, n = ln.split(); cur['ops'][int(op, 16)] = int(n)
s = secs[want]
print('section %d: %d instr, %d data reads, %d data writes'
      % (want, s['total'], s['rd'], s['wr']))
if loops:
    print('per iteration: %.1f instr, %.1f rd, %.1f wr'
          % (s['total']/loops, s['rd']/loops, s['wr']/loops))
tot = s['total']
for op, n in sorted(s['ops'].items(), key=lambda x: -x[1])[:40]:
    print('  %-8s %02X %12d  %5.1f%%%s'
          % (names.get(op, '?'), op, n, 100.0*n/tot,
             ('  %8.1f/iter' % (n/loops)) if loops else ''))
