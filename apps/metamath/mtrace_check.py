#!/usr/bin/env python3
"""Replay an -DMTRACE clib trace (M <bytes> <addr> / F <addr> / R <addr> <bytes>
lines, as captured in a VM console log) and report the first invalid free,
overlapping live blocks, and the history of any offending address."""
import re, sys
log = open(sys.argv[1], 'rb').read().decode('latin1')
ev = [(m.group(1), m.group(2), m.group(3)) for m in re.finditer(r'(?<![0-9A-Za-z_])(M|F|R|W) ([0-9a-f]+)(?: ([0-9a-f]+))?\r?$', log, re.M)]  # stdout text may precede a record on the line
live = {}      # addr -> (size, event index)
hist = {}      # addr -> list of (index, what)
bad = 0
# W <blocks> <busy> is printed at the ENTRY of the next M/F call: compare with
# what the previous call must have left behind (F: busy-1; M: busy+1 or +2)
prev_op, prev_busy = None, None
for i, (op, a, b) in enumerate(ev):
    if op == 'W':
        busy = int(b)
        if prev_busy is not None:
            ok = {'F': [prev_busy-1], 'M': [prev_busy+1, prev_busy+2], 'R': [prev_busy], None: [prev_busy]}[prev_op]
            if busy not in ok:
                print(f'#{i}: W busy={busy} after {prev_op} (was {prev_busy}) -> HEADER CLOBBERED between the previous call and this one'); bad += 1
        prev_busy = busy; prev_op = None
        continue
    if op in 'MF': prev_op = op
    if op == 'M':
        size, addr = int(a), int(b, 16)
        for la, (ls, li) in live.items():
            if addr < la + ls and la < addr + size:
                print(f'#{i}: M {size} @{addr:x} OVERLAPS live {la:x}+{ls} (from #{li})'); bad += 1
        live[addr] = (size, i); hist.setdefault(addr, []).append((i, f'M {size}'))
    elif op == 'F':
        addr = int(a, 16)
        hist.setdefault(addr, []).append((i, 'F'))
        if addr == 0: continue
        if addr in live: del live[addr]
        else:
            print(f'#{i}: F {addr:x} INVALID (never live) history={hist[addr]}'); bad += 1
            # nearest live blocks
            near = sorted(live.items(), key=lambda kv: abs(kv[0]-addr))[:2]
            for la, (ls, li) in near: print(f'    nearest live {la:x}+{ls} (#{li}) delta={addr-la}')
    elif op == 'R':
        hist.setdefault(int(a, 16), []).append((i, f'R {int(b)}'))
print(f'{len(ev)} events, {len(live)} blocks still live at end, {bad} problems')
