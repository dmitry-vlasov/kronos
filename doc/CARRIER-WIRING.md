# The 20K carrier in the OneChipBook's internal slot — wiring table

Hand-wiring reference for the perfboard carrier (the PCB design in
`hw/carrier20k/` uses the same pin plan). Sources: `doc/BUS.md` 5b (the bus,
proven 2026-10-24), `doc/GPU.md` 10 (video and audio, pin plan v2), the
OneChipBook pinout (`vm/vhdl/onechipbook_kronos/doc/ONECHIPBOOK_PINOUT.md`).

**How to read the slot columns.** The card's 2x25 header: column k carries
contacts 2k-1 and 2k. The row of holes toward the middle of the board is the
**inner** row = the **odd** contacts (contact 1 is there); the row at the
board's edge is the **outer** row = the **even** contacts. Column 1 is at
the end nearest contact 1. The 20K pad numbers are the ones printed on the
module.

## 1. Video return path and console (the 12 new digital lines)

| signal | slot contact | row / column | Cyclone pin | 20K pad | in series | direction |
|---|---|---|---|---|---|---|
| CON_TX | 7 | inner / 4 | 128 | **25** | wire | host -> card |
| PCLK | 8 | outer / 4 | 131 (DPCLK5) | **49** | 33 R or wire | card -> host |
| VD0 | 9 | inner / 5 | 132 | **15** | 33 R or wire | card -> host |
| VD1 | 10 | outer / 5 | 133 | **16** | 33 R or wire | card -> host |
| VD2 | 11 | inner / 6 | 134 | **17** | 33 R or wire | card -> host |
| VD3 | 12 | outer / 6 | 135 | **18** | 33 R or wire | card -> host |
| VD4 | 13 | inner / 7 | 136 | **19** | 33 R or wire | card -> host |
| VD5 | 14 | outer / 7 | 137 | **20** | 33 R or wire | card -> host |
| VD6 | 16 | outer / 8 | 138 | **26** | 33 R or wire | card -> host |
| VD7 | 17 | inner / 9 | 139 | **79** | 33 R or wire | card -> host |
| HS | 18 | outer / 9 | 140 | **54** | 33 R or wire | card -> host |
| VS | 19 | inner / 10 | 141 | **55** | 33 R or wire | card -> host |

- The series resistors are optional: every slot line already has the
  motherboard's 100 R. Fit 33 R on the eleven card-driven lines if at hand,
  otherwise a wire. CON_TX is an input to the 20K and gets none.
- **Contact 15 (RST#, already wired to pad 86) is column 8's inner contact,
  right under VD6's contact 16.** Do not disturb it.
- Pads 15-20 are the module's LEDs (they flicker with pixel data; harmless),
  26 is LCD_VS, 25 LCD_HS, 79 the WS2812 data pin. All are plain header pins.
  (CON_TX 25 / VD6 26 follow the wires as soldered on 2026-11-22; the plan had
  them the other way round, the pads are equivalent.)
- Pads 54, 55 and 56 are the package's SSPI pins: a 20K bitstream that uses
  them needs `set_option -use_sspi_as_gpio 1` (the probe's build has it).

## 2. Audio (one analog connection)

**NOT BUILT — the fallback only.** Since 2026-11-30 the card's sound travels
inside the video stream to the laptop's own 6-bit DACs (GPU.md 8); nothing in
the shipped bitstream drives pad 56. Build this chain only if sound must work
without the video link.

**What comes out of pad 56.** Not an analog voltage: a 1-bit pulse stream
(first-order sigma-delta, GPU.md 8) switching between 0 and 3.3 V at tens of
MHz. The *average* of that stream is the sound; the switching itself is noise
far above hearing. The parts between pad 56 and contact 49 do three things, in
this order:

1. **Smooth it** (two RC low-pass stages, cut-off about 16 kHz each):
   1 k in series, 10 nF to ground, again 1 k in series, 10 nF to ground.
   After them a clean audio waveform remains, riding on about +1.65 V DC
   (half of 3.3 V, the stream's average with no sound).
2. **Remove the DC** (1 uF in series): the amplifier input on the motherboard
   must see only the audio swing, not +1.65 V.
3. **Make it quieter** (10 k in series, 2k2 to ground): the swing after the
   filter is up to 3.3 V peak to peak, far more than a line input wants. The
   divider leaves about a fifth of it (0.6 V peak to peak). Contact 49 joins
   the motherboard's SOUND_L path, i.e. the built-in amplifier, speakers and
   volume knob (ONECHIPBOOK_PINOUT.md).

```
 20K pad 56 ---[ 1k ]---+---[ 1k ]---+---||---[ 10k ]---+--- slot contact 49 (Audio-L)
                        |            |   1u             |
                      [10n]        [10n]              [2k2]
                        |            |                  |
                       GND          GND                GND
```

GND = the carrier's ground (slot contacts 41/43, the module's GND pads), any
point of it. Seven parts: 1 k x2, 10 k, 2k2, 10 nF x2, 1 uF. Any resistor
type; the 10 nF ceramic; the 1 uF ceramic or film, or an electrolytic with
its + toward the 20K side (that side sits at +1.65 V, the slot side near 0 V).
Nothing is critical: 0.82-1.5 k and 4.7-22 nF do the same job; 2k2 sets the
loudness (bigger = louder; 4k7 doubles it), to be chosen by ear with the
volume knob low (GPU.md step 2e, once a bitstream makes sound). Short of
parts, one RC stage + 1 uF + the divider also works, with more hiss.

On the perfboard: a chain of six parts in a row between pad 56 and contact
49, with three short wires to ground (after the first 1 k, after the second
1 k, and at contact 49). Keep the chain away from the video wires if you
can; it is a high-impedance analog line.

**PA_EN (pad 51)** has nothing to do with this chain: it is the enable of the
module's own on-board speaker amplifier. The video bitstream holds it low
(amplifier off); a 10 k from pad 51 to ground only keeps that amplifier quiet
while the FPGA is unconfigured. No wire to the slot.

## 3. The bus (already wired, for reference)

| signal | slot contact | row / column | Cyclone pin | 20K pad | note |
|---|---|---|---|---|---|
| BCLK | 42 | outer / 21 | 144 (PLL2_OUTp) | **77** | host -> card |
| BD0 | 26 | outer / 13 | 162 | **73** | bidirectional |
| BD1 | 27 | inner / 14 | 163 | **72** | bidirectional |
| BD2 | 28 | outer / 14 | 164 | **71** | bidirectional |
| BD3 | 29 | inner / 15 | 165 | **27** | bidirectional |
| BD4 | 30 | outer / 15 | 166 | **28** | bidirectional |
| BD5 | 31 | inner / 16 | 167 | **29** | bidirectional |
| BD6 | 32 | outer / 16 | 168 | **30** | bidirectional |
| BD7 | 33 | inner / 17 | 169 | **31** | bidirectional |
| RDY# | 38 | outer / 19 | 176 | **74** | |
| VLD# | 37 | inner / 19 | 175 | **48** | moved here 2026-10-24 (contact 39 / pad 75 are unused) |
| FRAME# | 40 | outer / 20 | 178 | **76** | |
| REQ1# | 1 | inner / 1 | 122 | **41** | |
| GNT1# | 2 | outer / 1 | 123 | **42** | host -> card |
| RST# | 15 | inner / 8 | 153 | **86** | host -> card, optional |

## 4. Power and ground (already wired)

| slot contact | row / column | to |
|---|---|---|
| 41 and 43 (GND) | inner / 21 and inner / 22 | two of the module's GND pads, short, both |
| 45 and 47 (+5 V) | inner / 23 and inner / 24 | joined -> PTC 0.5 A -> 1N5822 (band toward the module) -> the module's 5V pad; 100 uF from that pad to GND, lying flat |
| 48 (+12 V) and 50 (-12 V) | outer / 24 and outer / 25 | **nothing: these two header pins are cut** |

## 5. Still free after all of this

Slot contacts 20, 22, 23, 24, 25, 34, 35, 36, 39, 44, 46 (free). Reserved by
the host's bus logic, unwired: 3 (REQ2#), 5 (GNT2#), 6 (REQ3#) and, since
2026-11-22, 21 (GNT3#, which had sat on contact 7 before CON_TX took it).
Contact 4 is slot-dependent (FPGA 121 internal / 125 external).
20K pads 75, 80, 85, 52, 53.

## 6. Checks

**Result 2026-11-22 (first walk after the video wires went in):** the 15 bus
lines exact; 9 of 12 video lines exact; contact 7 landed on pad 25 and
contact 16 on pad 26 (swapped — adopted into the plan, see section 1); contact
17 (VD7) reached no IO pad at all (pads 75 80 85 52 53 56 51 watched too):
open, or on a power pad, or on a wrong contact. **After the VD7 rework, the
same evening: all 28 lines exactly as planned (bus 15/15, video 12/12), one
clean report per step over several cycles.** The carrier's digital wiring is
verified; the analog audio chain was never needed (GPU.md 8).

**Probe pair, same night:** the full 1024x768 raster crosses the wires at
64.8 MHz; the sampling eye is about 3.5 ns wide (crosstalk between the loose
data wires), clean at a 202.5-degree pixel-clock phase (GPU.md 3 has the
sweep; the Kronos bitstream runs PCLK at 315° since 2026-11-30, for the
sound's framing, GPU.md 8). Expected console line with the current probes:
`VP l=0540 f=0326 n=... e=00000000 00000000 00000000 0000000x`, the last
band gaining a count every 25 s or so.


1. Power off, ground wired, signals wired: the walking-zero self-test of
   `vm/vhdl/kbus/boards/walk/` (since 2026-11-22 it covers all 28 lines:
   `./build_walk.sh`, then `walk_20k.fs` into the module over its USB-C with
   `openFPGALoader -b tangnano20k`, `walk_ocb.pof` into the host's EPCS with
   the Blaster, Blaster off, power-cycle). The host steps through its 28 pins
   every quarter second and says so on the console (57600); the module reports
   on its own UART (115200) which pad went low. Expected sequence:
   `77 73 72 71 27 28 29 30 31 48 74 none 76 41 42 none` for the bus, then
   `25 49 15 16 17 18 19 20 26 79 54 55` for the video lines, then `none`
   for a second. An open shows as `none` where a pad should be, a swap as two
   pads in the wrong order, a short as two pads on one line. Afterwards flash
   the Kronos bitstream back.
2. The probe pair of `vm/vhdl/gpu/probe/` (`build_probe.sh`: `vid_probe_20k`
   on the module over USB, `vid_probe_ocb` on the host). The console
   (DB9 #1, 57600) must print `VP l=0540 f=0326 n=... e=00000000 00000000
   00000000 00000000`: 1344 x 806 raster, zero mismatches in all four bands.
3. Sound: on the host `snd beep` (its own tone) and `snd watch` (48,360
   samples a second, 0 rejected) — GPU.md 8.
