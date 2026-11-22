#!/usr/bin/env python3
"""Build carrier20k.kicad_pcb from design.py: custom footprints, outline, parts,
nets, routing (router.py), ground pours.  Run with KiCad's python: /usr/bin/python3."""
import os, sys, math
import pcbnew
from pcbnew import VECTOR2I, FromMM, ToMM
import design as D
from router import Router

HERE = os.path.dirname(os.path.abspath(__file__))
STOCK = '/usr/share/kicad/footprints'
PRETTY = os.path.join(HERE, 'carrier20k.pretty')

# ------------------------------------------------------------------ custom footprints
def fp_header():
    L = ['(footprint "OCB_Slot_2x25_RA" (version 20240108) (generator "pcbnew") (generator_version "8.0") (layer "F.Cu")',
         ' (descr "OneChipBook internal expansion slot: 2x25 right-angle male header on the card edge; even contacts in the row nearer the edge")',
         ' (tags "onechipbook slot header right angle")',
         ' (attr through_hole)',
         ' (property "Reference" "REF**" (at 30.48 2.5 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Value" "OCB_Slot_2x25_RA" (at 30.48 4 0) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Footprint" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Datasheet" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Description" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))']
    x1 = 2.54 * 24
    # silk: a bar under the inner row, pin-1 arrow, column ticks every 5
    L.append(' (fp_line (start -1.27 1.4) (end %.2f 1.4) (stroke (width 0.12) (type solid)) (layer "F.SilkS"))' % (x1 + 1.27))
    L.append(' (fp_poly (pts (xy -1.6 0) (xy -2.4 -0.5) (xy -2.4 0.5)) (stroke (width 0.1) (type solid)) (fill solid) (layer "F.SilkS"))')
    for c in (5, 10, 15, 20, 25):
        L.append(' (fp_text user "%d" (at %.2f 2.4 0) (layer "F.SilkS") (effects (font (size 0.8 0.8) (thickness 0.12))))' % (c, 2.54 * (c - 1)))
    L.append(' (fp_text user "1" (at 0 2.4 0) (layer "F.SilkS") (effects (font (size 0.8 0.8) (thickness 0.12))))')
    L.append(' (fp_rect (start -1.27 -3.81) (end %.2f 1.27) (stroke (width 0.1) (type solid)) (fill no) (layer "F.Fab"))' % (x1 + 1.27))
    L.append(' (fp_rect (start -1.52 -4.06) (end %.2f 1.52) (stroke (width 0.05) (type solid)) (fill no) (layer "F.CrtYd"))' % (x1 + 1.52))
    for n in range(1, 51):
        c = (n + 1) // 2
        x, y = 2.54 * (c - 1), 0 if n % 2 else -2.54
        shape = 'rect' if n == 1 else 'circle'
        L.append(' (pad "%d" thru_hole %s (at %.2f %.2f) (size 1.7 1.7) (drill 1) (layers "*.Cu" "*.Mask"))' % (n, shape, x, y))
    L.append(')')
    return '\n'.join(L) + '\n'

def fp_tn20k():
    hl, hw = D.U1_LEN / 2, D.U1_WID / 2
    L = ['(footprint "TangNano20K" (version 20240108) (generator "pcbnew") (generator_version "8.0") (layer "F.Cu")',
         ' (descr "Sipeed Tang Nano 20K module, 2x20 2.54 mm pins 20.32 mm apart, USB-C end at +y; pads named by the module pin numbers")',
         ' (tags "sipeed tang nano 20k gowin")',
         ' (attr through_hole)',
         ' (property "Reference" "REF**" (at 0 -28.5 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Value" "TangNano20K" (at 0 0 90) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Footprint" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Datasheet" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))',
         ' (property "Description" "" (at 0 0 0) (layer "F.Fab") (hide yes) (effects (font (size 1 1) (thickness 0.15))))',
         ' (fp_rect (start %.3f %.3f) (end %.3f %.3f) (stroke (width 0.1) (type solid)) (fill no) (layer "F.Fab"))' % (-hw, -hl, hw, hl),
         ' (fp_rect (start %.3f %.3f) (end %.3f %.3f) (stroke (width 0.12) (type solid)) (fill no) (layer "F.SilkS"))' % (-hw - 0.15, -hl - 0.15, hw + 0.15, hl + 0.15),
         ' (fp_rect (start %.3f %.3f) (end %.3f %.3f) (stroke (width 0.05) (type solid)) (fill no) (layer "F.CrtYd"))' % (-hw - 0.25, -hl - 0.25, hw + 0.25, hl + 0.25),
         ' (fp_rect (start -4.5 %.3f) (end 4.5 %.3f) (stroke (width 0.1) (type solid)) (fill no) (layer "F.Fab"))' % (hl - 3.5, hl),
         ' (fp_text user "USB-C" (at 0 %.2f 0) (layer "F.Fab") (effects (font (size 0.8 0.8) (thickness 0.12))))' % (hl - 1.7),
         ' (fp_text user "USB-C -> window" (at %.2f %.2f 90) (layer "F.SilkS") (effects (font (size 0.8 0.8) (thickness 0.12))))' % (-hw - 1.0, hl - 8),
         ' (fp_text user "SD / buttons face down" (at 0 -2 90) (layer "F.Fab") (effects (font (size 0.8 0.8) (thickness 0.12))))']
    for name in D.U1_ROW_R + D.U1_ROW_L:
        x, y = D.u1_pad_local(name)
        L.append(' (pad "%s" thru_hole circle (at %.4f %.4f) (size 1.7 1.7) (drill 1) (layers "*.Cu" "*.Mask"))' % (name, x, y))
        tx = x + (1.9 if x > 0 else -1.9)
        L.append(' (fp_text user "%s" (at %.3f %.3f 0) (layer "F.Fab") (effects (font (size 0.6 0.6) (thickness 0.1)) (justify %s)))'
                 % (name, tx, y, 'left' if x > 0 else 'right'))
    L.append(')')
    return '\n'.join(L) + '\n'

def write_footprints():
    os.makedirs(PRETTY, exist_ok=True)
    open(os.path.join(PRETTY, 'OCB_Slot_2x25_RA.kicad_mod'), 'w').write(fp_header())
    open(os.path.join(PRETTY, 'TangNano20K.kicad_mod'), 'w').write(fp_tn20k())

# ------------------------------------------------------------------ the board
def mm(x, y): return VECTOR2I(FromMM(x), FromMM(y))

def main():
    write_footprints()
    b = pcbnew.BOARD()
    bds = b.GetDesignSettings()
    bds.m_CopperEdgeClearance = FromMM(D.EDGE_CLR)
    bds.m_MinClearance = FromMM(D.CLEARANCE)
    bds.m_TrackMinWidth = FromMM(0.2)
    bds.m_ViasMinSize = FromMM(0.6)
    bds.m_MinThroughDrill = FromMM(0.3)
    bds.m_MinSilkTextHeight = FromMM(0.5); bds.m_MinSilkTextThickness = FromMM(0.08)
    for a in ('m_TentViasFront', 'm_TentViasBack'):
        if hasattr(bds, a): setattr(bds, a, True)
    try: bds.m_MinResolvedSpokes = 1
    except Exception as e: print('spokes setting skipped', e)
    try:
        nc = bds.GetNetClasses().GetDefaultNetclass()
        nc.SetClearance(FromMM(D.CLEARANCE)); nc.SetTrackWidth(FromMM(D.TRACK_W))
        nc.SetViaDiameter(FromMM(D.VIA_D)); nc.SetViaDrill(FromMM(D.VIA_DRILL))
    except Exception as e:
        print('netclass setup skipped:', e)

    # outline
    for k in range(len(D.OUTLINE)):
        a, c = D.OUTLINE[k], D.OUTLINE[(k + 1) % len(D.OUTLINE)]
        s = pcbnew.PCB_SHAPE(b); s.SetShape(pcbnew.SHAPE_T_SEGMENT); s.SetLayer(pcbnew.Edge_Cuts)
        s.SetStart(mm(*a)); s.SetEnd(mm(*c)); s.SetWidth(FromMM(0.1)); b.Add(s)

    # nets
    netinfo = {}
    for name in sorted(D.NETS):
        n = pcbnew.NETINFO_ITEM(b, name); b.Add(n); netinfo[name] = n

    # footprints
    fps = {}
    for ref, val, fpk, symk, pads in D.PARTS:
        lib, name = D.FP[fpk]
        path = PRETTY if lib == 'carrier20k' else os.path.join(STOCK, lib + '.pretty')
        fp = pcbnew.FootprintLoad(path, name)
        assert fp is not None, (lib, name)
        x, y, rot = D.PLACE[ref]
        fp.SetReference(ref); fp.SetValue(val)
        fp.SetPosition(mm(x, y)); fp.SetOrientationDegrees(rot)
        try:
            fp.SetPath(pcbnew.KIID_PATH('/' + D.part_uuid(ref)))
        except Exception as e:
            print('SetPath skipped for', ref, e)
        fp.Reference().SetTextSize(VECTOR2I(FromMM(0.8), FromMM(0.8))); fp.Reference().SetTextThickness(FromMM(0.12))
        for pad in fp.Pads():
            n = pads.get(pad.GetNumber())
            if n: pad.SetNet(netinfo[n])
        b.Add(fp); fps[ref] = fp
    # tidy the reference positions of the small parts (to the left of each 0805)
    for ref, fp in fps.items():
        if ref[0] in 'RC' and ref != 'C1':
            x, y, rot = D.PLACE[ref]
            fp.Reference().SetTextSize(VECTOR2I(FromMM(0.6), FromMM(0.6))); fp.Reference().SetTextThickness(FromMM(0.1))
            if (x > 50 or (y < 64 and 25 < x < 27)) and ref not in ('R26',):
                fp.Reference().SetVisible(False)                         # the two columns: 2.54 mm pitch, no room; the F.Fab reference stays
            elif ref == 'R26': fp.Reference().SetPosition(mm(x, y + 1.35))
            elif ref in ('C4', 'C5', 'C6'): fp.Reference().SetPosition(mm(x, y + 1.35))
            elif ref == 'C3': fp.Reference().SetPosition(mm(x + 2.4, y))
            elif ref in ('R24', 'R25', 'R27'): fp.Reference().SetPosition(mm(x, y - 1.35))
            else: fp.Reference().SetPosition(mm(x, y - 1.35))

    # silkscreen notes
    def text(s, x, y, size=1.0, layer=pcbnew.F_SilkS, angle=0):
        t = pcbnew.PCB_TEXT(b); t.SetText(s); t.SetPosition(mm(x, y)); t.SetLayer(layer)
        t.SetTextSize(VECTOR2I(FromMM(size), FromMM(size))); t.SetTextThickness(FromMM(0.15 * size)); t.SetTextAngleDegrees(angle); b.Add(t)
    text('KRONOS  OCB internal-slot carrier for the Tang Nano 20K  v1  2026-10', 118.0, 36.0, 1.0, angle=90)
    text('contacts 48 / 50 = +12 V / -12 V : cut these two header pins', 80.0, 11.0, 0.8)
    text('C1 lies flat, body to the left', 12.0, 60.5, 0.8)
    text('J2 slot spares', 105.5, 31.0, 0.8, angle=90); text('J3 20K spares', 103.5, 56.0, 0.8, angle=90)
    text('GND', 88.0, 62.0, 0.8); text('GND', 70.0, 64.0, 0.8)
    text('top row = even contacts (outer), bottom row = odd (inner), 1 at left', 76.0, 8.8, 0.8)

    print('placed', flush=True)
    # ------------------------------------------------------------ routing
    r = Router(b, D.OUTLINE, (D.J1_X0, D.J1_Y_ODD), D.CLEARANCE, D.EDGE_CLR, D.VIA_D, D.VIA_DRILL)
    netid = {name: k + 1 for k, name in enumerate(sorted(D.NETS))}
    padinfo = {}                           # net -> [(x, y, layers)]
    for ref, fp in fps.items():
        for pad in fp.Pads():
            p = pad.GetPosition(); x, y = ToMM(p.x), ToMM(p.y)
            sz = pad.GetSize()
            sx, sy = ToMM(sz.x), ToMM(sz.y)
            rad = sx / 2 if pad.GetShape() == pcbnew.PAD_SHAPE_CIRCLE else math.hypot(sx, sy) / 2
            att = pad.GetAttribute()
            if att in (pcbnew.PAD_ATTRIB_PTH, pcbnew.PAD_ATTRIB_NPTH): layers = (0, 1)
            else: layers = (0,) if pad.IsOnLayer(pcbnew.F_Cu) else (1,)
            name = pad.GetNetname()
            hole = ToMM(pad.GetDrillSize().x) if att in (pcbnew.PAD_ATTRIB_PTH, pcbnew.PAD_ATTRIB_NPTH) else 0.0
            r.block_pad(x, y, rad, netid.get(name, -1) if name else -1, layers, hole)
            if name: padinfo.setdefault(name, []).append((x, y, layers))
    def span(n):
        ps = padinfo.get(n, [])
        return sum(abs(a[0] - c[0]) + abs(a[1] - c[1]) for a, c in zip(ps, ps[1:])) if len(ps) > 1 else 0
    spares = sorted([n for n in D.NETS if n.startswith('SLOT') or n.startswith('K')], key=span)
    # the slot-side nets of the series resistors: shallow pads first, so the vertical lanes beside the
    # resistor columns end above the next net's turn-in and leave room for its via
    def depth(n):
        return max([p[1] for p in padinfo.get(n, []) if p[1] > 6.0] or [0])
    rest = sorted((n for n in D.NETS if n not in D.POWER_NETS and n != 'GND' and n not in spares), key=depth)
    order = list(D.POWER_NETS) + spares + rest + ['GND']
    if os.environ.get('ROUTE_ONLY'):
        order = os.environ['ROUTE_ONLY'].split(',')
    failed = []
    # escapes for the slot header's outer (even) row: half a column sideways on F.Cu, down between
    # the inner pads, a via, a short tail on B.Cu (the only way out of those pads)
    for contact, net in list(D.SLOT.items()) + [(c, 'SLOT%d' % c) for c in D.SPARE_SLOT]:
        if contact % 2: continue
        x, y = D.j1_pad_xy(contact)
        ye = D.J1_Y_ODD + 6 * 0.3175
        r.fixed_path(netid[net], [(x, y), (x + 1.27, y), (x + 1.27, ye)], 0, D.TRACK_W)
        r.fixed_via(netid[net], x + 1.27, ye)
        r.fixed_path(netid[net], [(x + 1.27, ye), (x + 1.27, ye + 3 * 0.3175)], 1, D.TRACK_W)
    # the ground spine first: the two slot ground contacts and the module's three ground pads
    gxy = [D.j1_pad_xy(41), D.j1_pad_xy(43)] + [(D.U1_X + D.u1_pad_local(n)[0], D.U1_Y + D.u1_pad_local(n)[1]) for n in ('GND_A', 'GND_B', 'GND_C')]
    spine = [p for p in padinfo['GND'] if any(abs(p[0] - q[0]) < 0.01 and abs(p[1] - q[1]) < 0.01 for q in gxy)]
    assert len(spine) == 5, spine
    ok, _ = r.route_net(netid['GND'], spine, D.TRACK_W, 'sig')
    if not ok: print('  !! ground spine incomplete')
    r.paths['GND_SPINE'] = r.paths.pop(netid['GND']); r.net_vias['GND_SPINE'] = r.net_vias.pop(netid['GND'])
    r.net_width['GND_SPINE'] = D.TRACK_W; r.stubs['GND_SPINE'] = r.stubs.pop(netid['GND'])
    r._soft_rebuild()
    # the spine's cells become hard obstacles under the real GND id, so GND itself may reuse them
    for path in r.paths['GND_SPINE']:
        for (L, i, j) in path:
            for w in ('sig', 'pwr'): r._hard_stamp_cell(r.hard[w][L], i, j, r._track_radii(D.TRACK_W / 2)[w], netid['GND'])
            r._hard_stamp_cell(r.viahard, i, j, r._track_radii(D.TRACK_W / 2)['via'], netid['GND'])
    for (i, j) in r.net_vias['GND_SPINE']:
        for L in (0, 1):
            for w in ('sig', 'pwr'): r._hard_stamp_cell(r.hard[w][L], i, j, r._via_radii()[w], netid['GND'])
        r._hard_stamp_cell(r.viahard, i, j, r._via_radii()['via'], netid['GND'])
    r.seeds.setdefault(netid['GND'], set()).update(c for path in r.paths['GND_SPINE'] for c in path)

    queue = [n for n in order if n != 'GND' and len(padinfo.get(n, [])) >= 2]
    rips = 0; MAX_RIPS = 600; attempts = {}
    while queue:
        n = queue.pop(0)
        attempts[n] = attempts.get(n, 0) + 1
        w = D.POWER_W if n in D.POWER_NETS else D.TRACK_W
        cls = 'pwr' if n in D.POWER_NETS else 'sig'
        ok, _ = r.route_net(netid[n], padinfo[n], w, cls)
        if ok: continue
        if rips >= MAX_RIPS or attempts[n] > 12:
            failed.append(n); continue
        ok, ripped = r.route_net(netid[n], padinfo[n], w, cls, rip=True)
        if not ok: failed.append(n); continue
        rips += len(ripped)
        names = {netid[m]: m for m in D.NETS}
        for m in ripped:
            r.rip(m)
            if names[m] not in queue: queue.append(names[m])
        if ripped: print('  rip-up: %s displaced %s' % (n, ' '.join(names[m] for m in ripped)))
    r._soft_rebuild()
    print('rip-ups: %d' % rips)
    # GND: stitching vias beside every SMD ground pad, so the back-side pour always reaches it
    gnd = netid['GND']; extra = []
    for (x, y, layers) in padinfo['GND']:
        if layers == (0,):
            c = r.free_via_cell(gnd, x, y, 2.5)
            if c is None: print('  !! no stitching via spot for a GND pad at (%.2f, %.2f)' % (x, y)); continue
            vx, vy = r.add_via(gnd, c[0], c[1])
            extra.append((gnd, 0, (x, y), (vx, vy), D.TRACK_W))
    ok, _ = r.route_net(gnd, padinfo['GND'], D.TRACK_W, 'sig')
    if not ok: print('  (GND left to the pours)')
    # a loose grid of ground stitching vias where there is room
    gnd = netid['GND']; nstitch = 0
    for gx in range(6, 118, 8):
        for gy in range(9, 72, 8):
            c = r.free_via_cell(gnd, gx, gy, 2.5)
            if c is not None: r.add_via(gnd, c[0], c[1]); nstitch += 1
    print('stitching vias:', nstitch)
    nm = {netid[n]: netinfo[n] for n in D.NETS}; nm['GND_SPINE'] = netinfo['GND']
    r.commit(nm, extra)
    print('routed', flush=True)

    # ------------------------------------------------------------ ground pours
    for layer in (pcbnew.F_Cu, pcbnew.B_Cu):
        z = pcbnew.ZONE(b); z.SetLayer(layer); z.SetNet(netinfo['GND'])
        ol = z.Outline(); ol.NewOutline()
        for x, y in D.OUTLINE: ol.Append(FromMM(x), FromMM(y))
        z.SetMinThickness(FromMM(0.25)); z.SetLocalClearance(FromMM(0.25))
        z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
        z.SetThermalReliefGap(FromMM(0.3)); z.SetThermalReliefSpokeWidth(FromMM(0.4))
        z.SetZoneName('GND_' + ('F' if layer == pcbnew.F_Cu else 'B'))
        b.Add(z)
    out = os.path.join(HERE, 'carrier20k.kicad_pcb')
    pcbnew.SaveBoard(out, b)
    print('saved unfilled', flush=True)
    b = pcbnew.LoadBoard(out)
    filler = pcbnew.ZONE_FILLER(b)
    filler.Fill(b.Zones())
    print('filled', flush=True)
    pcbnew.SaveBoard(out, b)
    print('wrote', out)
    if failed:
        print('UNROUTED:', failed); sys.exit(1)

if __name__ == '__main__':
    main()
