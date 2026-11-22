#!/usr/bin/env python3
"""Ground clean-up after routing and filling:
 - a stitching via that touches ground copper on only one layer bridges nothing: drop it;
 - a pour island that then touches no ground copper at all: drop it;
 - vias KiCad's DRC reported as dangling / co-located: drop them;
then refill and save.  Repeats until nothing changes (KiCad's own island removal
does not see these cases when the fill is scripted)."""
import json, os, sys
import pcbnew
from pcbnew import ToMM
HERE = os.path.dirname(os.path.abspath(__file__))
path = os.path.join(HERE, 'carrier20k.kicad_pcb')

bad = set()
try:
    d = json.load(open(os.path.join(HERE, 'out', 'drc.json')))
    for x in d['violations'] + d['unconnected_items']:
        if x['type'] in ('via_dangling', 'unconnected_items', 'holes_co_located', 'hole_to_hole'):
            for it in x['items']:
                if it['description'].startswith('Via [GND]'):
                    bad.add((round(it['pos']['x'], 3), round(it['pos']['y'], 3)))
except FileNotFoundError:
    pass

b = pcbnew.LoadBoard(path)
gnd = b.FindNet('GND').GetNetCode()
layers = (pcbnew.F_Cu, pcbnew.B_Cu)
zones = {z.GetFirstLayer(): z for z in b.Zones() if z.GetNetCode() == gnd}
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
total = 0
for rnd in range(4):
    changed = 0
    # copper of the net per layer, excluding pours: pads and tracks
    cu = {L: [] for L in layers}
    for fp in b.GetFootprints():
        for pad in fp.Pads():
            if pad.GetNetCode() == gnd:
                for L in layers:
                    if pad.IsOnLayer(L): cu[L].append(pad.GetEffectiveShape(L))
    vias = []
    for t in b.GetTracks():
        if t.GetNetCode() != gnd: continue
        if isinstance(t, pcbnew.PCB_VIA): vias.append(t)
        else: cu[t.GetLayer()].append(t.GetEffectiveShape(t.GetLayer()))
    # 1. vias that bridge nothing
    for v in vias:
        p = v.GetPosition(); key = (round(ToMM(p.x), 3), round(ToMM(p.y), 3))
        touch = {}
        for L in layers:
            s = v.GetEffectiveShape(L)
            touch[L] = any(c.Collide(s, 0) for c in cu[L]) or (L in zones and zones[L].GetFilledPolysList(L).Collide(s, 0))
        if key in bad or not (touch[pcbnew.F_Cu] and touch[pcbnew.B_Cu]):
            b.Remove(v); changed += 1
    if changed: pcbnew.ZONE_FILLER(b).Fill(b.Zones())
    # 2. islands that touch no copper of the net (pours excluded, vias included)
    vias = [t for t in b.GetTracks() if t.GetNetCode() == gnd and isinstance(t, pcbnew.PCB_VIA)]
    for L, z in zones.items():
        shapes = cu[L] + [v.GetEffectiveShape(L) for v in vias]
        polys = z.GetFilledPolysList(L); keep = pcbnew.SHAPE_POLY_SET(); dropped = 0
        for k in range(polys.OutlineCount()):
            one = polys.UnitSet(k)
            if any(one.Collide(s, 0) for s in shapes): keep.Append(one)
            else: dropped += 1
        if dropped: z.SetFilledPolysList(L, keep); changed += dropped
    total += changed
    if not changed: break
pcbnew.SaveBoard(path, b)
print('fix_vias: %d items removed in %d round(s)' % (total, rnd + 1))
