#!/bin/bash
# Regenerate the carrier project from design.py and check it:
#   schematic -> ERC + netlist; board -> DRC; the two compared pad by pad;
#   then Gerbers/drill for the fab, a 1:1 PDF for the paper check, renders.
set -e
cd "$(dirname "$0")"
PY=/usr/bin/python3                      # the python that has KiCad's pcbnew
mkdir -p out
$PY gen_sch.py
$PY gen_pcb.py
echo "== ERC"
kicad-cli sch erc --severity-all --format json -o out/erc.json carrier20k.kicad_sch >/dev/null
$PY - <<'PY'
import json; d=json.load(open('out/erc.json')); v=[x for s in d['sheets'] for x in s['violations']]
from collections import Counter
print('ERC:', len(v), 'items', dict(Counter((x['severity'],x['type']) for x in v)))
for x in v:
    if x['severity']=='error': print('  ERROR', x['description'], [i.get('description') for i in x.get('items',[])])
PY
echo "== netlist vs board"
kicad-cli sch export netlist --format kicadsexpr -o out/carrier20k.net carrier20k.kicad_sch >/dev/null
$PY check_nets.py
echo "== DRC"
kicad-cli pcb drc --severity-all --format json -o out/drc.json carrier20k.kicad_pcb >/dev/null
$PY fix_vias.py
kicad-cli pcb drc --severity-all --format json -o out/drc.json carrier20k.kicad_pcb >/dev/null
$PY - <<'PY'
import json; d=json.load(open('out/drc.json'))
from collections import Counter
v=d['violations']; u=d['unconnected_items']
print('DRC: %d violations, %d unconnected, %d schematic parity' % (len(v), len(u), len(d.get('schematic_parity',[]))))
for k,n in Counter((x['severity'],x['type']) for x in v).items(): print('  ', k, n)
for x in v[:12]: print('   -', x['severity'], x['description'], [i.get('description') for i in x.get('items',[])][:2])
for x in u[:12]: print('   - unconnected', x['description'], [i.get('description') for i in x.get('items',[])][:2])
PY
echo "== exports"
rm -rf out/gerber && mkdir -p out/gerber
kicad-cli pcb export gerbers --layers "F.Cu,B.Cu,F.Paste,B.Paste,F.SilkS,B.SilkS,F.Mask,B.Mask,Edge.Cuts" --subtract-soldermask --no-protel-ext -o out/gerber/ carrier20k.kicad_pcb >/dev/null
kicad-cli pcb export drill --format excellon --excellon-separate-th --generate-map --map-format gerberx2 -o out/gerber/ carrier20k.kicad_pcb >/dev/null
(cd out/gerber && rm -f ../carrier20k-gerber.zip && zip -q ../carrier20k-gerber.zip *)
kicad-cli pcb export pdf --layers "Edge.Cuts,F.Cu,F.SilkS,F.Fab" --include-border-title -o out/carrier20k-top-1to1.pdf carrier20k.kicad_pcb >/dev/null
kicad-cli pcb export pdf --layers "Edge.Cuts,B.Cu,F.Fab" --mirror -o out/carrier20k-bottom-mirror-1to1.pdf carrier20k.kicad_pcb >/dev/null
kicad-cli pcb render --side top --quality basic --width 1800 --height 1200 -o out/render-top.png carrier20k.kicad_pcb >/dev/null 2>&1 || echo "(render top failed)"
kicad-cli pcb render --side bottom --quality basic --width 1800 --height 1200 -o out/render-bottom.png carrier20k.kicad_pcb >/dev/null 2>&1 || echo "(render bottom failed)"
kicad-cli pcb export svg --layers "Edge.Cuts,F.Cu,F.SilkS" --page-size-mode 2 --exclude-drawing-sheet -o out/top.svg carrier20k.kicad_pcb >/dev/null 2>&1 || true
kicad-cli pcb export svg --layers "Edge.Cuts,B.Cu,F.SilkS" --page-size-mode 2 --exclude-drawing-sheet -o out/bottom.svg carrier20k.kicad_pcb >/dev/null 2>&1 || true
kicad-cli sch export pdf -o out/carrier20k-schematic.pdf carrier20k.kicad_sch >/dev/null
kicad-cli sch export bom --fields "Reference,Value,Footprint,${QUANTITY}" --group-by Value,Footprint -o out/bom.csv carrier20k.kicad_sch >/dev/null 2>&1 || true
ls -la out | head -30
