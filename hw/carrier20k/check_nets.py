#!/usr/bin/env python3
"""Compare the netlist KiCad exported from the schematic with the board's pad nets."""
import re, sys, os
import pcbnew
HERE = os.path.dirname(os.path.abspath(__file__))
def tok(s): return re.findall(r'\(|\)|"(?:[^"\\]|\\.)*"|[^\s()]+', s)
def parse(tk, i=0):
    out = []
    while i < len(tk):
        t = tk[i]
        if t == '(':
            sub, i = parse(tk, i + 1); out.append(sub)
        elif t == ')': return out, i + 1
        else: out.append(t); i += 1
    return out, i
tree, _ = parse(tok(open(os.path.join(HERE, 'out', 'carrier20k.net')).read()))
sch = {}
for e in tree[0]:
    if isinstance(e, list) and e[0] == 'nets':
        for net in e[1:]:
            name = [x for x in net if isinstance(x, list) and x[0] == 'name'][0][1].strip('"')
            for node in net:
                if isinstance(node, list) and node[0] == 'node':
                    ref = [x for x in node if isinstance(x, list) and x[0] == 'ref'][0][1].strip('"')
                    pin = [x for x in node if isinstance(x, list) and x[0] == 'pin'][0][1].strip('"')
                    if not name.startswith('unconnected-'): sch[(ref, pin)] = name
b = pcbnew.LoadBoard(os.path.join(HERE, 'carrier20k.kicad_pcb'))
pcb = {}
for fp in b.GetFootprints():
    for pad in fp.Pads():
        n = pad.GetNetname()
        if n: pcb[(fp.GetReference(), pad.GetNumber())] = n
bad = 0
for k in sorted(set(sch) | set(pcb)):
    a, c = sch.get(k), pcb.get(k)
    if a != c:
        # a schematic net with a single node has no counterpart on the board, that is fine only if unnamed
        print('MISMATCH %s.%s schematic=%s board=%s' % (k[0], k[1], a, c)); bad += 1
print('nets compared: %d schematic nodes, %d board pads, %d mismatches' % (len(sch), len(pcb), bad))
sys.exit(1 if bad else 0)
