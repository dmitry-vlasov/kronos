# Tang Nano 9K Video/Audio Expansion Card for the Kronos OneChipBook

Target: DOOM on the Excelsior workstation. The card is a **write-only pixel and
sound sink** on the OneChipBook expansion slot — the Kronos renders every pixel
into its own SDRAM and blits finished frames; the card owns framebuffer RAM,
palette, scanout, HDMI, and all audio. No blitter, no readback: the 1993 DOS
architecture (render to system RAM, copy to VRAM once per frame), rebuilt.

```
OneChipBook (Cyclone EP1C12)                Tang Nano 9K (GW1NR-9)
+----------------------------+              +--------------------------------+
| Kronos CPU @ 25.77MHz      |   LINK       | link_rx -> async FIFO          |
|  WMV blit / SXB pokes      |  ~20 pins    |    |                           |
|      |                     |  ========>   | router (card-local addr)       |
| sel_video decode           |  LINK_CLK    |  |-> fb write q  -> PSRAM      |
|  0x7F8000 aperture         |  D[15:0]     |  |-> palette BRAM       |      |
|      |                     |  SOF/VALID   |  |-> ctrl regs (FLIP..) |      |
| bridge FSM + out FIFO      |              |  '-> audio cmd FIFO    |      |
|                            |  <-------    |                        v      |
| status reg in I/O page  <--|- vsync,      | psram_arbiter (HyperRAM 8MB)   |
|  (vsync/flip/ready)        |  flip_pend,  |  scanout prefetch > audio >    |
|                            |  fifo_full   |  fb writes                     |
| VGA text console UNCHANGED |              |    |                | 8 voices |
| (OS console = 2nd monitor) |              | line buf -> scaler  | DSP MAC  |
+----------------------------+              | -> palette -> TMDS  | mixer    |
                                            |    -> HDMI 640x480  | -> ΣΔ pin|
                                            +--------------------------------+
```

## 1. Kronos / Cyclone side

**Address map.** After the 32MB extension: RAM_TOP=0x7F0000, I/O page 0x7FF000.
The hole 0x7F0000–0x7FEFFF is unmapped and already uncached (`mem_cacheable0`
excludes ≥0x7F0000). Carve:

| word address        | what                                    |
|---------------------|-----------------------------------------|
| 0x7F8000–0x7FBFFF   | video aperture, 16K words (fb uses 16,000 = 0x3E80) |
| 0x7FC000–0x7FC1FF   | card control window (palette, FLIP, audio, upload) |
| I/O page + free off | STATUS register (Cyclone-side, samples the return wires) |

Word N of the aperture = pixels 4N..4N+3. **DOOM's screen update is ONE
instruction**: WMV of 16,000 words from the render buffer to 0x7F8000, ~8–12
cycles/word ≈ 5–7ms — ~20% of the 28.6ms/35fps budget. Random SXB pixel pokes
also work (bring-up, test programs).

**Bridge.** New `sel_video` decode beside `sel_iopage`; writes push
{addr[14:0], data[31:0]} into a small (≥32-deep) outbound FIFO so WMV never
stalls, then serialize onto the link. Reads from the aperture return garbage or
the status word — the link itself is one-way.

**Return path = 3 plain wires, not a bus**: vsync, flip_pending,
audio_fifo_full (+ready spare), sampled into an I/O-page status register.
No tri-states, no turnaround, no contention — Doom never reads video memory
(the melt effect reads its own system-RAM copies).

## 2. Link

- **LINK_CLK** forwarded from the Cyclone (25.77MHz or /2), source-synchronous:
  drive on one edge, sample on the other.
- **D[15:0] + SOF + VALID** ≈ 20 signals; 3.3V LVCMOS both ends. The
  motherboard already puts 100Ω in series with every slot IO (R51–R94), so no
  extra series resistors on the card. The slot offers only 2 GND returns
  (contacts 41/43) — use slow-slew drivers and keep the run short (§10 SI note).
- Word = 3 beats: {SOF, addr[14:0]} / data[31:16] / data[15:0] →
  8.6M words/s = **34MB/s capacity vs 2.24MB/s needed** (64000B × 35fps).
  WMV's actual pace (~1 word/10 CPU cycles) is one word per ~10 link beats —
  the FIFO stays near-empty.
- Card side lands in an async FIFO (gray-code pointers), CDC into core domain.

## 3. Card: clocks and memory

- **Clocks (2 rPLLs + 27MHz crystal):** core/PSRAM ~100MHz; pixel 25.2MHz
  (VESA-tolerant stand-in for 25.175) ×5 = 126MHz for TMDS via CLKDIV/5.
  Link clock arrives from the Cyclone; three domains total.
- **Framebuffer: in-package 64Mbit (8MB) HyperRAM/PSRAM.** One 320×200×8 frame
  = 62.5KB does NOT fit the 468Kbit (58.5KB) BSRAM — this is the 9K tax. Use a
  proven open-source Tang Nano 9K HyperRAM controller. Layout: FB0/FB1
  (double buffer) + SFX bank (+ future texture bank).
- **psram_arbiter priority:** scanout line prefetch > audio fetch > fb link
  writes. Total demand < 7MB/s vs ~100MB/s available — latency, not bandwidth,
  is the design driver; ping-pong line buffers hide it.
- **BSRAM:** 2 source-line buffers (320B each) for the scaler, 256×24 palette
  (double-buffered, swap at vsync), FIFOs. ~5 of 26 blocks.

## 4. Video path

PSRAM front buffer → line prefetcher → BSRAM line pair → **vertical scaler
200→240** → horizontal 2× doubling → palette lookup → TMDS encoder → OSER10 →
HDMI, 640×480@60.

- The scaler is DSP job #2: DOOM's 320×200 assumes non-square 4:3 pixels;
  unscaled letterbox shows the world 17% squashed. 2-tap vertical blend ≈ 6
  mult/pixel ≈ 150M mult/s — a few pipelined 18×18s. Fallback mode: repeat
  every 5th line (zero DSP, slight shimmer). Optional scanline-dim CRT effect
  = 1 more mult/pixel.
- Palette applied at scanout (indices in PSRAM/line buffers) → DOOM's
  damage/pickup full-palette flashes hit the whole screen instantly; palette
  writes land in the shadow copy, commit at vblank.
- **FLIP** swaps scanout base at next vblank; aperture writes always target
  the back buffer; flip_pending wire high until the swap.

## 5. Audio path (DSP job #1)

- **Boot:** CPU uploads all SFX lumps (8-bit 11025Hz mono, <1MB shareware)
  through UPLOAD_ADDR / UPLOAD_DATA(autoinc) regs into the PSRAM SFX bank,
  plus a 256-entry directory (id → addr/len) into card BSRAM.
- **In game:** DOOM already allocates channels CPU-side, so
  `PLAY = {voice[2:0], sfx_id[7:0], vol[6:0], pan[3:0]}` is ONE word over the
  existing link; stop = play sfx 0. Optional later: per-voice fractional step
  for vanilla pitch variation (one more mult/voice).
- **Mixer:** 8 voices × (sample × volL/volR) MACs at 11025Hz (fractional
  divider from 27MHz) — a rounding error for 20 DSPs. Accumulate → clamp →
  1-bit sigma-delta at core clock → GPIO pin → RC filter → powered speaker.
- **Output option (step-0 find):** slot contact 49 taps the OneChipBook's own
  SOUND_L analog path — RC-filtered sigma-delta from the card, through a
  DC-blocking cap + attenuator, into c49 = DOOM sound from the laptop's own
  speakers and volume knob (mono). No external audio hardware at all.
- Removes the entire ~5–10% CPU + interrupt cost of software mixing.

## 6. What is deliberately NOT in v1

- No blitter / span-column engine / card-side textures — DOOM's renderer wants
  CPU access to every buffer; card acceleration = renderer surgery. Phase-2
  experiment at best (PSRAM has room for textures).
- No CPU math offload: a bus round-trip FixedMul (15–30 cycles + a read path
  that breaks the one-way link) loses to a ~6–10 cycle FIXMUL microcode op on
  the Cyclone's existing ALU multipliers.
- No card text console in v1 — the Cyclone VGA console stays untouched as the
  debug channel (two-monitor workstation). Card could grow an 80×50 text plane
  later.

## 7. Resource budget (GW1NR-9: 8640 LUT4, 468Kb BSRAM, 20×18×18 DSP, 2 rPLL)

| block                     | LUT est. | DSP | BSRAM |
|---------------------------|----------|-----|-------|
| HyperRAM ctrl + arbiter   | ~800     | –   | –     |
| link rx + FIFOs + router  | ~500     | –   | 1–2   |
| scanout + timing + TMDS   | ~700     | –   | 2     |
| vertical scaler           | ~300     | 4–8 | 1     |
| audio (8 voices + ΣΔ)     | ~600     | 2–4 | 1     |
| **total**                 | **~3K (35%)** | ~10 | ~6 of 26 |

## 8. Bring-up plan (sim-first)

0. **Slot archaeology**: map expansion-slot contacts ↔ EP1C12 pins (pin
   planner + continuity meter), confirm 3.3V bank, count truly free pins.
1. Card standalone: PLLs + TMDS test pattern (no PSRAM).
2. PSRAM up: controller + memtest-to-LEDs; scanout a test image written by an
   init FSM. (Watch the Gowin 2-cycle BSRAM read latency gotcha.)
3. Link bring-up with NO CPU: Cyclone-side FSM streams a known image from ROM.
   BFM testbenches on both sides first — and harden them with skew/latency
   injection (the sdram_model lesson: a polite model validates anything).
4. Kronos integration: sel_video decode + status reg; poke pixels from a pcc
   program on the running OS; WMV blit benchmark (measure real MB/s, ms/frame).
5. Audio: upload a sine sample, PLAY it, scope the ΣΔ pin, then real SFX.
6. DOOM: I_FinishUpdate = WMV + FLIP; I_StartSound = one PLAY word.

## 9. Open questions / risks

- Slot pinout, voltage, and free-pin count (everything depends on step 0).
- Byte order within a word: define pixel order to match pcc's LXB/SXB layout
  so the C framebuffer blits with no swizzle — verify empirically at step 4.
- HyperRAM controller latency variance vs scanout prefetch margin (size the
  line FIFO for worst-case refresh collision).
- CDC link→core: standard async FIFO, but test with skewed-clock sim.
- Exact 25.175 vs 25.2MHz pixel clock: within VESA tolerance, verify the
  actual monitor accepts it (Tang Nano HDMI projects ship 25.2 routinely).

## 10. Step 0 — COMPLETE (2026-07-22): slot map final, from the vendor docs

Sources: OneChipBook-12 Technical Reference **Rev1.01** (slot tables p.9/p.11,
schematic p.19) cross-checked against the m3b `.pin` report. No physical
probing was needed (and none is possible — the machine's internals are not
accessible); the full contact map now lives in `ONECHIPBOOK_PINOUT.md`.

Established facts:
- All 42 slot GPIOs free (RESERVED_INPUT in m3b), all **I/O Bank 3, 3.3V** —
  no level shifters. +5V on contacts 45/47 can power the Tang Nano 9K.
  ±12V on 48/50 — keep card pins away.
- **Internal (item 17) and external (item 4) slots are the same FPGA pins in
  parallel**, with ONE exception: **contact 4 = FPGA 125 external / 121
  internal**. Both IOs are real in the schematic (own 100Ω resistors), so the
  difference is genuine. **Contact 4 is DO-NOT-USE in the link pin plan** —
  we have spares to burn, and the card then works identically in either slot.
- **Every slot IO has a 100Ω series resistor on the motherboard (R51–R94)** —
  built-in source termination/protection; no extra series R on the card.
- **PLL2_OUTn/p = FPGA 143/144 = contacts 20/42** (schematic U1 pinout; the
  earlier 137/138 symmetry guess was WRONG). Contact 42 is flanked by the GND
  contacts 41/43 → **LINK_CLK goes on FPGA 144**, a true PLL output with
  adjustable phase, in the best-shielded position on the connector.
- DPCLK5/DPCLK4 = FPGA 131/170 = contacts 8/34: dedicated clock inputs on the
  Cyclone side — reserved spare capability (card→Cyclone clock, phase 2+).
- **Audio-L (contact 49) taps the board's SOUND_L path** → §5 option: the
  card can inject its mixed audio into the laptop's own amp/speakers/volume
  (mono; DC-block + attenuate). No external speaker hardware needed.
- SI caveat: only 2 GND contacts (41/43) return 19 switching signals.
  Mitigations, in order: slow-slew output option on the Cyclone drivers, the
  100Ω already in series, and if still flaky halve LINK_CLK to 12.9MHz
  (17MB/s — still 7.6x the required bandwidth).

**FINAL link pin plan** (FPGA pin / slot contact):

| signal | FPGA (contact) |
|--------|----------------|
| LINK_CLK | 144 (c42 — PLL2_OUTp, GND-flanked) |
| D0–D7 | 158(c22) 159(c23) 160(c24) 161(c25) 162(c26) 163(c27) 164(c28) 165(c29) |
| D8–D15 | 166(c30) 167(c31) 168(c32) 169(c33) 170(c34) 173(c35) 174(c36) 175(c37) |
| SOF / VALID | 176(c38) / 177(c39) |
| status in: vsync, flip_pend, fifo_full, spare | 122(c1) 123(c2) 124(c3) 126(c5) |
| phase-2 spares | 127, 128, 131–141, 143, 156, 178, 179, 180 (contact 4 excluded) |

**Beacon repurposed as the card's first self-test.** With no human probing
possible, verification moves to first mating: the card's bring-up firmware
listens at 2400 8N1 on every link line while the Cyclone runs
`onechipbook_kronos/output_files/expansion_beacon_epcs4.pof`; each line must
decode exactly the FPGA pin number this table predicts. The beacon transmits
on all 42 slot GPIOs **plus FPGA 121** — so contact 4 reads `P125` in the
external slot and `P121` in the internal one, identifying WHICH slot the card
sits in. `P003` on the DB9 console (2400 8N1) remains the human-checkable
proof the beacon bitstream is alive.

Remaining physical unknowns: the slot connector type/pitch for the card PCB
(measurable from outside on the external slot; the internal-card outline on
TR p.12 suggests a 2.54mm dual-row header) and the +5V rail's current budget
for the Tang Nano.

## 11. Physical interconnect

Governing constraint: 20-bit parallel bus @ 13-26MHz with only 2 GND contacts.
Every mechanical choice serves SI. **DO NOT use a long ribbon** (floppy-cable
hack) — crosstalk + ground bounce hit the data lines. Correct topology =
**short rigid carrier PCB, Tang Nano seated as a daughtercard at the connector,
over a ground pour.** The motherboard's 100Ω per-IO series R (R51-R94) already
softens edges (limits di/dt), which is why 2 grounds is survivable; it also
DEFEATS using spare slot pins as extra grounds (100Ω in series = useless
return). Real SI levers: short length, slow-slew Cyclone drivers, and /2 link
clock (12.9MHz, still 7.6x needed) if flaky.

**Video/audio do NOT traverse the slot.** Tang Nano HDMI is its own onboard
connector -> monitor plugs directly into the card. Through the slot: 19 link
lines + 3-4 status + 1 audio (into c49) + power/GND ~= 24 of 42 signals. Result
= two-headed workstation (OneChipBook VGA console + Tang Nano HDMI Doom).

**Slot choice:** develop on the EXTERNAL slot (no case-opening for the many
reflash/reseat cycles; HDMI+USB-C face out); make the INTERNAL slot the final
home (shortest/shielded; HDMI+USB-C exit via the I/O window, item 13, which
exists for exactly this). External connector = get the vendor's **custom slot
adapter** (TR p.10: specify pins/power/layout, "43 usable I/O") -> breaks the
cartridge slot to a 0.1" header AND removes the connector-matching unknown.
Internal connector = very likely 2x25 @ 2.54mm (TR p.12 card outline).

**Carrier PCB (4-layer, ground plane is the point):**
- slot-mating edge per confirmed connector; 2x female 0.1" sockets receive the
  Tang Nano (removable for bench reflash).
- route §10 pin plan short over the pour; LINK_CLK (FPGA144/c42) -> a dedicated
  GCLK header pin on the 9K (clean async-FIFO write clock). Skew budget is ns
  at these rates -> keep short, don't bother length-matching.
- audio: RC-filtered ΣΔ -> DC-block + attenuator -> c49 (SOUND_L).
- **contact 4 UNUSED** (125 ext / 121 int) so one carrier fits either slot.

**Power:** bring-up on the Tang Nano's own USB-C, share GND only (decouples
power from signal bring-up, keeps USB-C for reflash) — common GND mandatory,
do NOT dual-feed. Later: jumper slot +5V (c45/47) into the 9K's 5V input for
cartridge operation, AFTER checking that rail's current budget vs ~100-150mA.
**Leave ±12V (c48/50) unconnected.**

**Confirm before fab:** (1) ~~connector type/pitch~~ — DONE: standard 50-pin
MSX card edge, ~66mm measured; (2) pin-1 physical orientation vs the
OneChipBook contact numbering (the beacon self-test reports which FPGA pin is
on each finger, so this is verify-not-guess — but lay out with our best-guess
mapping first); (3) slot +5V current budget; (4) 9K free header-pin count
after HDMI (in-pkg PSRAM uses dedicated balls, costs no header IO) — need ~24
signals on 3.3V-capable pins incl. one GCLK. First power-on = the §10 beacon
self-test.

**Connector reuse — MSX cartridge PCB projects** (`~/dev/msx-cartridge`,
`~/dev/RoMCaT`). The MSX cartridge connector IS a 50-pin, 2x25, **2.54mm**
card edge (odd 1-49 bottom / even 2-50 top) — the same class the OneChipBook
"cartridge" slot most likely is, and the odd/even-adjacent numbering matches
our contact map. **`msx-cartridge/cartridge-breakout`** (KiCad 6, fmt
20211014) is a PURE PASSIVE breakout: MSX edge (J) -> two 2x25 headers
(P1/P2), 2 components, 2-layer — i.e. our carrier substrate, ready to re-net.
**CONFIRMED 2026-07-22: the external slot IS a standard 50-pin MSX slot**
(user measured ~66mm connector length — matches the footprint's 25x2.54mm =
60.96mm finger field + housing). So the MSX card-edge footprint AND the
MSX-standard board outline are directly reusable. Reuse plan: take its KiCad
project, **re-net J to the §10 pin plan**, keep the MSX-standard tongue/key
(verify it seats; adjust only if the notch fouls), then either keep it a pure
breakout (breadboard/perf bring-up) or grow the Tang Nano sockets + audio
DC-block + power jumper onto it for the integrated carrier. Spec the edge
fingers as **ENIG or hard-gold** (bare-copper fingers wear out in a card-edge
slot). A standard MSX cartridge shell can house the finished carrier. **Mechanical fit != electrical compat:** MSX and OneChipBook put
power on DIFFERENT pins, so we MUST re-net, and a real MSX cartridge must
NEVER be plugged into the OneChipBook slot (±12V/+5V would land wrong ->
damage), nor vice-versa. **RoMCaT = gerbers+PDF only, GPLv3 "no modification"
-> reference image only, not a modifiable base.** msx-cartridge has no LICENSE
file (treat as reference for anything published; fine for personal use).
If the slot turns out to be a female 0.1" socket instead of a card edge,
the relevant geometry is a 2x25 MALE header, not the edge — less reuse but
trivial.
