# Platforms for booting Excelsior OS — feasibility assessment

Two candidate boards are assessed here: the **Tang Nano 20K** (first) and the
**OneChipBook 1.2** (second, see bottom). Both clear the 9K's RAM wall; they trade
off toolchain effort vs. usability. A head-to-head comparison is at the end.

---

## Tang Nano 20K

**Date:** 2026-06-30
**Verdict:** **Plausible** — unlike the Tang Nano 9K, where it is *physically
impossible*. The 20K provides the bulk RAM the 9K fundamentally lacks. It becomes
a substantial but tractable engineering project,
not a hard-wall dead end.

## Why the 9K cannot (recap)

Booting the genuine Excelsior OS on the 9K is blocked by **one hard wall: RAM**
(see [STATUS.md](STATUS.md)):
- Booter requires **≥64 KB** RAM (`word 316 = 0x10000`); the 9K has 8 KB, ceiling
  ~58 KB even using every BSRAM block.
- The OS is a multi-user Unix-like system needing far more than any 9K BSRAM.

The disk is **not** a hard wall on the 9K — the board **does** have a microSD/TF
slot. This project simply never wrote an SD controller; it used a BSRAM stub disk
(all zeros). So the two-stage loader could in principle read the real `xd0.dsk`
from microSD on the 9K too — but it would still hit the 64 KB / OS-size RAM wall.
(There is also a separate software blocker: the genuine boot loops in the
warm-restart on the 9K, before any disk access — see "wall-by-wall" #4.)

## What the Tang Nano 20K provides

| Resource | Tang Nano 9K | Tang Nano 20K | Impact |
|---|---|---|---|
| FPGA | GW1NR-9 (8640 LUT4) | **GW2AR-18 (20736 LUT4)** | ~2.4× logic — room for memory + SD controllers |
| BSRAM | 468 Kbit | **828 Kbit** | ~1.8× on-chip RAM (caches, buffers) |
| **External RAM** | **none** | **64 Mbit (8 MB) SDRAM, 32-bit** | **THE decisive difference — clears the 64 KB floor and OS-size wall** |
| Disk | microSD slot (project used a BSRAM stub) | microSD slot | Same on both — needs an SD controller either way; not a differentiator |
| Display / IO | ST7789 LCD, UART | HDMI + RGB LCD + UART | Console/output options |
| Flash | 32 Mbit (config only) | 64 Mbit QSPI NOR | Optional storage |

The board is explicitly marketed running **RISC-V Linux** and NES emulators off
its SDRAM — i.e. it is designed to host a real OS-scale workload. Excelsior (a
late-1980s Kronos Unix-like OS that ran on workstations with 256 KB–2 MB) fits
comfortably in 8 MB.

## Wall-by-wall: does the 20K clear them?

1. **64 KB memory floor + OS size** → **CLEARED, and this is the whole point.**
   8 MB SDRAM is ~125× the floor. This is the *only* wall that is fundamental to
   the 9K hardware, and the 20K is the answer to it.
2. **Real disk (2-stage loader)** → solvable on **both** boards: each has a
   microSD slot, so an SD controller can serve the actual `xd0.dsk` sectors to the
   booter's ATA reads. Not a 20K-specific advantage — just unimplemented on the 9K.
3. **Gowin data-cache corruption** (the bug we had to bypass on the 9K) → **likely
   resolved.** It was specific to how the GW1NR-9 maps the cache BSRAM; the
   GW2A-18 is a different family and may synthesise the cache correctly. Must be
   re-verified, but the bypass (read straight from RAM) remains a safe fallback.
4. **Warm-restart microcode loop** seen with the real boot descriptor → **unknown
   / needs investigation.** It may be an artefact of the 9K's cache-bypass timing
   or minimal environment rather than a true microcode bug; a working cache + real
   memory may avoid it. This is the main software risk.
5. **Booter expects a fuller Kronos environment** (MMU/traps/supervisor) → the
   Kronos core already implements these (they worked on the original Xilinx
   Spartan-3 reference); with real RAM + disk the environment is far closer to
   what the booter assumes.

## Engineering work required (the real cost)

This is **not** a recompile — it is a new bring-up, but along well-trodden paths:

1. **Port the design to GW2AR-18 / new Gowin project.** Mostly the same flow;
   re-check BSRAM/pROM primitive inference (the 9K had pROM/BSRAM latency quirks).
2. **SDRAM controller** (Wishbone → 8 MB SDRAM, with refresh + row/column timing).
   Open-source Gowin SDRAM controllers exist and are used by the 20K's
   RISC-V/retro-console projects — adapt one to the Kronos bus. SDRAM latency is
   variable, so the CPU's ack handshake (already made latency-tolerant here) and a
   working data cache matter for performance.
3. **SD card controller** (SPI or SD mode) to read `xd0.dsk` sectors, presented to
   the booter through the existing ATA-style `RAMDiskController` register
   interface (so the boot code is unchanged).
4. **Bring-up & debug**: confirm the cache works (or bypass), resolve the
   warm-restart path with real memory, then watch the genuine booter run its
   memory test → mount XD0 → load `SYSTEM.BOOT`.

## Risks / unknowns

- **Warm-restart loop** (#4 above) — could need real microcode debugging.
- **SDRAM controller correctness + latency** integration with the Kronos cache.
- **General bring-up effort** — realistically weeks, not hours; comparable to the
  effort that got the 9K to boot the stub.

## Bottom line

The Tang Nano 9K result is complete: **Kronos runs and boots a working booter** —
but the **full OS is physically out of reach** (no bulk RAM, no disk).

The 9K's one *physical* wall is **RAM** (8 KB, ~58 KB ceiling vs the 64 KB floor
and a far larger OS). The disk is not a wall — the 9K has a microSD slot too; it
was just never wired up. The **Tang Nano 20K removes the RAM wall with 8 MB
SDRAM** (and shares the microSD for the disk). Booting Excelsior OS on it is a
**credible, worthwhile project** — the remaining work is two memory/IO controllers
(SDRAM + SD) and a bring-up campaign, not an impossibility. It is the right next
platform if pursuing a real OS boot is the goal.

> Footnote: because the 9K *does* have microSD, a smaller milestone is reachable
> on the 9K itself — wire up an SD controller, read the real `xd0.dsk`, and let the
> genuine booter run far enough to print its real `<n>KB memory` / `too small
> memory` verdict — *if* the warm-restart loop is first resolved. It still cannot
> boot the OS (RAM), but it would exercise the real boot path on real disk data.

---

## OneChipBook 1.2

**Verdict:** **The strongest candidate for a genuinely *usable* Kronos/Excelsior
workstation.** It clears the RAM wall with room to spare AND brings the two things
every other board lacks out of the box — a real **keyboard** and a real
**display** — which matter enormously for an interactive multi-user OS. The cost
is a bigger **cross-vendor port** (Altera Cyclone / Quartus, not Gowin).

### What it is
A self-contained, battery-powered FPGA "laptop" (3D-printed case, mechanical
keyboard, screen, speakers) sold as a retro-computer platform — it ships running
**OneChipMSX** (a full MSX home computer in FPGA). So the board already has
*working HDL* for SDRAM, VGA, PS/2 keyboard and SD — reusable for a Kronos port.

| Resource | Spec | Relevance to Excelsior |
|---|---|---|
| FPGA | Altera **Cyclone EP1C12** (12,060 LEs) | Fits Kronos (~5-6 K LE core) + SDRAM/SD/VGA/PS2 controllers (~2.5 K LE) → ~8 K of 12 K |
| On-chip RAM | **239,616 bits** (52× M4K) | Microcode (2048×40 = 80 Kbit) + BootROM (16 Kbit) + caches (~64 Kbit) ≈ 160 Kbit → fits, main RAM goes to SDRAM |
| **External RAM** | **32 MB SDRAM** | **Clears the 64 KB floor and OS-size wall with a huge margin (4× the 20K)** |
| **Display** | **1024×768 VGA** (+ S-Video/CVBS) | A *real screen* — vs the 9K's 240×135 LCD |
| **Keyboard** | **PS/2 mechanical** | **Interactive input — essential to actually *use* a Unix-like OS** |
| Storage | **microSD (FAT16)** | Serve real `xd0.dsk` sectors |
| Misc | Type-C, Li battery (~5 h), stereo speakers | Portable, self-contained |

### Wall-by-wall
1. **RAM floor + OS size** → **CLEARED** (32 MB).
2. **Disk** → microSD present; needs an SD controller (the MSX core has one to reuse).
3. **Display + interactive use** → **uniquely strong**: VGA + keyboard make a real
   terminal. Kronos's console (currently mapped to the LCD) would retarget to VGA
   text; PS/2 feeds the keyboard device the OS expects.
4. **Gowin cache bug** → **does not apply** (different vendor). The cache may well
   synthesise correctly on Altera M4K; bypass remains a fallback.
5. **Warm-restart loop** → same software unknown as on any platform.

### Fit & effort
- **Logic & on-chip RAM: fits** (numbers above), with main RAM in SDRAM. Tighter
  than the 20K but sufficient.
- **Cross-vendor port is the real cost**: Quartus II 13.0sp1 (last to support
  Cyclone I, ~2013) instead of Gowin EDA; re-do the memory primitives for Altera
  **M4K** blocks (replacing GowinBlockRam/pROM). Precedented — the original Kronos
  targeted Xilinx Spartan-3, so it has already crossed vendors once.
- **Reusable board HDL**: SDRAM/VGA/PS2/SD controllers exist in the OneChipMSX
  core for this exact board — a big head start vs writing them from scratch.
- **Caveat:** niche Tindie product (limited availability); older FPGA.
- **Programming needs a USB Blaster (confirmed by the official Technical
  Reference, rev 1.01).** The board's "Firmware download port" is **Active Serial
  Programming** (Altera AS) — i.e. you write the onboard EPCS config flash with a
  **USB Blaster** (Altera or a ~$10 clone) in AS mode + Quartus II 13. There is no
  onboard USB-JTAG bridge (the USB-C port is charge-only, 5 V/2 A; the other USB
  port is a general FPGA IO port). Bitstream persists in the config flash; the
  Blaster is only needed to *write* a new one. Whether a Blaster is in the box is
  **not stated in the datasheet** (it's a technical reference, not a packing list)
  and AliExpress's AI-generated blurb ("no extra components required") is
  unreliable → **confirm with the seller.** Contrast: the Tang Nano boards program
  directly over USB-C, no dongle.
- **The Technical Reference is a real head-start for a port.** It gives the exact
  FPGA pin assignments: **VGA** HSYNC=75, VSYNC=74, RGB 6:6:6 (R=104/101/100/99/98/95,
  G=94/93/88/87/86/85, B=84/83/82/79/78/77); **PS/2 keyboard** CLK=68, DATA=67;
  stereo audio R=120-115, L=114-105; plus the system architecture (FPGA → RGB D/A →
  LCD/VGA toggle; PS/2 keyboard via an MCU OSD path, usable in parallel with an
  external PS/2 port). So the VGA console + keyboard input the Kronos port needs are
  fully documented — a meaningful de-risk for the display/keyboard work.

## Head-to-head

| | Tang Nano 20K | OneChipBook 1.2 |
|---|---|---|
| Clears RAM wall? | ✅ 8 MB SDRAM | ✅ **32 MB SDRAM** |
| Disk | microSD (write controller) | microSD (controller reusable from MSX core) |
| Display | tiny LCD / add HDMI | ✅ **1024×768 VGA built in** |
| Keyboard | none (add-on) | ✅ **PS/2 mechanical built in** |
| FPGA / logic | Gowin GW2AR-18, 20.7 K LUT, 828 Kbit | Altera Cyclone EP1C12, 12 K LE, 239 Kbit (tighter) |
| Toolchain | **Gowin (modern, already in use)** | Quartus II 13 (old, cross-vendor port) |
| Cache bug | may recur (Gowin family) | **N/A (Altera)** |
| Availability / cost | cheap, widely available | niche Tindie product |
| Form factor | bare dev board | **self-contained FPGA "laptop"** |

**Recommendation.** If the goal is the *least-effort path to a booting OS*, the
**Tang Nano 20K** wins — same Gowin toolchain already in use, cheap, well
supported. If the goal is a *usable Kronos workstation you can actually type at and
watch on a real screen* — the way Excelsior was meant to be used — the
**OneChipBook 1.2** is the more compelling target (32 MB RAM, VGA, keyboard,
reusable controllers), at the price of a one-time cross-vendor port to Altera.
Both are credible; neither hits a physical wall the way the 9K does.

## Performance outlook (both boards)

Performance is set by three things, in order of impact:

**1. Kronos is microcoded — inherently modest per instruction.** It's a stack
machine (Modula-2 oriented) whose M-code ops are sequenced by a 2048×40-bit
microcode ROM, so each instruction is several clock cycles. Our 9K boot ran at
~4-8 cycles per M-code instruction (with the cache bypassed and the 2-cycle ack).
No FPGA changes this ratio — it's a property of the core, not the silicon.

**2. Clock (Fmax).** The 9K runs at the 27 MHz crystal (it was never timing-
constrained, so there's headroom). Rough expectations for the *same* core:
- **Tang Nano 20K (GW2A-18, modern):** ~40-60 MHz realistic for the Kronos
  critical path (microcode-ROM → decode → ALU). Higher raw ceiling.
- **OneChipBook (Cyclone EP1C12, speed grade 8, ~2002):** ~30-45 MHz — an older,
  slower fabric. (For reference, its OneChipMSX core clocks its CPU in the tens of
  MHz.)
So ~1.5-2× the 9K's clock on both; the 20K a bit higher. Exact numbers need an
actual place-and-route with timing constraints.

**3. Memory — the dominant factor.** Both boards move main memory from fast on-
chip BSRAM to **external SDRAM**, which has high *latency* (row activate + CAS +
periodic refresh ≈ several cycles per random access). This is where the **caches
decide everything**:
- **Caches working** (I-cache + D-cache hit) → SDRAM latency is hidden; effective
  throughput stays near the core's ~4-8 cycles/instruction → **a few million
  M-code ops/s**.
- **Caches bypassed** (the 9K workaround, forced by the Gowin cache bug) → *every*
  fetch and load pays full SDRAM latency → roughly **2-4× slower**, memory-bound.

### Net estimate

| | clock | with caches | caches bypassed |
|---|---|---|---|
| Tang Nano 20K | ~40-60 MHz | several M ops/s | memory-bound (~½-⅓ of that) |
| OneChipBook 1.2 | ~30-45 MHz | several M ops/s | memory-bound |
| (original Kronos HW, ~1988) | ~10 MHz | ~1-2 M ops/s | — |

**Takeaways:**
- Both land in the **same ballpark — roughly original-Kronos-workstation class to
  a few times faster.** Excelsior was written for ~10 MHz Kronos hardware, so it
  would feel **usable and responsive**, not sluggish, on either.
- **The cache, not the clock, is the real performance lever.** Getting the data/
  instruction caches working on SDRAM matters far more than the ~10 MHz clock
  difference between the boards.
- On that score the **OneChipBook has an edge**: the Gowin cache-corruption bug we
  hit on the 9K *cannot* recur on Altera silicon, so the caches are more likely to
  work out of the box. On the **20K**, the same Gowin family means the cache may
  need fixing (or bypassing → the slower, memory-bound column) — though its higher
  clock partly offsets that.
- Raw clock favors the 20K; cache-working-out-of-the-box favors the OneChipBook.
  They roughly cancel — expect **comparable real-world speed**, both adequate for
  an interactive OS.

## Sources
- [Tang Nano 20K — Sipeed Wiki](https://wiki.sipeed.com/hardware/en/tang/tang-nano-20k/nano-20k.html)
- [Sipeed Tang Nano 20K product listing (GW2AR-18, 64 Mbit SDRAM, 828 K BSRAM, microSD)](https://www.amazon.com/GW2AR-18-Development-64Mbits-Computer-Console/dp/B0C5XJV83K)
- [Tang Nano 9K — Sipeed Wiki (confirms microSD/TF slot)](https://wiki.sipeed.com/hardware/en/tang/Tang-Nano-9K/Nano-9K.html)
- [OneChipBook 1.2 — Tindie (Cyclone EP1C12, 32 MB SDRAM, VGA, PS/2 keyboard, SD)](https://www.tindie.com/products/cycle/onechipbook-12-a-fpga-development-platform/)
- [CNX Software — Tang Nano 20K can simulate a RISC-V core, run Linux](https://www.cnx-software.com/2023/05/22/25-sipeed-tang-nano-20k-fpga-board-can-simulate-a-risc-v-core-run-linux-retro-games/)
