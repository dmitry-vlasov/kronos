# OneChipBook internal-slot carrier for the Tang Nano 20K (`carrier20k`)

A 2-layer PCB that replaces the hand-wired perfboard carrier of the 20K in the
OneChipBook's internal expansion bay. It carries the interprocessor bus
(BUS.md 5b), the GPU's video return path and the audio line (GPU.md 10), the
slot power chain, and spare headers. **Status 2026-10-26: v1 designed and
checked (ERC 0, DRC 0 errors, schematic = board net for net), NOT yet ordered
and NOT yet proven on hardware.** The paper check below comes first.
*2026-11-22: the PCB will not be ordered (user); the wires went in by hand on
the perfboard with this pin plan, and the model follows the wires as measured
(CON_TX pad 25, VD6 pad 26). After that rebuild KiCad reports one ratsnest line
between the two ground pours (DRC: 0 violations, 1 unconnected) that the
clean-up pass does not localize — open it in KiCad before any order.*

Everything is generated from one data model, so the schematic and the board
cannot disagree:

| file | what |
|---|---|
| `design.py` | **the single source of truth**: outline, header, module, every part, position and net |
| `gen_sch.py` | writes `carrier20k.kicad_sch` (+ project file, library tables, `carrier20k.kicad_sym`) |
| `gen_pcb.py` | writes `carrier20k.pretty/` (slot header, module) and `carrier20k.kicad_pcb`: placement, routing, pours |
| `router.py` | the grid router (0.3175 mm grid, 2 layers, rip-up and reroute) used by `gen_pcb.py` |
| `check_nets.py` | compares KiCad's netlist of the schematic with the board's pad nets |
| `fix_vias.py` | drops ground stitching vias KiCad's DRC reports as dangling |
| `build.sh` | runs all of it: generate, ERC, netlist check, DRC, Gerbers/drill, 1:1 PDFs, renders, BOM |

`./build.sh` needs KiCad 9 (`kicad-cli`, and `/usr/bin/python3` with its
`pcbnew` module). Outputs land in `out/` (git-ignored): `carrier20k-gerber.zip`
(JLCPCB-style Gerber + Excellon), `carrier20k-top-1to1.pdf` and
`carrier20k-bottom-mirror-1to1.pdf` (paper check), `carrier20k-schematic.pdf`,
`bom.csv`, `render-top.png` / `render-bottom.png`. The generated KiCad files
are committed too, so the project opens in KiCad without running anything;
"Update PCB from Schematic" should report no change (footprints are linked to
the symbols by path).

## The numbers

Card outline from the OneChipBook-12 Technical Reference Rev1.01 p.12:
120.40 x 74.00 mm; the lower 8.00 mm are two tabs (x 0..27.80 and
107.00..115.00) with a 79.20 mm notch between them, the notch facing the
case's I/O window; four 2.7 mm holes (M2.5) at x 4.70 / 111.00, y 11.50 /
70.00 (from the top-left corner, y down). Slot header J1: 2 x 25 right-angle
male on the top edge, column 1 at x 8.07, outer row (even contacts) 1.92 mm
from the edge, inner row (odd, contact 1) 4.46 mm (the TR's "pins reach 4.78
mm in", and the proven perfboard: even row outer, pin 1 toward the middle).
Module U1: 54.04 x 22.55 mm, 2 x 20 holes, 2.54 mm pitch, rows 20.32 mm apart
(Sipeed drawing v3921), the first hole 2.891 mm from each end; mounted with
its USB-C end 0.55 mm inside the notch edge so the plug comes in through the
window (the user widens the window if needed); the module is turned 180 deg
from Sipeed's pin diagram, pad names are the printed pin numbers.

## What is on it

| ref | part | role |
|---|---|---|
| J1 | 2x25 right-angle header | the slot; **cut pins 48 and 50 (+/-12 V)** |
| U1 | Tang Nano 20K | on 2.54 mm pin headers (2.5 mm standoff), HDMI connector removed |
| R1-R12 | 47 R 0805 | series on the bus lines the 20K drives (BD0-7, RDY#, VLD#, FRAME#, REQ1#); 0 R is the fallback |
| R13-R23 | 33 R 0805 | series on the video lines (PCLK, HS, VS, VD0-7); 0 R is the fallback |
| R24-R27 | 10 k 0805 | pull-ups to the module's 3V3 on FRAME#, VLD#, RDY#, REQ1# |
| R28 | 10 k 0805 | PA_EN (pad 51) pull-down: amplifier muted while unconfigured |
| R29, C4, R30, C5, C6, R31, R32 | 1k/10n, 1k/10n, 1u, 10k, 2k2 | audio: two RC poles, DC block, attenuator from pad 56 to contact 49 (values provisional) — never built: since 2026-11-30 the sound rides the video stream (GPU.md 8); fit only as the fallback |
| F1, D1, C1, C2, C3 | PTC 0.5 A, 1N5822, 100 u, 10 u, 100 n | slot +5 V (45/47) -> PTC -> Schottky -> the module's 5V pad; **C1 lies flat** |
| J2 | 2x10 header (optional) | the 16 unused slot contacts + GND |
| J3 | 1x6 header (optional) | the 20K's spare pads 75 80 85 53 52 + GND |
| TP1, TP2 | test points | GND for the logic analyser |
| H1-H4 | 2.7 mm holes | M2.5 |

Signal map: `design.py` (`SLOT`, `U1_NET`, `SERIES`) is the reference; it
reproduces BUS.md 5b for the bus and GPU.md 10 for video, with **VD0..VD7 on
the module's header pins 15 16 17 18 19 20 26 79** (the LED pins, LCD_VS and the
WS2812 data pin; CON_TX on 25 = LCD_HS): the HDMI pads 33-40 of the earlier plan cannot be reached
from a PCB under the module. Every series resistor sits level with the module
pad it serves; pad 1 faces the module.

Design rules: 0.3 mm tracks (0.8 mm for +5 V), 0.2 mm clearance, 0.8/0.4 mm
vias, 0.3 mm to the board edge, ground pours on both layers with thermal
reliefs and stitching vias. Both pours exist, the slot's two ground contacts
and the module's three ground pads are also wired by a ground spine.

## Before ordering (the checks only the physical machine can give)

1. **Paper check.** Print `out/carrier20k-top-1to1.pdf` at 100 % (no "fit to
   page"), lay the perfboard carrier on it: the header holes, the four
   mounting holes, the notch and the outline must coincide. This is the proof
   of the 1.92/4.46 mm header rows and of the hole positions; the numbers in
   `design.py` (`J1_Y_ODD`, `J1_Y_EVEN`, `HOLES`) are the ones to correct.
2. **The window.** With the paper in the bay, see where the module's USB-C
   end (y = 65.45) sits relative to the I/O window; move `U1_X` if the plug
   needs to shift sideways.
3. **Height.** Nothing on the board stands taller than the module (C1 lies
   flat, D1 is horizontal, the PTC disc lies down); the keyboard is < 1 cm
   above the bay.

Then order 2-layer, 1.6 mm, HASL or ENIG, from `out/carrier20k-gerber.zip`.

## Assembly order

As for the perfboard (BUS.md 5b): the header first (**pins 48 and 50 cut off**),
then the module on pin headers, the series resistors (47 R / 33 R, or 0 R),
pull-ups and the audio network, with the +5 V chain **last**. The beacon
self-test (`vm/vhdl/kbus/boards/wirecheck/`) and the walking-zero test
(`vm/vhdl/kbus/boards/walk/`, all 28 lines) with the module on USB power
before the first slot power-up; then the probe pair of
`vm/vhdl/gpu/probe/` for the video lines.

## Changing the design

Edit `design.py` (positions, nets, values), run `./build.sh`, read its three
verdicts (ERC, net comparison, DRC). The router prints an ASCII map around any
pad it cannot reach. Hand edits in KiCad are possible but are overwritten by
the next `build.sh`; to keep them, stop regenerating the board and edit
KiCad's files directly.
