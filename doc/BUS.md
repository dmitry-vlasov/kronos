# The Kronos interprocessor bus — design sketch

Written 2026-09-19 as the design sketch of direction 2 (`doc/ROADMAP.md`):
requirements, the pin budget, three candidate designs, a recommendation; the
decisions of §12 were taken that day. **Built:** `vm/vhdl/kbus/` (engine,
arbiter, register layer, `kbus_alive`, the host's `kbus_txfill`). On silicon
since 2026-10-25: the OneChipBook (node 0) and the Tang Nano 20K on the
internal-slot carrier (node 1) both run Excelsior and talk through `kbusd`.
Dated paragraphs below are history; the 'As built' paragraphs and §8
describe the current state.

One sentence: an **8-bit synchronous multi-master packet bus** — every node a
Kronos with its own RAM behind a small "communication module", any node sends
a packet to any other node directly, packets are addressed to **channels**
(queues), and the hardware does arbitration, flow control, CRC, acknowledge,
retry and timeouts. Memory is never shared; a card's memory is reached through
a hardware-served channel, which is also how a card without a disk is booted.

```
                    contacts of the two slots = the same 41 wires
   ┌──────────────┐  100R/pin ║                     internal carrier
   │ H  host      ├──/\/\/────╫────────┬──────────────┬─────────────┐
   │ Cyclone      │           ║        │              │             │
   │ node 0       │           ║   ┌────┴─────┐   ┌────┴─────┐       │ external
   │ arbiter,     │           ║   │ G  20K   │   │ S  9K    │       │ slot
   │ clock source │           ║   │ node 1   │   │ node 2   │  ┌────┴─────┐
   └──────────────┘           ║   │ GPU+core │   │ snd/core │  │ X  25K   │
                              ║   └──────────┘   └──────────┘  │ node 3   │
   BCLK ─► BD[7:0] ◄─► FRAME# VLD# ◄─► RDY# ◄─►  REQn# ─► GNTn# │ fast core│
                                                               └──────────┘
```

*(2026-10-26: the 9K left the bay; the 20K is GPU and sound card, GPU.md 1.)*

## 1. What the bus has to do

| traffic | from → to | size / rate | needs |
|---|---|---|---|
| messages between cores (the channel model) | any → any | words to ~1 KB, bursty | low latency, never lost, never duplicated |
| DOOM frames | X → G (or H → G) | 64 KB x 35/s = **2.24 MB/s** | throughput, no CPU on the G side |
| audio | X/H → S | 11 kB/s per SFX voice .. 176 kB/s CD PCM | steady, small |
| remote disk, remote boot | H → X (S, G) | 4 KB blocks; SYSTEM.BOOT ~0.4 MB once | reliable, works with the target CPU held in reset |
| control | H → any | reset, identify, peek/poke, counters | works when the target's CPU is dead |

Total steady demand ≈ 2.5–3 MB/s. Anything ≥ 10 MB/s has the margin the July
link had in mind; 34 MB/s was never needed.

## 2. The constraints that shape it (measured, not assumed)

1. **The host FPGA is full.** Fit report of 2026-09-14 (`kronos_onechip`):
   11,297 / 12,060 LE (**763 free**), **M4K 52 / 52 — no block RAM left**
   (CPU 26 = microcode 16 + cache 6 + TLB 4; VGA console 26 = text 18 +
   font 8), PLL 1 / 2, last spare interrupt line = `cpu_ireq(3)`. So the host
   endpoint is ≤ ~400 LE, **unbuffered**, no DMA (DMA behind the write-back
   cache would also be a coherency bug). All the intelligence goes into the
   cards, which have LUTs and BSRAM to spare.
2. **41 usable slot signals**, not 42: contacts 1–40 minus 4 (slot-dependent)
   minus 15 (RESET) = 38, plus 42, 44, 46. Two ground contacts. 100 Ω in
   series with every *host* pin — and only there: card ↔ card is plain copper
   from the external slot to the internal one.
3. **The Primer 25K Dock leaves 16 signals for the bus.** The board is here
   (photo 2026-09-19): SDRAM module (2x W9825G6KH-6) on the 40-pin header,
   no SD slot and no HDMI on the Dock, three 12-pin PMODs. A PMOD is 8 signals
   + 2 GND + 2 x 3.3 V, so 3 x 8 = **24 signals** (LiteX platform file
   `sipeed_tang_primer_25k.py`: j4 = G11 D11 B11 C11 G10 D10 B10 C10, j5 =
   A11 E11 K11 L5 A10 E10 L11 K5, j6 = F5 G7 H8 H5 G5 G8 H7 J5). The user's
   **PMOD-TF CARD v2 (microSD) takes one connector → 16 left.** A 16-bit bus
   (~22 pins) is therefore impossible, not merely tight; the 15-pin bus of §4
   fits with one signal to spare. Console = the debugger's UART (B3/C3),
   which costs no PMOD pin.
4. The 9K port is at 86 % logic with **both rPLLs used** — a card cannot be
   asked to spend a PLL on cleaning the bus clock.
5. Every node already has its own CPU clock (H 25.77, S 30.857 MHz, …), so
   a clock-domain crossing at each card's endpoint is unavoidable; the host
   avoids one by deriving the bus clock from its own.
6. The wiring is hobby-grade (perfboard carrier now, 2-layer PCB later, two
   grounds). The design must tolerate slow edges and must make driver
   contention impossible by protocol, not by care.
7. Host interrupt latency is bad by design: io2 keeps interrupts off for a
   whole disk transfer (~170 ms per 4 KB). A sender to the host must be able
   to wait that long **without holding the bus and without losing data** —
   this is what killed bytes on the ESP UART and must not be repeated.

## 3. Three candidates

**A — memory-mapped multi-master bus (mini-PCI).** AD[15:0] multiplexed,
FRAME#/IRDY#/TRDY#, REQ/GNT, every node's RAM in one global address space;
messages are built in software from mailboxes and doorbells.
+ the GPU framebuffer is simply memory; the July aperture carries over.
− reads turn the data lines around inside a transaction, with target wait
  states — the hardest thing to get right on a multi-drop bus.
− any-to-any means the host is a *target* too: DMA into host SDRAM behind the
  write-back cache, in a chip with 763 LE left. Not possible.
− ~22 pins per node (the 25K has 24); address decode and windows in every node.
− the channel model still has to be built on top: two layers instead of one.

**B — shared packet bus (recommended).** One sender at a time drives 8 data
lines; the first byte names the destination; the destination alone answers on
one line. No reads, so the data lines never turn around inside a packet.
+ any-to-any directly, any subset of nodes works (host + one card = day one).
+ 15 pins per card, whatever the number of nodes; one endpoint design for all.
+ the hardware *is* the 1986 communication module: queues, synchronisation,
  priorities (arbiter), timeouts, channel protection.
+ "message waiting" costs no pins — a node that wants to talk requests the bus.
− tri-state multi-drop wiring; needs series resistors, pull-ups and a strict
  ownership rule (§5). One transfer at a time (17 % load from DOOM frames).

**C — private links and a crossbar in the 20K (the Inmos C004 way).** The
roadmap's "multi-drop by physics" is true per wire, but a carrier connects
only the contacts it wants, so the 41 wires *can* be split into an H↔G link
and an X↔G link, with S↔G local to the carrier. Unidirectional, source-
synchronous, no tri-state anywhere.
+ electrically the cleanest: contention impossible, X→G not limited by the
  host's 100 Ω, transfers run concurrently.
− the hub needs 3 links x 12–14 pins = 36–42 IO; the 20K's 40-pin header
  carries 34 IO of which 17 are unencumbered (§4a). Each link is 4 bits
  wide each way — half of B's throughput.
− no 20K, no bus: H↔X dies with G's bitstream, and the bench configurations
  (host + one card) need a different host pin map than the final one.
− a 4-port router with FIFOs is a second RTL block on top of the endpoint.

**Recommendation: B**, built so that C stays open: the packet format, the
channel model and the endpoint's CPU registers (§6–§8) do not depend on the
wires. If multi-drop signal integrity fails even at a reduced clock, the
fallback is C's wiring under the same packets and the same driver.

## 4. Signals and pin budget

| signal | dir | n | driven by | idle |
|---|---|---|---|---|
| `BCLK` | H → all | 1 | host, sys/2 = 12.9 MHz (any lower rate works — the bus is static) | — |
| `BD[7:0]` | bidir | 8 | the granted master only | hi-Z, don't care |
| `FRAME#` | bidir | 1 | the granted master: low for the whole packet | high (pull-up) |
| `VLD#` | bidir | 1 | the granted master: low = a byte is on BD this cycle | high (pull-up) |
| `RDY#` | bidir | 1 | the addressed destination only, from header to status | high (pull-up) |
| `REQn#` | card → H | 3 | card n, n = 1..3 | high (pull-up) |
| `GNTn#` | H → card | 3 | host arbiter | high |
| `RST#` | H → all | — | contact 15, the board RESET (exists) | high |

**18 contacts on the slot, 15 pins on a card** (8 data, 3 strobes, BCLK, its
own REQ# and GNT#, RST#) — two PMODs on the 25K (15 of their 16 signals, and
four ground pins for the cable), the third PMOD holds the microSD module. The
SD module sits in an end connector, so the two bus PMODs are adjacent and one
rigid carrier can plug into both. The PMODs' 3.3 V pins are the Dock's own
rail: the carrier leaves them unconnected (powering the Dock from the slot is
direction 7's question).

Proposed grouping for direction 3 to sign off (its layout rule: clock and
strobes by the grounds, data contiguous, slow signals at the far end):

| contacts | FPGA | use |
|---|---|---|
| 42 | 144 | `BCLK` (between the two grounds) |
| 38, 39, 40 | 176, 177, 178 | `RDY#`, `VLD#`, `FRAME#` |
| 26–33 | 162–169 | `BD0..BD7` |
| 1/2, 3/5, 6/21 | 122/123, 124/126, 127/156 | `REQ1#/GNT1#`, `REQ2#/GNT2#`, `REQ3#/GNT3#` (`GNT3#` on contact 21 / pin 156 since 2026-11-22: contact 7 is the video path's `CON_TX`, GPU.md 10) |
| 15 | 153 | `RST#` |
| 8, 34 | 131, 170 | reserved: Cyclone dedicated clock inputs (a card-driven clock, v2) |
| 9–14 | 132–137 | reserved: JTAG for flashing the Gowin cards (direction 5, Q3) |
| 17–19, 21–25 | 139–141, 156–161 | reserved: `BD8..15`, or a private X→G pixel lane, if ever needed |
| 16, 20, 35–37, 44, 46 | | spare |

*Superseded as wired: VLD# on contact 37 / FPGA 175 since 2026-10-24 (§5b);
contacts 7-14 and 16-19 = the video return path, 21 = GNT3# (GPU.md 10,
doc/CARRIER-WIRING.md); the JTAG and BD8..15 reservations are void.*

A node's id is a constant of its bitstream (H 0, G 1, S 2, X 3; ids are 4 bits,
so one endpoint may later answer for several cores inside one FPGA). The
carrier wires the matching REQ/GNT pair.

**Two nodes = 15 signals, 14 without a shared reset** (8 data, 3 strobes,
BCLK, one REQ#/GNT# pair, RST#) — plus grounds, which cost no FPGA pin but are
not optional: a ground beside BCLK and one beside the strobes at the least, so
a 20- or 26-way ribbon rather than 16. Each further node adds only its own
REQ#/GNT# pair at the arbiter: 16 signals for three nodes, 18 for four.

### 4a. Why 8 data bits — and what 16 would buy (asked 2026-09-19)

A 16-bit bus is 23 pins per card and 26 slot contacts. **Does it fit?**

| node | IO on the connectors | free of onboard functions | 16-bit bus (23) |
|---|---|---|---|
| H | 41 slot signals | 41 | fits |
| X 25K | 3 PMOD = 24 | 24 | fits **only without the SD PMOD**: 1 spare, boot and all file I/O over the bus |
| G 20K | 40-pin header = **34 IO** (6 pins are power/NC), **all 3.3 V** (§9a) | 17 clean (27-31, 41, 42, 48, 49, 71-77, 86); the rest hang on the I2S amp (51 54 55 56), LEDs 15-20, WS2812 79, SD DAT1/2 85/80, HDMI DDC 52/53 and HPD/CEC 26/25 | fits only by putting bidirectional bus lines on LED/amp pins; nothing left for video |
| S 9K | 2x24 header = 45 IO | 25 (8 are the 1.8 V bank 79–86, 4 the SD, 8 shared with HDMI) | fits, 2 spare |

So yes, theoretically — at the price of X's SD card and of every clean pin on
the 20K. The 8-bit bus (15 pins) sits inside the 20K's 17 clean pins.

**What it would buy.** The wire carries 12.9 MB/s at 8 bits and 25.8 MB/s at
16 (BCLK 12.9 MHz). Whether a transfer notices depends on its two ends:

| transfer | limited by | 8 → 16 bits |
|---|---|---|
| anything to or from the host | the host CPU: WMV ≈ 10 cycles/word = 10.3 MB/s, already below the 8-bit wire; host transmit is unbuffered, so even the bus hold time follows the CPU | **nothing** |
| X → G frame, DMA to DMA, 64 KB | the wire | 5.0 → 2.5 ms per frame; bus load at 35 fps 17 % → 9 % |
| DOOM frames per second | X's CPU: the DMA ships frame n while X renders n+1 (a second 64 KB buffer on X) | **nothing**; if render and send were serialised, ~7 % at 15 fps |
| a one-word message | interrupt + driver on a 25–30 MHz Kronos, hundreds of µs | 1.5 → 1.0 µs of wire: invisible |
| worst wait for the bus (3 max packets) | packet length | 240 → 120 µs; halving the maximum packet does the same |
| X's disk if X gives up its SD | the host's SD path, ~170 ms per 4 KB ≈ 24 kB/s, 500x below the wire, and it costs host CPU | **a loss**: a 4 MB WAD takes minutes |

The planned load (frames 2.24 MB/s + audio + messages) is ~20 % of the 8-bit
bus, and at almost every transfer at least one end is slower than the wire.
Width starts to matter only for bigger pictures pushed from X to G: 640x400x8
at 35 fps is 9 MB/s = 70 % of 8 bits, 35 % of 16.

**Bandwidth = width x clock x edges, and width is the expensive factor** (pins
on the pin-poorest card, and 16 lines switching against two ground contacts).
The cheaper factors, in the order to take them if X → G ever needs more:

1. **DDR payload between Gowin cards**: header at one byte per cycle so every
   node can follow it, payload on both BCLK edges when source and destination
   both declare the capability — 25.8 MB/s on the same 8 wires and the same
   12.9 MHz clock. The X → G path has no 100 Ω in it, and the host, which
   could not use the speed anyway, keeps its 38 ns margins. Needs a clean
   duty cycle from the carrier's clock buffer; costs no pins.
2. BCLK 25.8 MHz for everybody (the v2 plan of §5).
3. `BD8..15` on the reserved contacts, as a per-node capability flagged in the
   header — useful only once two *wide* nodes exchange bulk data, and today
   the only bulk stream starts at X, the narrow one.

**DECIDED by the user, 2026-09-19: 8 bits, X keeps its SD.** Contacts for
`BD8..15` stay reserved, the header keeps a flag for a payload mode.

## 5. Electrical and timing rules

- **Launch on the falling edge of BCLK, sample on the rising edge**, at every
  node, as seen at its own pin. At 12.9 MHz that is 38 ns of setup and 38 ns
  of hold budget against skew of either sign — the host's 100 Ω x ~60 pF
  (≈ 5–15 ns) disappears in it. 25.8 MHz halves both and is a v2 exercise.
- **One Schmitt-trigger clock buffer per carrier** (74LVC1G17 class). The host
  then drives two light loads instead of three FPGAs and two stubs, the cards
  get a fast edge, and a slow clock edge crossing the threshold while eight
  data lines switch can no longer double-clock anyone. The 9K has no PLL left
  to do this job.
- 33–47 Ω in series at every card driver (the host already has 100 Ω); Gowin
  outputs slow slew, 4–8 mA. Worst-case contention current with 47 Ω is then
  22 mA host-vs-card, 35 mA card-vs-card — survivable, and only on a bug.
- 4.7–10 k pull-ups on `FRAME#`, `VLD#`, `RDY#`, `REQn#` on each carrier (plus
  the FPGAs' weak pull-ups). All strobes are **active low** and
  sustained-tri-state as in PCI: the owner drives the line high for one cycle,
  then releases it; the pull-up only holds. An unconfigured or reconfiguring
  FPGA floats high on every pin, i.e. looks like an idle, absent node — cards
  can be reflashed with the bus live.
- **A card drives nothing unless the master's BCLK is running** (2026-10-25,
  `rtl/kbus_alive.vhdl`). A card gates every output enable (BD, FRAME#,
  VLD#, RDY#, its REQ#) with `alive` and holds its bus logic in reset while
  it is '0'; `alive` = BCLK toggled within the last ~10 us of the card's own
  clock. Reason, learned on silicon: a USB-powered card driving its lines
  into a switched-off host half-powers the host through its pin clamps
  (LEDs glow, the ESP lights up, a "power cycle" does not reset anything).
  A host running a bitstream without the bus makes no BCLK either, so the
  card stays silent there too. `tb_kbus_alive` checks it; a mutant without
  the gate must fail it.
- **Ownership rule.** BD/FRAME#/VLD# belong to the node whose GNT# is low.
  The arbiter moves the grant only when FRAME# has been high for a cycle, and
  the new owner waits one more cycle before driving. RDY# belongs to the
  addressed destination from the header until the status cycle.
- Only 8 data lines switch at once against two grounds (16 in design A).
- The whole bus fits the channels of a small logic analyser. Because the bus
  is static, bring-up runs at ~1 MHz where a 24 MS/s analyser sees every
  cycle; check the NanoDLA's real sample rate before planning on 12.9 MHz.

### 5a. The 26-way ribbon (proposal, 2026-09-19)

The user has 26-wire flat cables. 26 = 17 signals + 9 grounds; wire n = pin n
of a 2x13 IDC connector (pitch assumed 2.54 mm — check the cables):

| wire | | wire | | wire | |
|---|---|---|---|---|---|
| 1 | GND | 10 | `BD0` | 19 | `BD6` |
| 2 | **`BCLK`** | 11 | `BD1` | 20 | `BD7` |
| 3 | GND | 12 | GND | 21 | GND |
| 4 | `FRAME#` | 13 | `BD2` | 22 | `RST#` |
| 5 | GND | 14 | `BD3` | 23 | `REQ1#` |
| 6 | `VLD#` | 15 | GND | 24 | `GNT1#` |
| 7 | GND | 16 | `BD4` | 25 | `REQ2#` (GND on a two-node cable) |
| 8 | `RDY#` | 17 | `BD5` | 26 | `GNT2#` (GND on a two-node cable) |
| 9 | GND | 18 | GND | | |

- BCLK is the only edge-sensitive line and has a ground on both sides; the
  strobes likewise. Data runs in pairs with a ground on one side: everything
  but BCLK is sampled half a cycle after it changes, so crosstalk between
  data neighbours is harmless by construction.
- Two nodes use 15 signals; a third connector crimped onto the same ribbon
  makes a three-board bench bus with the second REQ/GNT pair.
- Keyed (shrouded) box headers only — a rotated plug lands grounds on
  outputs. Length ≤ ~30 cm on the bench (≈ 1.5 ns, 15–20 pF per line),
  ≤ 10–15 cm towards the slot.
- The ribbon's grounds help fully between Gowin boards; through the slot they
  still funnel into contacts 41/43 — slow edges and 8 data bits are the
  answer there, not the cable.
- 25K: a 2x13 does not plug into two PMODs. Adapter = 2x13 box header → two
  2x6 right-angle male headers, **both 3.3 V pins (6, 12) of each PMOD left
  unconnected**, all four PMOD grounds to the ribbon grounds.

### 5b. The internal-slot carrier of the 20K — wiring (2026-10-24)

*2026-10-26: a PCB version of this carrier is designed in `hw/carrier20k/`
(same bus wiring, plus the video return path and audio of GPU.md 10, series
resistors fitted). 2026-11-22: the PCB will not be ordered; the perfboard in
the machine was hand-wired with its pin plan (video lines included) — the
full table is `doc/CARRIER-WIRING.md`.*

The carrier exists (user's photos, 2026-10-24): a perfboard cut to the bay, a
2x25 right-angle male header on its edge for the motherboard's internal
socket, the Tang Nano 20K soldered flat onto it **with its HDMI connector
removed** (the keyboard sits < 1 cm above the bay; the assembly is ~9 mm
tall), the module's SD-slot side up, and a USB-C breakout on the carrier's
underside for programming and the UART. Buttons and LEDs of the module face
the carrier and are out of reach: power-on is the only reset, the UART the
only output. Parts at hand: 1N5822 Schottky, 100 uF electrolytic; a 0.5 A
PTC from the local shop; 47 R resistors (decision 3).

**Which header pin is which contact.** The TR's contact table pairs odd and
even numbers; on a two-row header the natural reading is *column k = contacts
2k-1 (one row) and 2k (the other row)*. Verify before soldering, machine OFF,
multimeter on continuity to a known ground (the DB9 shell): the two GND
contacts 41 and 43 are **two adjacent pins in one row** (columns 21, 22), with
three more columns beyond them towards the header's end (45/47 = +5 V, 49 =
audio in that row; 48 = +12 V, 50 = -12 V in the other). Twenty columns lie on
the other side of the GND pair, towards contact 1. (If the two GND pins have
one pin between them, the rows are numbered 1-25 / 26-50 instead — then count
from that.) With the machine ON the +5 V and +/-12 V pins confirm it. The
beacon self-test below is the final proof of every wire.

**The wires** (slot contact -> Cyclone pin -> part -> 20K pad; the 20K's pad
numbers are its FPGA pin numbers, printed next to the pads):

| signal | contact | row / column | Cyclone | in series | 20K pad |
|---|---|---|---|---|---|
| `BCLK` | 42 | even / 21 | 144 | — | **77** |
| `BD0` | 26 | even / 13 | 162 | 47 R | 73 |
| `BD1` | 27 | odd / 14 | 163 | 47 R | 72 |
| `BD2` | 28 | even / 14 | 164 | 47 R | 71 |
| `BD3` | 29 | odd / 15 | 165 | 47 R | 27 |
| `BD4` | 30 | even / 15 | 166 | 47 R | 28 |
| `BD5` | 31 | odd / 16 | 167 | 47 R | 29 |
| `BD6` | 32 | even / 16 | 168 | 47 R | 30 |
| `BD7` | 33 | odd / 17 | 169 | 47 R | 31 |
| `RDY#` | 38 | even / 19 | 176 | 47 R | 74 |
| `VLD#` | **37** | odd / 19 | **175** | 47 R | **48** |
| `FRAME#` | 40 | even / 20 | 178 | 47 R | 76 |
| `REQ1#` | 1 | odd / 1 | 122 | 47 R | 41 |
| `GNT1#` | 2 | even / 1 | 123 | — | 42 |
| `RST#` | 15 | odd / 8 | 153 (the board reset) | — ; input only, optional | 86 |
| GND | 41 **and** 43 | odd / 21, 22 | — | — ; short, both | GND (two pads) |
| +5 V | 45 **and** 47 | odd / 23, 24 | — | PTC -> 1N5822 -> | 5V |
| **never** | 48, 50 | even / 24, 25 | +12 V, -12 V | **cut these two header pins** | — |
| unused | 3, 4, 5, 6, 20-25, 34-36, 39, 44, 46, 49 — 7-14 and 16-19 carry the video return path since 2026-11-22 (doc/CARRIER-WIRING.md 1); 3/5/6/21 are the host's unwired REQ2#/GNT2#/REQ3#/GNT3# | | | | |

The 47 R column is where the resistors of decision 3 belong — on the 12
lines the 20K can drive (BD0-7, the three strobes, REQ1#); BCLK, GNT1# and
RST# are inputs and get none. **Deferred (2026-10-24, the user has none):
with a single card in the slot every line already carries the motherboard's
100 R, which caps any host-vs-card contention at ~25 mA (~18 mA with the 47 R),
and the wires are electrically short — the resistors were for card-vs-card
contention (no 100 R anywhere, 60+ mA) and for the ribbon bench. Wire
straight through, but bridge two adjacent holes per line with a stub so a
resistor can replace it; fit them when the 9K or the 25K joins (on that
card's lines at least). `DRIVE=4` on the 20K's bus outputs is the software
substitute if ever wanted.** These values are the
host's `.qsf` on this branch (`xb_*`) on one side and `boards/tangnano20k.cst`
(the `card1` build) on the other, so the bench bitstream for the 20K runs on
this carrier unchanged.

**`VLD#` moved, 2026-10-24.** The original route (contact 39 / FPGA 177 → pad
75) passed the 2400-baud beacon test but carried `VLD#` smeared by ~3 µs at
bus speed. It now runs contact 37 (FPGA 175) → pad 48 on a fresh wire;
contact 39 and pad 75 are unused. Pad 48 used to hold `REQ2#` in the 20K's
bench pin file; that unused line moved to pad 51. The host `.qsf`
(`xb_vld_n`), `boards/tangnano20k.cst`, the sniffer and the wire check
follow. During the rework one wire landed on the wrong header pin and `RDY#`
came loose; the walking-zero test (`boards/walk/`) found both in one run. It
is the check to run after any rework of the carrier: expected
`77 73 72 71 27 28 29 30 31 48 74 none 76 41 42 none` (and, since
2026-11-22, the 12 video lines after them: `25 49 15 16 17 18 19 20 26 79 54 55`,
see doc/CARRIER-WIRING.md 6).

**Power.** Contacts 45 and 47 joined -> PTC (0.5 A hold; lying flat) ->
1N5822 anode, cathode (the band) -> the 20K's `5V` pad; the 100 uF between
that pad and GND, + on the 5V side, as close to the module as it goes (plus a
100 nF ceramic if one is around). The module sees ~4.4 V: fine (its 3.3 V and
1.0 V are bucks). GND from both 41 and 43 to two of the module's GND pads,
short. Heights: the DO-201 diode on its side ~5.5 mm, the capacitor **on its
side** (standing it is 11 mm and fouls the keyboard), the PTC disc on its
side, resistors flat. Two consequences of this scheme: the carrier's USB-C
carries ~4.4 V on VBUS whenever the OneChipBook is on (the diode blocks any
flow back into the slot, so plugging the PC in is fine); and the 20K must not
be run from USB with the OneChipBook OFF while plugged in — its outputs would
push ~20 mA per line into the unpowered Cyclone through 100 R + 47 R.

**Order.** (1) GND and the 15 signal wires only; the 20K on USB power; the
beacon self-test (below) until it says ALL OK. (2) The +5 V chain; the
self-test again on slot power. (3) The host bitstream with `WITH_KBUS` and
the first packets.

**The beacon self-test — `boards/wirecheck/`.** The host runs its
`expansion_beacon_epcs4.pof` (every slot line transmits its own Cyclone pin
number, "Pddd\r\n" at 2400 8N1 — flash it as in July 2026, after saving the
.pof you are running; `output_files/` is not in git, see
`boards/wirecheck/README.md` for building it); the 20K runs `wirecheck_20k.fs` (SRAM load over the
carrier's USB-C) and prints once a second at 115200:

    77:144 ok 76:178 ok 48:175 ok 74:176 ok 73:162 ok 72:163 ok 71:164 ok 27:165 ok 28:166 ok 29:167 ok 30:168 ok 31:169 ok 41:122 ok 42:123 ok 86:--- ok | ALL OK

`ddd` = the Cyclone pin heard on that 20K pad; `---` = no edge, line high;
`LOW` = no edge, line low (a short, or no wire and the pull-up missing);
`???` = edges but no valid frame (crosstalk, a cold joint). Two pads showing
each other's numbers = two wires swapped. 86 must read `---`: contact 15 is the
beacon's own reset input. Simulated against a modelled beacon with one wrong
and one stuck line (`tb_wirecheck.vhdl`). Nothing in it drives a pin.

## 6. The packet

```
 FRAME# ‾‾\_____________________________________________/‾‾‾
 VLD#   ‾‾\__________________/‾‾\______________________/‾‾‾   (gap = sender not ready)
 BD     --<H0|H1|H2|H3|w0.0 ..  |  .. wN.3|C0|C1>--------
 RDY#   ‾‾‾‾‾‾‾‾‾‾‾‾\________________________________/‾‾‾‾   low in the status cycle = ACK
           header    ^ destination accepts            ^ status
```

Header = one Kronos word, low byte first:

| byte | field | |
|---|---|---|
| H0 | `DST[7:4]  SRC[3:0]` | destination first, so receivers decide on byte 0; DST 15 = broadcast |
| H1 | `CHAN` | destination channel (queue) 0..255 |
| H2 | `LEN` | payload in words, 0..255; 0 = a bare signal |
| H3 | `FLAGS[7:4]  SEQ[3:0]` | FIRST / LAST fragment of a longer message, reply, urgent; sequence number per (src, dst) |

Then `LEN` words, four bytes each, low byte first (byte order inside a word to
be pinned against LXB on the real machine before anything blits pixels); then
CRC-16/CCITT over header and payload. Maximum packet = 4 + 1020 + 2 = 1026
bytes ≈ 80 µs of bus at 12.9 MHz — that bounds everybody's waiting time, and
header + payload = 256 words is exactly two M4K (§12, decision 2).

The cycle numbers below are those of the model in `vm/vhdl/kbus/` (2026-09-19),
where every input is registered on the rising edge and every output launched
on the falling edge. That makes the round trip "I emit a byte → the other side
reacts → I can act on it" **4 cycles — exactly one word**, and the protocol is
built around that number.

- **Accept / busy.** After H3 the sender idles (VLD# high, FRAME# low). The
  destination, if the channel is open and it has room, pulls RDY# low — seen
  by the sender ~3 cycles after H3; the sender waits up to 16 (`T_ACCEPT`). If
  nobody answers it gives the bus back (a refused attempt costs ~25 cycles),
  and the refusing endpoint latches `{SRC, CHAN}` in its **KNOCK** register
  and interrupts its CPU. This is the transputer rendezvous: the sender keeps
  retrying with capped exponential back-off (16 → 4096 cycles) until the
  receiver is ready or software cancels. Constraint 7 is met: the bus is
  never held while a receiver sleeps, and nothing is dropped.
- **Flow control is per word.** RDY# high means "finish the word you are
  sending, then wait". Because the round trip is one word, a receiver needs
  storage for exactly **two words** — one completed and waiting for its
  consumer, one being assembled — and never more; the model counts overruns
  and the count stays 0. A consumer that is always ready (a FIFO with room)
  never makes RDY# move, so a streaming packet runs with no pauses. The
  unbuffered host can offer exactly this.
- **ACK is a signature, not a level.** From the first CRC byte until it has
  checked the CRC the receiver drives RDY# HIGH, and only then LOW for an
  acknowledge; the sender keeps FRAME# low after the CRC and wants to see high
  3 cycles in (`T_ACKHI`) and low 7 cycles in (`T_STATUS`). The first version
  sampled a level, and the bench found the hole: a receiver that has lost
  count — a damaged LEN byte, a missed byte — is still in its data phase,
  where RDY# low means "ready", and that was taken for an ACK: a packet lost
  in silence. With the signature such a receiver fails the first sample. The
  two sample points have a measured 4-cycle window. After an ACK the packet is
  received, CRC good, queued. Otherwise the sender retries the same SEQ; the receiver
  discards a SEQ it has already taken (duplicate suppression: hardware on the
  cards, the driver on the host). Broadcasts are unacknowledged (not in the
  model yet).
- **Every wait is a counter.** No accept after a header: 16 cycles. RDY# high
  or VLD# high (the host CPU took an interrupt in the middle of a WMV) for 1024
  cycles mid-packet (`T_STALL`; 64 until 2026-10-25, when the host's
  unbuffered transmitter tripped it on ~half its full packets; receivers wait
  4 x `T_STALL`): the sender gives up, FRAME# rises early and the receiver
  drops what it has. A packet that overstays the arbiter's watchdog has its
  grant withdrawn, and a sender aborts on that too. A receiver whose sender
  vanishes, and a sender whose receiver vanishes, both time out. A dead node
  cannot hang the bus — each of these is a scenario of the testbench.
- **Cost.** A packet occupies the bus for 17 + 4·LEN cycles, measured (header
  4, accept ~3, CRC 2, acknowledge ~8): 21 cycles = 1.6 µs for one word, 1037
  = 80 µs for the maximum. Between packets the wires float for 8–9 cycles
  (different owners) or ~22 (the same owner). A 64 KB frame = 63 packets ≈
  5.2 ms.
- **No cycle alignment between nodes is assumed.** A node whose clock is more
  than half a cycle late simply appears one cycle later to the others, and
  everything still works (tested). The only electrical requirement is that
  transitions stay out of each receiver's setup/hold window — so the bus
  clock needs no phase trimming.
- Per-endpoint counters: packets, busy refusals, CRC errors, timeouts,
  retries. They are the instrument that says whether 25.8 MHz is safe.

## 7. Arbitration

Central, in the host: it is always present, it owns the clock, and a 4-way
round-robin arbiter is ~40 LE. **Arbiter and clock source are a role, not a
property of the host**: a separate small entity enabled by a generic
(`BUS_MASTER`) in the one endpoint design, so any node can take the role.
In the machine the host has it; on the bench a Gowin board has it, and two
Gowin boards talk with no OneChipBook present. REQ/GNT pairs cost 6 contacts and give
geographic addressing for free. Rejected: SCSI-style self-arbitration on the
data lines (no pins, but open-drain rise times cost cycles and it is subtle),
token passing (token-loss recovery), time slots (adds latency to everything).
Worst-case wait for the bus = three maximum packets ≈ 0.25 ms; a small message
costs 21 cycles ≈ 1.6 µs of wire time plus the 8–22 idle cycles between packets. The `urgent` flag and a two-level
priority in the arbiter are left for when audio underruns say they are needed.

## 8. The communication module (what a CPU sees)

The **same register model on every node**, so one Modula-2 driver serves all
four machines; only the amount of buffering behind it differs.

As built in `vm/vhdl/kbus/rtl/kbus_regs.vhdl` (2026-09-19), ten registers (nine
until TXABT, 2026-10-25) and a data window, plus the host's two of
`kbus_txfill`:

| register | |
|---|---|
| 0 `ID` r | node, which buffers exist, bus master, separate CPU clock, version |
| 1 `STAT` r | TX_BUSY, TX_DONE, TX_RESULT (ok / refused / NAK / abort), RX_PKT, RX_VALID, RX_DONE, RX_OK, KNOCK, ARM, MISUSE, attempts used, words left to read |
| 2 `CTL` rw | interrupt enables (TX, RX, KNOCK), ARM, CANCEL |
| 3 `ACK` w | write 1 to clear TX_DONE / RX_PKT (frees the receiver) / KNOCK / MISUSE |
| 4 `CHMASK` rw | bit i opens channels 16i..16i+15 for reception (channel protection) |
| 5 `KNOCK` r | source and channel of the last refused header, bitmap by source |
| 6 `TXHDR` w | the header word = start a packet |
| 7 `RXHDR` r | header of the packet being / having been received |
| 8 `ERRCNT` rw | CRC errors, aborted receptions, failed transmissions, overruns |
| 9 `TXABT` r | why the transmitter aborted since the last TXHDR: no word from the producer, receiver held RDY#, grant withdrawn, cancelled; payload words still unsent; abort count (ID version 2, 2026-10-25) |
| A `TXDMA` rw | **host only** (`kbus_txfill`, 2026-11-23; the line port 2026-11-24): write bits 22..0 the source word address, 30..23 the length — after `TXHDR`, the fill engine reads the words from the SDRAM itself and writes them into the window; read: bits 31..24 = DAh (present), bit 0 busy, bits 15..8 words left, bit 16 the staging window open |
| B `STGWIN` rw | **host only**: bit 0 opens the staging window — the SDRAM above RAM_TOP (7F0000h..7FEFFFh less the bus window at 7F4000h) becomes real, uncached memory, which is the only kind the fill may read (the write-back cache has no flush); closed at reset so the boot-time probe still finds RAM_TOP |
| window | every address aliases it: a write is a payload word out, a read a payload word in, so **one WMV moves a payload** |

One driver algorithm serves every node (the testbench runs exactly one): *send*
= wait TX_BUSY = 0, write TXHDR, write LEN words to the window, wait TX_DONE,
read the result, CANCEL if it never comes; *receive* = (unbuffered: on KNOCK
set ARM and wait for RX_PKT) read RXHDR, read LEN words, wait RX_DONE, keep
them only if RX_OK, ACK, ARM again. The hardware refuses to pass a driver's
mistakes on to the wire (MISUSE), and no access can wait for ever — a wedged
bus gives the CPU back after 2^15 cycles.

On the host (in `OneChipBook.vhdl` since 2026-09-19, behind the generic
`WITH_KBUS` — the entity's default off = no logic and every slot pin hi-Z;
`OneChipBookTop.vhdl` sets it on since 2026-10-24):

| what | where |
|---|---|
| the ten registers + kbus_txfill's two | I/O page offsets 0E0h–0E9h (the node) and 0EAh TXDMA / 0EBh STGWIN = words 7FF0E0h–7FF0EBh (the decode takes 0E0h–0EFh) |
| the data window | 7F4000h–7F4FFFh, every address the same register — inside the uncached hole above RAM, clear of 7F0000h, which `memory_top()` probes |
| interrupt | line 3 = **trap 13h** (the last free line then; `int3` in `Kronos.mkas`) — since 2026-11-23 the core has a fifth line (`NINT` 5), the video VIRQ = trap 14h (GPU.md 9) |
| acknowledge | the node's own: a header or payload write is held until the engine has taken it, which the one-cycle `io_ack` of the I/O page cannot do |
| configuration | node 0, bus clock = clk / 2 on FPGA 144, arbiter inside, 256-word receive buffer, 256-word transmit buffer since 2026-11-23 (unbuffered, a WMV pacing it, until then), filled by `kbus_txfill`'s DMA from the staging window since the same night, through the SDRAM controller's line port since 2026-11-24 (a DOOM frame 9 ms over the bus, the CPU out of the loop; GPU.md 7) |
| pins | §5b as wired on the internal carrier (`kronos_onechip.qsf` xb_*: VLD# on 175 since 2026-10-24, GNT3# on 156 since 2026-11-22), weak pull-ups on; proven by the beacon (2026-10-24) and walking-zero (2026-11-22, 28/28) checks |

- **Host endpoint — measured, and it is NOT 350–400 LE.** Quartus 11.0, the
  host's node alone on the EP1C12 (`vm/vhdl/kbus/fit/fit_host.sh`): **867 LE
  with no buffers** (engine 514, registers 287, arbiter 64), **865 LE + 2 M4K
  with a receive buffer**, 1053 LE + 4 M4K with both buffers. Against 763 LE
  and 0 M4K free it does not fit as the FPGA stands. Two things follow:
  (1) the receive buffer costs no logic at all, so the host's configuration is
  *receive buffered, transmit unbuffered* — no rendezvous (which the soak shows
  costing a quarter more bus frames), one interrupt per good packet, and a WMV
  still paces the transmitter; (2) the host has to give something up first:
  the bus bring-up bitstream drops `vga_console` (796 LE, 26 M4K — serial
  console only, no 20K needed), and the final machine gets the same room from
  the video return path (§9a). Smaller change for a build that keeps the
  screen: `perf_report` (149 LE) and `suspend_ctrl` (71 LE) out, the 5 M4K
  from re-slicing the text RAM in — that fits, but leaves the chip ~99 % full.
  **Measured the same day — four full host compiles in a scratch copy
  (baseline reproduces the September report exactly):**

  | host variant | LE | free | M4K | CPU Fmax (needs 25.77) |
  |---|---|---|---|---|
  | as it is today | 11,297 | 763 | 52 | 27.66 MHz |
  | text RAM re-sliced (`max_depth` 512 on `tram`) | 11,307 | 753 | 49 | 27.67 MHz |
  | + performance instrumentation out | 10,969 | 1,091 | 49 | 28.16 MHz |
  | + panic capture out | **10,233** | **1,827** | 49 | 26.63 MHz |

  The re-slice works in Quartus 11.0: the text RAM drops from 18 to 13 M4Ks
  (the fitter then relaxes the microcode ROM from 16 to 18 for timing, so 3
  are idle now and 5 can be had). The performance instrumentation (counters +
  `perf_report` + LED view) is 338 LE. The **panic capture — 64 bytes held in
  plain registers and read out on the LEDs through the DIP switches, from the
  days when the board had no working serial console — is 736 LE.** With both
  behind generics (default off) the host has room for the bus node with a
  receive buffer (865 LE + 2 M4K) and ends up LESS full than today (~92 %),
  screen and all; even both buffers fit. The worst path is the same
  CPU-internal one (data cache → ALU) in every variant, slack positive
  throughout. The change was tested as a patch in scratch copies first and
  applied to the host sources later the same day (`WITH_PERF`, `WITH_PANIC`,
  both set to false in `OneChipBookTop.vhdl`). What goes with it: the LED
  dump of a panic (the panic LED stays).
  **And with the node inside the real host** (`WITH_KBUS => true`, 256-word
  receive buffer, transmit unbuffered; full compile in a scratch copy):
  **11,114 LE = 946 free (92 %, against 94 % in September), 51 M4K of 52, CPU
  Fmax 28.54 MHz** (3.77 ns slack at 25.77 — better than before the change),
  pixel clock 70.96 MHz, no critical warnings. The node itself: 844 LE + 2
  M4K (engine 473, registers 307, arbiter 64). With the switch off the build
  is identical to the trimmed one (10,233 LE), so the code can sit in the tree
  at no cost. The step that could have vetoed the design has passed.
  Without buffers, transmit is held-write and receive is a **rendezvous**
  (refuse, knock interrupt, ARM, the sender's retry lands, the CPU drains at
  bus pace) — built, tested, and kept as the fallback.
  *To check in the microcode before relying on it:* that an interrupted WMV
  resumes and does not re-read a word from an aliasing window.
- **Card endpoint (Gowin, ~600–800 LUT + BSRAM).** Async FIFOs between the
  bus clock and the core clock; TX and RX packet queues in BSRAM, so the
  card's CPU never paces the bus; duplicate suppression, auto-retry, and the
  **hardware-served channels** below.

**Channels.** 0–15 are served by the card's hardware with no CPU involved,
16–255 are software queues. *As built 2026-11-23:* `kbus_regs` has the generic
`HW_CHANS` (bit i = channel i); a good packet on one of those channels never
raises RX_PKT or interrupts but surfaces on `hw_pkt`/`hw_hdr`, is read out of
the receive buffer through `hw_raddr`/`hw_q` and freed with `hw_free` (buffered
receivers only; the host's mask is empty). The 20K serves channels 2 and 4 this
way — its GPU's DMA path into the SDRAM (GPU.md 7). Software channels today:
1 = IP (`kbusd`), 3 = GPU commands (`gpud`), **5 = the console terminal**
(`SIOkbus`/`TT2KB` on the card, `kterm` on the host; kbusd's third device
`kbi1` is that channel's own receive ring and DROPS when full instead of
refusing, so an unread terminal never stalls the bus — 2026-11-24, kbus
README), **6 = the clock** (inside kbusd: a card asks node 0 at start, the
host answers with its Time.time(), the card sets its OS clock and its
bitstream's soft clock, the settable time of day behind io2 gettime that
XD.doio plants on every disk access — a card has no RTC), **7 = the IGD480
palette** (inside kbusd, 2026-11-24, GPU.md 13: the card's kbusd polls its
igd_regs' PALSTAT every tick and sends the 16 PALET words to node 0 when one
was written; the host's kbusd decodes the nibbles through the driver's
`ptrans` and loads entries 0..15 of its palette RAM — the colours live where
the pixels are turned into light; since 2026-11-27 also the 256-colour
mailbox at the card's word 1B7F00h — magic "PAL8", a sequence number, 768 RGB
bytes — sent as one 192-word packet when its sequence changes, loaded by the
host into all 256 entries: DOOM's palette), 16.. = tests.

*The plan of 2026-09-19. As built (2026-12): channel 0 / remote boot NOT
built; 1 = IP (kbusd + kbnet, software, node N = 10.0.0.(N+1)); 2 and 4 = the
20K's GPU DMA (hardware, `gpu_dma`); 3 = gpud; 5 = the console terminal (+
kterm's mouse and screen words); 6 = the clock; 7 = the palette; 16.. =
tests. The trace buffer below is not built (the passive sniffer
`vm/vhdl/kbus/boards/sniff/` is a separate bitstream).*

| channel | served by | |
|---|---|---|
| 0 `CTRL` | every card | WRITE(addr, words) / READ(addr, n → reply) into the card's memory and endpoint registers by DMA; CPU reset/halt/release; identity ROM. Accepted from node 0 only unless the card's OS opens it. **This is remote boot** (host writes SYSTEM.BOOT, releases the CPU), remote debug of a dead card, and discovery (READ identity from ids 1..15; refused = absent). |
| 1–15 | per card, direction 4 | G: framebuffer write `{offset, pixels}` straight into BSRAM, palette/flip registers. S: PCM stream FIFO, mixer commands. |
| 16 `NET` | software | a `netdrv` link driver: IP between cores with the stack of direction 1 (rpc/nfs are already in the tree — a remote disk candidate). |
| 17.. | software | native channels: `send(node, chan, buf, len)`, a receive queue with a signal per channel — the 1986 "queues with synchronisation". Direction 5 owns the API. |

The host has no hardware-served channels: there it is all software, and no
node can reach into host memory. G additionally gets a **promiscuous trace
buffer** (header + timestamp of every packet into a BSRAM ring) — a logic
analyser that is always connected, for a project whose standing lesson is
"capture, don't infer".

## 9. Reset and boot

`RST#` (contact 15, also FN+R) resets every endpoint and every card CPU. The
Gowin parts configure from their own flash. A card's CPU then either boots
from its own microSD (9K and 20K can) or, built with `BOOT_HOLD`, stays in
reset until the host has loaded it through channel 0. The 25K boots from the
microSD PMOD like the others (decided 2026-09-19), so remote boot and a
remote disk are conveniences, not requirements. Channel 0 stays in every card
anyway: it is the debug path into a card whose CPU is dead, and it costs a
few hundred LUT where LUTs are plentiful.

### 9a. The video return path (proposed 2026-09-19 — NOT part of the bus)

**2026-10-26: the current design is `doc/GPU.md`.** Of this section the
architecture stands; the 20K pin table below is superseded by GPU.md 10 (pad
48 carries `VLD#` since 2026-10-24, pads 52/53 are configuration pins, the
HDMI connector is gone so pads 33-40 are free IO), and the 20K now carries the
AUDIO as well — the 9K left the plan. PCLK leaves the card from CLKOUTP at
a measured phase (202.5° from 2026-11-22, 315° since 2026-11-30 for the
sound's framing, GPU.md 3/8). The text below is kept as written.

The user's plan: move all video to the 20K and spend the Cyclone's freed block
RAM on a bigger cache and on bus buffers. What stands in the way is a fact of
the motherboard: **the laptop's LCD and its VGA connector are both fed from
the Cyclone's own VGA pins** (18-bit 6:6:6 resistor DAC, FPGA 77-104; FN+1
only switches which of the two shows them). The 20K's HDMI reaches an external
monitor and nothing else. So a picture made in the 20K gets onto the
OneChipBook's screen only by coming **back through the slot, into the Cyclone
and out of its VGA pins**. Frames cannot come back over the packet bus (the
Cyclone has no RAM for a framebuffer, and that is the opposite of freeing it);
they come back as *video*:

```
 host CPU ─ console bytes ─► CON_TX (1 wire) ─────────► 20K: vga_console (moved as is)
                                                          + framebuffer + HDMI
 Cyclone VGA pins ◄─ palette RAM 256x18 (1 M4K) ◄─ VD[7:0], HS, VS, PCLK ◄─┘
   │                 + 12 registers, ~30 LE          one-way, card → host
   └─► LCD scaler / VGA connector
```

- `vga_console.vhdl` is already the right shape: a console byte stream in,
  hsync/vsync/rgb out, escapes interpreted inside. It moves to the 20K
  unchanged (M4K → BSRAM); the host keeps only the byte tap, sent over one
  dedicated wire (a ~30 LE serial transmitter) so the console works with no
  bus driver and no OS.
- Video bundle, card → host: `PCLK` on contact 8 (DPCLK5, a dedicated clock
  input kept for exactly this), `HS`, `VS`, `VD[7:0]`. **One format, always:
  1024x768@60, the panel's native mode with today's totals (1344 x 806), PCLK
  65 MHz** (user's requirement, 2026-09-19: full resolution, as now; an
  earlier draft had a 640x480 graphics mode — dropped). Every pixel is an
  8-bit palette index looked up in a 256x18 palette RAM in the Cyclone
  (4608 bits = exactly one M4K); the host has no modes and no scaler.
  11 contacts + `CON_TX` = 12.
- What the content does to the wires: text console = only VD0 toggles at
  65 MHz; DOOM = the 20K scales 320x200 to the full screen and holds each
  source pixel ~3 clocks, so the eight lines toggle at ≤ ~22 MHz; full-
  resolution 256-colour graphics = eight lines at up to 65 MHz, the hard
  case — it fails as sparkle on fine detail, not as a dead machine, and a
  worst-case pattern from the 20K proves it before anything relies on it.
- On the 20K (direction 4): a 1024x768x8 framebuffer is 786 KB → the
  in-package 8 MB SDRAM with a line-buffered scanout (47 MB/s), not BSRAM;
  DOOM may keep its 64 KB BSRAM frame + scaler. A full-screen redraw over the
  bus is ~76 ms from the host (10 MB/s), so fill/copy/scroll/text commands in
  the 20K matter, and this is the first real customer for DDR payload (§4a).
  Pixel clock: 27 MHz x 12/5 = 64.8 MHz (-0.3 %) from the rPLL, or exactly
  65 MHz from the on-board MS5351; the totals must match, the rate need not.
- The direction is the friendly one: the 100 Ω sits at the receiving pin
  (RC ≈ 1 ns) and only 2-3 lines toggle at 65 MHz. It is still the fastest
  signal in the machine by 5x — prove it first with a `vga_probe`-class
  bitstream pair before anything depends on it.
- **Gain on the host: 26 M4K → 25, and ~770 LE** (763 free becomes ~1500):
  packet buffers, a cache several times larger, easier timing closure.
  Expect single-digit per cent on dhrystone (the August cache model: the
  misses are conflict misses; size alone does not raise the ceiling), more on
  big programs; unmeasured.
- **Price:** the laptop's screen then depends on the 20K being powered,
  configured and wired (UART console remains; add a ~100 LE "no video card"
  fallback pattern when PCLK is absent). 20K pins: bus 15 + video 11 + CON_TX
  1 = 27 of its 34 header IO — **it fits, see the pin plan below**. Slot
  contacts: 18 bus + 12 video + 6 JTAG = 36 of 41.
- ~~Unknown: whether the panel's scaler accepts 640x480~~ — gone: the mode
  never changes. Remaining unknown: eight lines at 65 MHz across the slot.

**The 20K's header, worked out 2026-09-19.** Sources: the Gowin IDE's own
package table (`IDE/data/device/GW2AR-18C/QFN88.json`: bank and clock
function of every pin), Sipeed's example constraints (`TangNano-20K-example`:
HDMI on 33-40 declared `BANK_VCCIO=3.3`, the I2S amplifier on 51/54/55/56,
the LCD connector on 27-42/48/77, NESTang using 52/53 and 30/31 as plain
GPIO next to live HDMI), the LiteX platform file (header order), and the
schematic note of 2026-09-10 (bank 4/5 VCCIO = two ME6211C33 = 3.3 V LDOs).
**Every header pin is 3.3 V**; the "LVCMOS18" on 25/26 in LiteX is not a bank
voltage.

| FPGA pins | bank | also wired to | use |
|---|---|---|---|
| **77** | 1 | GCLKT_1 (LCD clock, connector empty) | `BCLK` in |
| 76, 75, 74 | 1 | — | `FRAME#`, `VLD#`, `RDY#` |
| 73, 72, 71, 27, 28, 29, 30, 31 | 1, 5 | (LCD connector, empty) | `BD0..BD7` |
| 41, 42, 86 | 4, 0 | — | `REQ#`, `GNT#`, `RST#` |
| **48**, **49** | 3 | — | `PCLK` out, `VD0` out — the two 65 MHz signals on the last clean pins |
| 54, 55 | 3 | I2S amp DIN, WS | `HS`, `VS` out |
| 56, 15, 16, 17, 18, 19, 20 | 3, 6 | I2S amp BCK; LEDs (they glow; their series resistors isolate them) | `VD1..VD7` out — static in text, ≤ 22 MHz in DOOM, up to 65 MHz in full-resolution graphics |
| 53 | 3 | HDMI DDC SDA | `CON_TX` in |
| 51, 52, 25, 26, 79, 80, 85 | | amp enable, DDC SCL, CEC, HPD, WS2812, SD DAT2/1 | spare — 51 held low; avoid 25/26 with a monitor attached |

All 15 bus pins, which are bidirectional and carry the protocol, sit on clean
pins; the lightly loaded pins carry only outputs. No speaker on the 20K (its
amp pins are in use — sound is the 9K's job). *(2026-10-26: sound is the 20K's
after all — a sigma-delta bit on one pad into the slot's Audio-L contact 49,
the module's own amplifier muted; GPU.md 8. Since 2026-11-30 the sound
travels inside the video stream to the laptop's own DACs instead; the
contact-49 analog path is an unbuilt fallback.)*

**The 25K's PMODs, same source** (`GW5A-25A/MBGA121N.json`): every connector
has a clock-capable ball — j4 C11 (GCLKT_13, PMOD pin 4), j5 E11 (GCLKT_14,
pin 2) and L5 (GCLKT_3, pin 4), j6 H5 (GCLKT_2, pin 4) — so `BCLK` can enter
on any of them and the SD module may stay in whichever connector it is in.
j6 is one bank (1), j4/j5 mix banks 6, 7 and 1; all 3.3 V on the Dock.

Sequencing: this needs the 20K brought up and a carrier, so **the bus does not
wait for it**. The endpoint is written with a `BUFFERED` generic; M4Ks come
first from re-slicing the text RAM (§12, decision 2b), later from removing
the console. Direction 3 reserves the 12 contacts now so the carrier is built
once; direction 4 owns the work.

## 10. Order of work

1. ~~BFM + GHDL testbench~~ — **DONE 2026-09-19, `vm/vhdl/kbus/`**
   (`bash sim/run_kbus.sh`, ~40 s then; ~7 min today with the later benches): the protocol engine and the arbiter as
   synthesizable VHDL-93, three nodes on modelled wires, 18 scenarios covering
   every failure path of §6, under four delay/skew sets and a 1500-packet
   soak. The bench is proven able to fail (a setup-window violation, a rogue
   driver, and seven mutants of the RTL are all caught); three ownership
   rules turned out to be pure margin and are kept as such (README there).
   **Register layer DONE the same day** (`kbus_regs`, `kbus_node`): one
   register map for all nodes, optional packet buffers, hardware retry with
   back-off, CANCEL, separate CPU clock on the cards; a second bench runs
   three CPUs with one driver (11 scenarios, 3 host configurations); 19
   mutants must die. Still to write: the hardware-served channels, broadcast,
   multi-packet queues on the cards.
2. ~~Fit-only build~~ — **DONE 2026-09-19.** The node alone measured 865 LE +
   2 M4K against 763 LE + 0 M4K free, which forced a look at the host: 1,074
   LE of bring-up scaffolding and 5 M4Ks of loose packing were found and put
   behind switches (§8). With that, the node sits inside `OneChipBook.vhdl`
   (generic `WITH_KBUS`, default off) and the full host closes at 28.5 MHz
   with 946 LE to spare. Nothing flashed; the pin table it uses is still
   only proposed (direction 3).
3. **Bench link between Gowin boards** — *the bitstreams exist (2026-09-20);
   the 9K `card1` bench was confirmed alive on silicon the same day (its
   report line at 115200, counters zero with no partner). On 2026-10-24 the
   user chose to go straight to the slot: the 20K is soldered on the internal
   carrier, wiring per §5b, self-test `boards/wirecheck/`.* `vm/vhdl/kbus/boards/build_bench.sh <board>
   <role> [slow]` builds a CPU-less bench node (bus node + exerciser + serial
   report) for the Tang Nano 20K, the 9K and the Primer 25K, as master or as
   card 1 / 2, at ~13 MHz or ~1 MHz; all three build and close timing
   (~1750 LUT). Simulated first: two such tops and a CPU-driven node on one
   set of wires exchange ~290 packets with no error, the exerciser notices a
   falsified word, and three mutants of it die. To do on the bench: ribbon per
   §5a (15 signals + grounds, 47 Ω in series on each card), master `slow`
   first under the analyser, then at speed, then overnight: every board's
   UART line must show T and R climbing and F, B, M, D, X at zero. Once a
   Kronos runs on one of the boards, the same exerciser on the other is its
   test partner.
4. Host + one proven card on the external slot: beacon self-test, channel-0
   READ identity, then the error counters at 12.9 MHz overnight — now the only
   unknowns are the host endpoint and the slot's electrics.
5. Channel 0 boot of a card from the host; then the carrier with all three.

**Status 2026-12:** steps 1-3 done; step 4 done on the INTERNAL slot instead
(host + 20K, both running Excelsior and kbusd, 2026-10-25, in both flashes);
hardware-served channels built 2026-11-23 (`HW_CHANS`, the 20K's channels
2/4); the host's transmit buffer + DMA fill 2026-11-23/24. Not built: step 5
(channel-0 boot), broadcast, multi-packet queues; neither the 25K nor the 9K
is on the bus.

## 11. Historical note — the buses of the original Kronos

Source: the 1991 architecture manual in this repository,
`excelsior/src/users/filippov/doc/ar1.doc` (the family table and the
paragraph after it), and kronos.ru `/literature/processors`,
`/literature/multiprocessorsystem`.

| | Kronos 2.2 | Kronos 2.5 | Kronos 2.6 |
|---|---|---|---|
| form factor, boards | Elektronika-60, 1 | Intel (Multibus), 2 | Euromechanics E2, 4 in the minimum set |
| bus | **Q-bus 22** | **Multibus-1** | **own local bus** |
| bus data width | **16** (multiplexed with the 22-bit address) | **16** (20/24-bit address) | **32**, synchronous |
| memory | all on the bus, 4 MB | **0.5-2 MB local at 32 bits**, up to 1 MB more on Multibus | local boards, 8 GB addressable |
| clock, stack ops/s | 4 MHz, 0.6 M | 3 MHz, 1 M | 3 MHz, 1.5 M |

- On the 2.2 the machine word was twice the bus: "Поскольку шина
  16-разрядная, доступ к слову данных в памяти происходит за два обращения по
  шине Q-bus 22" — every 32-bit word cost two bus cycles. That is why the 2.5
  moved memory onto the processor boards and kept the 16-bit Multibus for
  devices only, and why the 2.6 got a 32-bit local bus.
- On the 2.6 "сам процессор не зависит от конкретной шины ввода/вывода.
  Настройка на конкретную шину производится с помощью соответствующего
  адаптера", and the boards one could add to the local bus included an
  **"адаптер межпроцессорной связи"** — an interprocessor link adapter — next
  to memory, LAN, disk, a separate code memory and a bitmap display.
- The multiprocessor Kronos-P2.5 (1986) = processor module + communication
  module on a local bus, ~0.5 MB local RAM at 200 ns; the system bus behind
  the communication module is deliberately not fixed ("предполагается
  разработать несколько различных модулей связи для ... систем с различными
  шинами"); modules interact only through **channels** — queues with
  priorities, timeouts and access protection.

What carries over: the original answer to "the word is wider than the shared
bus" was never a wider shared bus — it was **local memory at full width and a
narrow shared bus that carries only I/O and interprocessor traffic**, behind
an adapter that hides the wires from the processor. This design is the same
shape one step further: 32-bit local RAM on every node, an 8-bit shared bus
(four beats per word, where the 2.2 paid two cycles for every memory access
and we pay them only for messages), and a communication module (§8) whose
CPU-side registers do not depend on the wires (§3).

## 12. Decisions for the user

1. ~~B (8-bit packet bus) — yes?~~ **DECIDED by the user 2026-09-19: the
   shared packet bus (B).** C stays the documented fallback if multi-drop
   signal integrity fails.
2. **Host receive buffer: none, or 2 M4K?** None costs nothing and works
   (rendezvous), but every message to the host then costs a refused attempt,
   a knock interrupt and a retry, and the host CPU paces the bus while it
   drains. Two M4K = one whole packet landed and acknowledged at wire speed,
   one interrupt, the bus never waits for the host. Where the blocks come
   from — **SETTLED by measurement 2026-09-19: (b) works (18 → 13 M4Ks, +10 LE,
   timing unchanged), the TLB stays at 512** —: (a) the TLB, 512 → 256 entries, frees 2 but costs CPU speed that
   must be measured (≥ 8 dhrystone runs); **(b) found 2026-09-19: the VGA text
   RAM (6400 x 9 = 57,600 bits) occupies 18 M4K because Quartus built it as
   nine 1-bit planes of two 4096-deep blocks; 512-deep slicing (`max_depth`
   attribute on `tram` in `vga_console.vhdl`) needs 13 → 5 M4K freed at no
   CPU cost**, for ~60 LE of output mux. To be confirmed by the fit-only
   build of §10 step 2; if it holds, the host gets RX 2 + TX 2 M4K and the
   TLB is left alone.
   **The user's direction (2026-09-19): buffers yes, and the long-term source
   is moving all video to the 20K (§9a), which frees 25 M4K for buffers AND a
   bigger cache.** Staged: `BUFFERED` generic now, (b) first, §9a later.
3. **DECIDED by the user 2026-09-19: the resistors go in** — (i) series
   resistors and (iii) pull-ups. (ii) the clock buffer stays a socket with a
   bypass jumper until a card sits in the slot and the oscilloscope has seen
   BCLK. (The user asked whether the 1N5822 power diodes could do job (ii):
   no — a diode has no gain, so it cannot turn a slow edge into a fast one,
   and a 3 A Schottky hangs hundreds of pF on the line.) Shopping list, all
   through-hole: 47 Ω x 12 per card (8 BD + FRAME# VLD# RDY# REQ#; +2 on a
   `BUS_MASTER` bench board for BCLK and GNT#) — discrete, or two DIP-16
   isolated networks (Bourns 4116R-1-470) per card; 10 k x 4 per card, or one
   bussed SIP-5 (4605X-101-103); per carrier one DIP-14 socket + 100 nF (the
   chip: SN74AHC14N is not obtainable locally — **first try the FPGA's own
   input hysteresis on the BCLK pin (`HYSTERESIS=HIGH` in the .cst), which
   costs nothing**; if a chip is still wanted: 74AC14 in DIP, or 74LVC1G17 /
   74LVC1G14 / 74AHC1G14 in SOT-23-5 or 74LVC14 / 74AHC14 / 74VHC14 in SOIC-14
   on an adapter; NOT 74HC14 (15-30 ns at 3.3 V eats the card → host margin),
   NOT 74HCT14 / 74ACT14 (need 5 V), NOT CD40106); 2x13 shrouded box headers for the ribbon; 2x6 right-angle male
   headers x2 for the 25K's PMOD adapter. The host side needs nothing: the
   motherboard already has 100 Ω per pin. The original question was:
   *Carrier parts — acceptable on the perfboard?* In order of importance:
   (i) 33–47 Ω in series on the 12 bidirectional lines of every card (two
   DIP-16 isolated resistor networks) — protects pins of modules that cannot
   be repaired while the ownership logic is young, and damps the unterminated
   line; (ii) a Schmitt clock buffer per carrier (through-hole: SN74AHC14N,
   two gates in series; 74HC is too slow) — needed only where BCLK arrives
   through the host's 100 Ω, not on the Gowin-to-Gowin bench link; fit a
   socket with a bypass jumper and decide by the oscilloscope; (iii) 4.7–10 k
   pull-ups on the four idle-high lines (one SIP network) — the FPGAs' weak
   pull-ups probably suffice because owners drive high before releasing.
4. ~~The 25K boots over the bus, or gets a PMOD SD module~~ — **RESOLVED
   2026-09-19: the user has the PMOD-TF CARD v2; X is self-contained**, one
   PMOD for the SD, two for the bus, one signal spare. This also fixes the
   bus width at 8 bits for as long as the 25K is a node.

Open technical points, not decisions: PLL2's reference pin (if unwired, BCLK
is a plain sys/2 toggle in the pin's output register — sufficient for
opposite-edge sampling); ~~the 25K's GCLK-capable PMOD balls~~ and ~~the IO
voltage of the 20K's header pins 27–31~~ — both closed 2026-09-19, §9a; WMV
restart behaviour on aliasing
windows; byte order within a word.
