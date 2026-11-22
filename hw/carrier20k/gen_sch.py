#!/usr/bin/env python3
"""Build carrier20k.kicad_sch (+ the project file and library tables) from design.py.

A label schematic: every part is placed on a grid, every pin gets a short wire
and a global label carrying the net name.  Stock symbols are copied from KiCad's
libraries into lib_symbols; the Tang Nano 20K symbol is generated here and also
written to carrier20k.kicad_sym.
"""
import os, re, copy, uuid, json
import design as D

HERE = os.path.dirname(os.path.abspath(__file__))
SYMDIR = '/usr/share/kicad/symbols'

# ------------------------------------------------------------------ s-expressions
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
def ser(e, ind=0):
    if not isinstance(e, list): return e
    if all(not isinstance(x, list) for x in e): return '(' + ' '.join(e) + ')'
    s = '(' + e[0]
    for x in e[1:]:
        if isinstance(x, list): s += '\n' + '\t' * (ind + 1) + ser(x, ind + 1)
        else: s += ' '+x
    return s + '\n' + '\t' * ind + ')'
def q(s): return '"%s"' % s
def U(): return q(str(uuid.uuid4()))
def f(v): return ('%.4f' % v).rstrip('0').rstrip('.') if abs(v - round(v)) > 1e-9 else str(int(round(v)))

_libs = {}
def libsym(libname, name):
    if libname not in _libs:
        tree, _ = parse(tok(open(os.path.join(SYMDIR, libname + '.kicad_sym')).read()))
        _libs[libname] = {e[1].strip('"'): e for e in tree[0] if isinstance(e, list) and e[0] == 'symbol'}
    syms = _libs[libname]
    if name not in syms:
        raise SystemExit('symbol %s not in %s (have e.g. %s)' % (name, libname, [k for k in syms if name.split('_')[0] in k][:8]))
    s = copy.deepcopy(syms[name])
    ext = [x for x in s if isinstance(x, list) and x[0] == 'extends']
    assert not ext, 'extends not handled: %s' % name
    s[1] = q(libname + ':' + name)
    return s

def pins_of(sym):
    """[(number, x, y, angle)] in symbol coordinates (y up)."""
    out = []
    for u in sym:
        if isinstance(u, list) and u[0] == 'symbol':
            for p in u:
                if isinstance(p, list) and p[0] == 'pin':
                    at = [x for x in p if isinstance(x, list) and x[0] == 'at'][0]
                    num = [x for x in p if isinstance(x, list) and x[0] == 'number'][0][1].strip('"')
                    out.append((num, float(at[1]), float(at[2]), float(at[3])))
    return out

# ------------------------------------------------------------------ the Tang Nano 20K symbol
def tn20k_symbol():
    name = 'TangNano20K'
    def prop(k, v, x, y, hide=False, just=None):
        eff = ['effects', ['font', ['size', '1.27', '1.27']]]
        if just: eff.append(['justify', just])
        if hide: eff.append(['hide', 'yes'])
        return ['property', q(k), q(v), ['at', f(x), f(y), '0'], eff]
    s = ['symbol', q(name), ['pin_names', ['offset', '1.016']], ['exclude_from_sim', 'no'], ['in_bom', 'yes'], ['on_board', 'yes'],
         prop('Reference', 'U', -12.7, 29.21, just='left'), prop('Value', name, 0, -29.21),
         prop('Footprint', 'carrier20k:TangNano20K', 0, 0, True), prop('Datasheet', 'https://wiki.sipeed.com/hardware/en/tang/tang-nano-20k/nano-20k.html', 0, 0, True),
         prop('Description', 'Sipeed Tang Nano 20K FPGA module (GW2AR-18), pins named by the module pin numbers', 0, 0, True)]
    body = ['symbol', q(name + '_0_1'),
            ['rectangle', ['start', '-12.7', '26.67'], ['end', '12.7', '-26.67'], ['stroke', ['width', '0.254'], ['type', 'default']], ['fill', ['type', 'background']]],
            ['text', q('USB-C end'), ['at', '0', '25.4', '0'], ['effects', ['font', ['size', '1', '1']]]]]
    pins = ['symbol', q(name + '_1_1')]
    def ptype(n):
        if n in ('5V',) or n.startswith('GND'): return 'power_in'
        if n == '3V3_A': return 'power_out'
        if n == '3V3_B': return 'passive'
        return 'bidirectional'
    for k, n in enumerate(D.U1_ROW_L):      # left side of the symbol
        y = 24.13 - 2.54 * k
        pins.append(['pin', ptype(n), 'line', ['at', '-15.24', f(y), '0'], ['length', '2.54'],
                     ['name', q(D.U1_FUNC[n]), ['effects', ['font', ['size', '1.27', '1.27']]]],
                     ['number', q(n), ['effects', ['font', ['size', '1.27', '1.27']]]]])
    for k, n in enumerate(D.U1_ROW_R):      # right side
        y = 24.13 - 2.54 * k
        pins.append(['pin', ptype(n), 'line', ['at', '15.24', f(y), '180'], ['length', '2.54'],
                     ['name', q(D.U1_FUNC[n]), ['effects', ['font', ['size', '1.27', '1.27']]]],
                     ['number', q(n), ['effects', ['font', ['size', '1.27', '1.27']]]]])
    s.append(body); s.append(pins)
    return s

# ------------------------------------------------------------------ the sheet
def main():
    root = D.ROOT_UUID
    lib_symbols = {}
    items = []
    custom = tn20k_symbol()
    open(os.path.join(HERE, 'carrier20k.kicad_sym'), 'w').write(
        ser(['kicad_symbol_lib', ['version', '20241209'], ['generator', q('carrier20k')], ['generator_version', q('9.0')], custom]) + '\n')

    def get_sym(key):
        lib, name = D.SYM[key].split(':')
        if D.SYM[key] not in lib_symbols:
            if lib == 'carrier20k':
                s = copy.deepcopy(custom); s[1] = q(D.SYM[key])
            else:
                s = libsym(lib, name)
            lib_symbols[D.SYM[key]] = s
        return lib_symbols[D.SYM[key]]

    def wire(x1, y1, x2, y2):
        return ['wire', ['pts', ['xy', f(x1), f(y1)], ['xy', f(x2), f(y2)]], ['stroke', ['width', '0'], ['type', 'default']], ['uuid', U()]]
    def glabel(name, x, y, ang):
        just = 'left' if ang in (0, 90) else 'right'
        return ['global_label', q(name), ['shape', 'bidirectional'], ['at', f(x), f(y), str(ang)], ['fields_autoplaced', 'yes'],
                ['effects', ['font', ['size', '1.27', '1.27']], ['justify', just]], ['uuid', U()],
                ['property', q('Intersheetrefs'), q('${INTERSHEET_REFS}'), ['at', f(x), f(y), '0'],
                 ['effects', ['font', ['size', '1.27', '1.27']], ['hide', 'yes']]]]
    def prop(k, v, x, y, hide=False):
        eff = ['effects', ['font', ['size', '1.27', '1.27']]]
        if hide: eff.append(['hide', 'yes'])
        return ['property', q(k), q(v), ['at', f(x), f(y), '0'], eff]

    def place(ref, val, symkey, fpkey, X, Y, padnets, nc=()):
        sym = get_sym(symkey)
        pins = pins_of(sym)
        lib, fpname = D.FP[fpkey]
        inst = ['symbol', ['lib_id', q(D.SYM[symkey])], ['at', f(X), f(Y), '0'], ['unit', '1'], ['exclude_from_sim', 'no'],
                ['in_bom', 'yes' if ref[0] != 'H' else 'no'], ['on_board', 'yes'], ['dnp', 'no'], ['uuid', q(D.part_uuid(ref))],
                prop('Reference', ref, X + 2.54, Y - 1.27), prop('Value', val, X + 2.54, Y + 1.27),
                prop('Footprint', lib + ':' + fpname, X, Y, True), prop('Datasheet', '', X, Y, True), prop('Description', '', X, Y, True)]
        for n, px, py, pa in pins: inst.append(['pin', q(n), ['uuid', U()]])
        inst.append(['instances', ['project', q('carrier20k'), ['path', q('/' + root), ['reference', q(ref)], ['unit', '1']]]])
        items.append(inst)
        for n, px, py, pa in pins:
            cx, cy = X + px, Y - py
            assert abs(cx / 1.27 - round(cx / 1.27)) < 1e-6 and abs(cy / 1.27 - round(cy / 1.27)) < 1e-6, (ref, n, cx, cy)
            dx, dy = {0: (-1, 0), 180: (1, 0), 90: (0, 1), 270: (0, -1)}[int(pa)]
            if n in nc:
                items.append(['no_connect', ['at', f(cx), f(cy)], ['uuid', U()]]); continue
            net = padnets.get(n)
            if net is None:
                raise SystemExit('%s pin %s has no net' % (ref, n))
            ex, ey = cx + 2.54 * dx, cy + 2.54 * dy
            items.append(wire(cx, cy, ex, ey))
            ang = {(-1, 0): 180, (1, 0): 0, (0, 1): 270, (0, -1): 90}[(dx, dy)]
            items.append(glabel(net, ex, ey, ang))

    parts = {p[0]: p for p in D.PARTS}
    # the two big parts
    place('J1', *parts['J1'][1:2], 'J2x25', 'SLOT', 40.64, 63.5, parts['J1'][4], nc=D.NC_PADS['J1'])
    place('U1', *parts['U1'][1:2], 'TN20K', 'TN20K', 114.3, 63.5, parts['U1'][4])
    # everything else on a grid
    small = [p for p in D.PARTS if p[0] not in ('J1', 'U1')]
    x0, y0, dx, dy, cols = 165.1, 25.4, 38.1, 27.94, 9
    for k, (ref, val, fpk, symk, pads) in enumerate(small):
        X = x0 + dx * (k % cols); Y = y0 + dy * (k // cols)
        place(ref, val, symk, fpk, X, Y, pads, nc=D.NC_PADS.get(ref, ()))
    # power flags
    sym = get_sym('PWR')
    for k, net in enumerate(D.PWR_FLAGS):
        X, Y = 165.1 + 38.1 * k, 25.4 + 27.94 * ((len(small) + cols - 1) // cols) + 12.7
        ref = '#FLG%02d' % (k + 1)
        inst = ['symbol', ['lib_id', q(D.SYM['PWR'])], ['at', f(X), f(Y), '0'], ['unit', '1'], ['exclude_from_sim', 'no'],
                ['in_bom', 'yes'], ['on_board', 'yes'], ['dnp', 'no'], ['uuid', q(D.part_uuid(ref))],
                prop('Reference', ref, X, Y - 5, True), prop('Value', 'PWR_FLAG', X, Y - 3.81),
                prop('Footprint', '', X, Y, True), prop('Datasheet', '', X, Y, True), prop('Description', '', X, Y, True),
                ['pin', q('1'), ['uuid', U()]],
                ['instances', ['project', q('carrier20k'), ['path', q('/' + root), ['reference', q(ref)], ['unit', '1']]]]]
        items.append(inst)
        items.append(wire(X, Y, X, Y + 2.54)); items.append(glabel(net, X, Y + 2.54, 270))
    # title text
    items.append(['text', q('Kronos: OneChipBook internal-slot carrier for the Tang Nano 20K (bus + video return path + audio), v1 2026-10. Generated by gen_sch.py from design.py.'),
                  ['exclude_from_sim', 'no'], ['at', '25.4', '15.24', '0'], ['effects', ['font', ['size', '2', '2']], ['justify', 'left']], ['uuid', U()]])

    sch = ['kicad_sch', ['version', '20250114'], ['generator', q('eeschema')], ['generator_version', q('9.0')], ['uuid', q(root)],
           ['paper', q('A2')], ['lib_symbols'] + list(lib_symbols.values())] + items + [['sheet_instances', ['path', q('/'), ['page', q('1')]]]]
    open(os.path.join(HERE, 'carrier20k.kicad_sch'), 'w').write(ser(sch) + '\n')
    pro = {"board": {"design_settings": {"defaults": {}, "rules": {}}, "layer_presets": [], "viewports": []},
           "libraries": {"pinned_footprint_libs": [], "pinned_symbol_libs": []},
           "meta": {"filename": "carrier20k.kicad_pro", "version": 1},
           "net_settings": {"classes": [{"name": "Default", "clearance": D.CLEARANCE, "track_width": D.TRACK_W,
                                         "via_diameter": D.VIA_D, "via_drill": D.VIA_DRILL, "bus_width": 12, "wire_width": 6,
                                         "line_style": 0, "microvia_diameter": 0.3, "microvia_drill": 0.1, "diff_pair_gap": 0.25,
                                         "diff_pair_via_gap": 0.25, "diff_pair_width": 0.2, "pcb_color": "rgba(0, 0, 0, 0.000)",
                                         "schematic_color": "rgba(0, 0, 0, 0.000)"}], "meta": {"version": 3}},
           "pcbnew": {"page_layout_descr_file": ""}, "schematic": {"legacy_lib_dir": "", "legacy_lib_list": []},
           "sheets": [[root, "Root"]], "text_variables": {}}
    open(os.path.join(HERE, 'carrier20k.kicad_pro'), 'w').write(json.dumps(pro, indent=2) + '\n')
    open(os.path.join(HERE, 'fp-lib-table'), 'w').write(
        '(fp_lib_table\n  (version 7)\n  (lib (name "carrier20k")(type "KiCad")(uri "${KIPRJMOD}/carrier20k.pretty")(options "")(descr "carrier footprints"))\n)\n')
    open(os.path.join(HERE, 'sym-lib-table'), 'w').write(
        '(sym_lib_table\n  (version 7)\n  (lib (name "carrier20k")(type "KiCad")(uri "${KIPRJMOD}/carrier20k.kicad_sym")(options "")(descr "carrier symbols"))\n)\n')
    print('wrote carrier20k.kicad_sch (%d items, %d symbols)' % (len(items), len(lib_symbols)))

if __name__ == '__main__':
    main()
