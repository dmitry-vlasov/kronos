# The Kronos GPU and sound card — the Tang Nano 20K — design

Written 2026-10-26 at the start of ROADMAP direction 4, step 2 ("GPU v1"),
from the decisions taken with the user that day. It supersedes the July 2026
card design (`vm/vhdl/tang9k_card/DESIGN.md`, removed from the tree, last at
git 286ef5a) and extends `doc/BUS.md` 9a (the video return path). The roadmap
holds the status; this file holds the design and its reasons. Sections marked
*provisional* are fixed when their step is built.

## 1. One card

The Tang Nano 20K on the internal-slot carrier is bus node 1, runs its own
Kronos core with Excelsior from its own microSD (direction 4 step 1, done
2026-10-25), and now also IS the machine's video card and its sound card.

**Decision 2026-10-26 (user):** the 9K does not join it in the bay — two
modules do not fit the space. Audio therefore moves onto the 20K; the 9K stays
a bench board (bus bench, its own Excelsior port). The Primer 25K on the
external slot is unchanged (a faster Kronos core, no display of its own).

Standing requirements (user): every card keeps a Kronos core with local RAM
(2026-09); the screen is always 1024x768, no 640x480 mode (2026-09-19); a
bitstream in a card's flash drives nothing on the bus before BCLK runs
(`kbus_alive`, 2026-10-25).

## 2. Inherited facts

- **The motherboard.** The laptop's panel and its VGA connector are both fed
  from the Cyclone's own VGA pins (18-bit resistor DAC, FPGA 74/75 syncs,
  77-104 RGB). A picture made in the 20K reaches a screen only by coming back
  through the slot into the Cyclone — BUS.md 9a. The 20K's HDMI connector was
  removed for height (2026-10-24); there is no other output.
- **One wire format, always**: 1024x768@60 with the VESA totals 1344 x 806
  (the console's; `vga_console.vhdl` tells why the totals matter), each pixel
  an 8-bit palette index. The host has no modes and no scaler.
- **The slot**: all IO 3.3 V with 100 R in series on the motherboard, two GND
  contacts (41/43), contact 8 = DPCLK5 (FPGA 131, a dedicated clock input),
  contact 49 = Audio-L, the laptop's SOUND_L analog path. Free contacts after
  the bus (BUS.md 5b): 3, 5-14, 16-25, 34-36, 39, 44, 46, 49 (4 differs between
  the slots and is never used; 20 is PLL2_OUTn).
- **The 20K after the Kronos core** (direction 4 brief): logic 38 %, BSRAM 16
  of 46 blocks (~540 Kbit free), DSP 7 %, Fmax 49-58 MHz at the 30.857 MHz CPU
  clock. 8 MB in-package SDRAM, 32-bit, on the CPU clock (`sdram20k.vhdl`,
  open rows, CL2). The OS saw 7936 KB (RAM_TOP 1F0000h words) then, 6912 KB
  since step 2d; the I/O page was at 1FF000h and the bus window at 1F4000h
  until 2026-11-24 (`ADDR_BITS` 22: 3FF000h and 3F4000h, §5).
- **The card today (2026-12-05):** the CPU at 57.86 MHz (in the flash since
  2026-12-04, `build.sh` CLK_MHZ=58 TAKE=1 BURST=1 DLINE=1 WBUF=1, 7dab042),
  logic ~92-94 %; the figures above are those of 2026-10-26.
- **The host today** (`kronos_onechip.fit.rpt`, 2026-10-25): 11,279 of 12,060
  LEs (94 %), 51 of 52 M4Ks — text console RAM 13, console font ROM 8,
  microcode 18, data cache (2-way 256x2) 10, the rest 2.

## 3. Video: the return path

Unchanged from BUS.md 9a, with one addition.

```
 host CPU ─ console bytes ─► CON_TX (1 wire) ──────────► 20K: vga_console (moved)
                                                          + scanout engine + SDRAM
 Cyclone VGA pins ◄─ palette RAM 256x18 (1 M4K) ◄─ VD[7:0], HS, VS, PCLK ◄──┘
   │                 + registers, VS interrupt       11 wires, card → host
   └─► panel / VGA connector
```

- Bundle, card to host: `PCLK`, `HS`, `VS`, `VD[7:0]`; host to card: `CON_TX`.
  12 slot contacts.
- **PCLK is centre-aligned at the source** (the addition): the 20K drives the
  data on its pixel clock and sends out the SAME clock shifted 180 degrees
  (the rPLL's CLKOUTP, as `sdram20k` does for the SDRAM), so the rising edge
  the host samples on falls in the middle of every bit. Nothing on the host
  needs tuning.
- Pixel clock on the 20K: 27 MHz x 12/5 = 64.8 MHz from the rPLL (IDIV 5,
  FBDIV 12, VCO 1037 MHz), -0.3 % of 65 MHz. The panel's scaler derives its
  sampling from HS and the standard's 1344 samples per line, so only the
  totals matter, not the rate (the host's console runs at 64.43 MHz today).
- Load on the wires: text = one line toggles; DOOM = eight lines at <= 22 MHz;
  full-resolution graphics = eight lines at up to 65 MHz. The failure mode is
  sparkle on fine detail, not a dead machine. Step 2b proves it with a
  worst-case pattern before anything depends on it (section 12).

**Measured on the hand-wired carrier (2026-11-22, probe pair, step 2b).** The
raster arrives whole (1344 x 806, 47.3 M pixels compared per second) and the
sampling eye of the worst pattern (all eight data lines switching together)
spans roughly 165 to 245 degrees of the 15.4 ns bit, about 3.5 ns. At the
planned 180 degrees the `55/AA` band (neighbouring lines switching in
opposite directions) and the random band still lose ~3 bits per second:
crosstalk between the loose wires delays those edges. At **202.5 degrees**
(`PSDA_SEL "1001"`, the probe's default since then) 7 mismatches in 177 s
remained — about one flipped bit per 50 s out of 47 M pixels/s. Phase sweep, mismatches per second unless stated:

| PCLK phase (PSDA_SEL) | band 0 `00/FF` | band 1 `55/AA` | band 2 walking 1 | band 3 LFSR | note |
|---|---|---|---|---|---|
| 45 (`0010`) | 9.1 M/s | 11.6 k/s | 0 | 1.0 k/s | sampling at the transition, sync lost at times |
| 90 (`0100`) | 7.7 M/s | 0 | 0 | 0.2/s | |
| 135 (`0110`) | 6.9 M/s | 3.7/s | 0 | 2.8 k/s | |
| 180 (`1000`, the first plan) | 0 | 8/s | 0 | 7/s | crosstalk-slowed edges sampled too early |
| **202.5 (`1001`)** | **0** | **0** | **0** | **7 in 177 s** | **the eye centre: adopted (4.07 G pixels, ~4 bit errors)** |
| 225 (`1010`) | 0 | 0 | 0 | 13 in 44 s | |
| 247.5 (`1011`) | 61/s | 0.02/s | 0 | 0 | the right edge |
| 270 (`1100`) | 28 k/s | 0 | 0 | 0 | |
| 315 (`1110`) | 70 k/s | 0 | 0 | 0 | **the default since 2026-11-30**: the sound's framing needs 247.5-0 (section 8) |

Consequences for the design: the pixel-clock phase is a *measured* parameter
of the physical link, not a constant — keep it adjustable (the rPLL's
`PSDA_SEL`, or finer `CLKOUTP_DLY_STEP`), re-sweep after any rework of the
wiring, and consider a ground wire twisted with the bundle if the margin
must grow; a lower drive strength on `VD` would slow the edges further and
is not the direction to go.

## 4. Modes and the scanout engine

One scanout engine, not one pipeline per mode. It reads a source of
programmable geometry from the SDRAM through a line buffer and replicates
pixels onto the fixed 1024x768 raster; a mode register selects the source.

| mode | source | storage | notes |
|---|---|---|---|
| text console | 128x50 cells, 8x14 font (700 of the 768 lines: the OS's 50 rows) | BSRAM (text RAM + font ROM) | `vga_console` moved as it is; the OS uses 128 columns (December world) |
| full-resolution graphics | 1024x768 x 8 bit | 786,432 B in SDRAM | line-buffered scanout, 47 MB/s |
| DOOM | 320x200 x 8 bit, double-buffered | 2 x 64,000 B in SDRAM | scaled to the full raster, flip at vblank |
| IGD480 compatibility (later) | 480x360, 4 planes, 16 of 4096 colours | 128 KB at word 1F8000h in SDRAM | the original graphics stack unchanged; doubled to 960x720, centred |

- **Scaling** is nearest-neighbour with exact rational steps: a line
  accumulator adds the source width and steps a source pixel when it passes
  the raster width (320/1024 = 5/16), the row accumulator the same with
  200/768 = 25/96. No multiplier, no drift, the right 4:3 aspect for DOOM
  (which assumed non-square pixels). The July 2-tap blend can come later if
  the uneven pixel widths show.
- **Text overlay** (later): the console's pixels OR'd over the graphics
  (white where the font has ink), so the console stays usable over a running
  program.
- **Double buffering**: `FB_NEXT` written by software takes effect at the
  next vblank; `STATUS.flip_pending` until then. DOOM's I_FinishUpdate is
  "write the back buffer, write FB_NEXT".
- **Palette** lives in the HOST (section 9): the card sends indexes. A palette
  change is a write to the host's own registers — no bus round trip when the
  drawing program runs on the host (DOOM's full-screen flashes); over the bus
  to the host's driver when it runs elsewhere. Committed at vblank.
  **As built (2026-11-27, DOOM on the 20K):** a program on the card writes
  kbusd's 256-colour MAILBOX at word 1B7F00h (the top of the spare region,
  uncached): +2..+193 the 768 bytes R,G,B (byte 0 = bits 7..0), then +1 a
  new sequence number, then +0 `PAL8` (50414C38h); the card's kbusd polls it
  every tick (the CPU reads it only with `GPU_WIN` open — the program opens
  it) and sends the 192 words as one channel-7 packet; the host's kbusd
  writes `PAL_ADDR` 0 and 256 `PAL_DATA` words (the top 6 bits of each
  byte). Not committed at vblank: a palette change may tear for one frame.
  DOOM's `-gpu` uses it (`vm/doom/src/i_video.c`), and restores the host's
  power-on RGB332 palette when it exits.

## 5. The 20K's memory map

Word addresses (the Kronos is word-addressed); the SDRAM is 200000h words.
Since 2026-11-24 (IGD480 step 2) the top decodes **22 address bits**: the
SDRAM is 000000h-1FFFFFh entire, the I/O page and the bus window sit above
it where the microcode's truncation of the OS's 32-bit addresses puts them
(rg_io FFFFF000h → 3FF000h, the host's window 7F4000h → 3F4000h), and
200000h-3FEFFFh is otherwise out of range (reads 0, writes dropped).

| words | what | note |
|---|---|---|
| 000000h-1AFFFFh | the OS's RAM, 6912 KB | `RAM_TOP_BLK` 27 since step 2d (2026-11-23; it was 31 = 7936 KB) |
| 1B0000h-1B7FFFh | spare GPU region (fonts, cursors); 1B7F00h-1B7FC1h = the PAL8 palette mailbox (§4) | 128 KB |
| 1B8000h-1BBFFFh, 1BC000h-1BFFFFh | DOOM frames 0 and 1 | 16,000 words each, 384 spare |
| 1C0000h-1EFFFFh | the 1024x768 framebuffer | 196,608 words |
| 1F0000h-1F00FFh | IGD480 registers (SHIFT 1F0000h, LOCK 1F000Fh, PALET 1F0010h.., pause 1F0020h, ours PALSTAT 1F0021h) | `igd_regs`, since step 3 (2026-11-24); registers, not SDRAM |
| 1F0100h-1F7FFFh | GPU memory, unused | |
| 1F8000h-1FFFFFh | IGD480 planes, 4 x 8K words | SDRAM, inside the GPU's memory since step 2 |
| 3F4000h-3F4FFFh | the bus node's window | 1F4000h until step 2 |
| 3FF000h-3FFFFFh | the Kronos I/O page | 1FF000h until step 2 |

- The frame buffers are a fixed region because the host writes them over the
  bus before and without the 20K's OS taking part. Everything the hardware
  reads is addressed by a register (`FB_BASE`, voice addresses), so the fixed
  region is a convention, not a decode: software may point the scanout
  anywhere below RAM_TOP too.
- **The IGD480 planes do not fit the BSRAM** (the roadmap's q. 7 said BSRAM:
  128 KB against ~540 Kbit free). They do fit where the 1990 driver expects
  them, in the SDRAM above the OS's RAM top — but the 20K's I/O page was at
  1FF000h (rg_io = FFFFF000h truncated to 21 bits), inside plane 3. The mode
  therefore needed `ADDR_BITS` 22 on the 20K top level (I/O page at 3FF000h,
  200000h-3FEFFFh out of range) and `GPU_TOP` at 200000h — done 2026-11-24
  (§13 step 2).
- The audio sample bank is NOT a fixed region: the voices take any SDRAM
  address, so the audio server on the 20K allocates it from OS memory.

## 6. Registers (the plan of 2026-10-26; the as-built map follows)

In the 20K's I/O page at offsets 100h-1FFh (`cpu_adr(11 downto 8) = 1`; free
today: the disk is at 010h, the bus registers at 0E0h, the soft clock at
030h-036h, the perf counters at 050h-057h (`tang_nano_20k/src/perf_ctr.vhdl`),
the cache's clean walk at 058h, the console at FB8h; the page is at 3FF000h
since 2026-11-24, 1FF000h before). Word registers.

| offset | name | meaning |
|---|---|---|
| 00h | `VMODE` | bits 1..0 source: 0 text, 1 framebuffer, 2 IGD480; bit 4 text overlay; bit 8 scaler on |
| 01h | `FB_BASE` | word address of the frame being shown |
| 02h | `FB_NEXT` | becomes `FB_BASE` at the next vblank |
| 03h | `FB_STRIDE` | words per source row (256 full, 80 DOOM) |
| 04h | `SRC_W`, 05h `SRC_H` | source size in pixels (1024x768 or 320x200) |
| 06h | `STATUS` | bit 0 vblank now, bit 1 flip pending, bits 31..16 frame counter |
| 07h | `IRQ` | enable / acknowledge of the vblank interrupt to the 20K's core |
| 10h-17h | `BLT_*` | `DST`, `SRC` (word addr + pixel offset), `W`, `H`, `DSTRIDE`, `SSTRIDE`, `COLOUR`, `OP` (fill / copy / copy with transparent colour / scroll = copy with overlap order); `OP` bit 31 = go, reads busy |
| 18h | `TXT_CHAR` | one glyph of the console font at `BLT_DST` / `BLT_DSTRIDE`, fg/bg indexes, optional transparent background; `BLT_DST` advances by 8 pixels (as built; the planned `X`/`Y` registers are not needed: the pixel address is `BLT_DST`) |
| 20h-3Fh | voices 0..7, 4 words each | `ADDR`, `LEN`, `STEP` (16.16 sample step, pitch), `CTL` (volume L/R 7+7 bits, loop, play) |
| 40h | `MIX` | output sample rate divider, master volume |
| 41h | `STREAM` | write: 4 samples (a word) into the music FIFO; read: FIFO room |

- The pixel order inside a word is pcc's byte order (LXB/SXB), so a C
  framebuffer blits without a swizzle — to be verified at the first pixel
  poke (decision 5 below).
- The blitter and the text drawer exist because a full redraw pushed from the
  host is ~76 ms at the bus rate (786 KB at 10 MB/s): the host must be able
  to say "scroll", "clear", "draw this string" instead of sending pixels.

**As built (2026-12), I/O words 100h-13Fh** (`cpu_adr(11..6) = 000100`; the
block is 64 words, not 100h-1FFh): 100h-10Bh `vid_scan` (VMODE..IGD_PAUSE);
10Ch-10Eh `gpu_dma`; 110h-118h `gpu_blt` (BLT_*, TXT_CHAR); 120h-131h
`gpu_aud` (120h-12Dh the sound sources and the mixer, 12Eh-131h the FM
synthesizer, section 8). The planned 40h `MIX` / 41h `STREAM` and the 4-word
voices do not exist; VMODE's overlay (bit 4) and scaler (bit 8) bits are not
built. The paragraphs below tell how the map grew.

**As built, step 2d first half (2026-11-23), `vm/vhdl/gpu/card/vid_scan.vhdl`:**
offsets 00h `VMODE` (bits 1..0: 0 text, 1 framebuffer), 01h `FB_BASE`, 02h
`FB_NEXT` (write = flip pending; becomes `FB_BASE` at the next vblank), 03h
`FB_STRIDE`, 04h `SRC_W` (multiple of 4, <= 1024), 05h `SRC_H` (<= 768), 06h
`STATUS` (bit 0 in vblank, bit 1 flip pending, bit 2 a row was shown before
its fetch finished — sticky, cleared by a `VMODE` write; bits 31..16 frame
counter), 07h `IRQ` (bit 0: a vblank pulse on the 20K core's interrupt line
2), **08h `GPU_WIN`** (bit 0: the CPU may READ RAM_TOP..1F3FFFh — RAM_TOP..1FFFFFh
since GPU_TOP became 200000h on 2026-11-24, 1F0000h-1F00FFh being igd_regs
whatever GPU_WIN says; writes always
land there; closed at reset so the boot-time memory probe still finds
RAM_TOP); since 2026-11-24 the IGD480 mode's **09h `PLANE_BASE`** (word address
of plane 0, plane p at + p * 2000h, default 1F8000h), **0Ah `IGD_SHIFT`** (the
driver's SHIFT word: bits 27..19 the first plane row, 18..10 the first column;
reads back with bit 0 = in vertical blanking) and **0Bh `IGD_PAUSE`** (read: bit
0 = in vertical blanking), section 13. In the 20K's I/O page at
**1FF100h-1FF13Fh** (`cpu_adr(11..6) = 000100`; 3FF100h since 2026-11-24 —
the OS's I/O words 100h-13Fh either way). The voices came later, at 120h
(section 8).
**The pixel order inside a word is settled: byte 0 (bits 7..0) is the
leftmost pixel** — the test picture's red-green-blue-white stripes came out in
that order on the panel (decision 5 closed).

**As built, the DMA path (2026-11-23), `vm/vhdl/gpu/card/gpu_dma.vhdl`:** 0Ch
`DMA_ADR` (r/w: where the next stream packet lands; advances by every stream
packet), 0Dh `DMA_STAT` (bits 15..0 packets written, 23..16 dropped — out of
the GPU's memory or empty —, 31..24 duplicates dropped; any write clears), 0Eh
`DMA_WORDS` (words written). Still at 1FF100h-1FF13Fh: the block's offsets
0Ch-0Fh are the engine's, the rest `vid_scan`'s.

**As built, the blitter (2026-11-23), `vm/vhdl/gpu/card/gpu_blt.vhdl`,
offsets 10h-17h:** 10h `BLT_DST`, 11h `BLT_SRC` (PIXEL addresses = 4 x the
word address + the byte, byte 0 the leftmost pixel), 12h `BLT_W` (pixels,
1..2040), 13h `BLT_H` (rows, 1..4095), 14h `BLT_DSTRIDE`, 15h `BLT_SSTRIDE`
(pixels), 16h `BLT_COLOUR` (bits 7..0: the fill colour, or the transparent
index), 17h `BLT_OP` (write: bits 1..0 = 0 fill, 1 copy, 2 copy with COLOUR
transparent, bit 31 go; read: bit 31 busy, bit 30 the last operation was
rejected, bits 29..16 its clocks / 1024, bits 15..0 operations done). The
destination must lie in the GPU's memory; the source may be anywhere in the
SDRAM (a C buffer in the OS's RAM included). A row at a time: the source span
is read through the line port into a 512-word row buffer (one BSRAM), the
destination row written through the write port with any byte shift, the
rectangle's edges and the transparent pixels masked by the SDRAM's DQM lanes
(no read-modify-write); rows go bottom-up when DST > SRC, so an overlapping
copy is a scroll either way (memmove semantics in-row too). The scanout's
reads and the DMA's writes come first at every burst boundary (`gpu_arb`: two
small arbiters with a two-clock grace for the scanout between the bursts of
a row). The spec's `SCROLL` op is not needed (it is `COPY`); `OP` 3 is kept
for the column/span drawer DOOM would need (direction 6). GHDL
(`card/run_blt_sim.sh`, 25 checks on the strict SDRAM model with a scanout
stand-in and a DMA stand-in running): a 320x200 copy 35.8 k clocks (1.16
ms), a 1024x768 fill 208 k (6.7 ms), a 1024x754 scroll 414 k (13.4 ms) with
the SDRAM to itself; the stand-in's longest wait for the port 124 clocks.
**On silicon (2026-11-23, evening, from the module's SRAM):** `gputest blt` —
the 320x200 copy in 1155 us with 0 of 16000 words wrong, the copy shifted by
one pixel and the copy with white transparent 0 bytes wrong (29 rows read
back), the grey-for-white picture on the panel; `gputest bfill` — 10
full-screen fills in 7 frames = **11.9 ms a fill WITH the 1024x768 scanout
live** (16.9 M words/s, 46x the CPU's 363 k); `gputest bscroll` — 30 scrolls
of 1024x754 in 41 frames = **23 ms = 1.4 frames a console scroll** (the
software copy took 12 frames). Over the bus, gpud's FILL/COPY now go to the
blitter: `gpush fill` 1 frame (was 11), `gpush scroll n=10` 14 frames for 10
(was 12 each), `STATUS` carries `BLT_OP`. **In the module's flash since
2026-11-23 (evening)**: written, verified, reloaded from the flash, boots to
login, `gputest blt` clean on the flashed image.

**As built, the text drawer (2026-11-23, late evening), the blitter's fourth
operation:** 18h `TXT_CHAR` — write: draw one glyph of the console's 8x14
font (a second `font_rom` instance inside `gpu_blt`) at `BLT_DST` with
`BLT_DSTRIDE`, then advance `BLT_DST` by 8 pixels, so a string is one write
per character; bits 7..0 the character (20h..FFh, the console's set), 15..8
the foreground index, 23..16 the background index, bit 24 = transparent
background (only the set pixels are written); read: the last word written;
busy / rejected / count in `BLT_OP`. The glyph goes through the same row loop
as a fill (14 rows of 8 pixels, any byte alignment, DQM-masked edges), one
font-ROM read per row. GHDL: 'A' aligned and at byte offsets 1..3, 'K' with a
transparent background, the string "Kron" by auto-advance, a glyph below the
memory rejected — all against the bench's own copy of the font; ~440 clocks
a glyph with the scanout stand-in running (14 us). The blitter block now
decodes 10h-1Fh (`cpu_adr(5..4) = 01`). **On silicon (2026-11-23, late
evening, from the module's SRAM):** `gputest glyph` — 'A' against the ROM's
glyph 0 of 14 rows wrong, the same 'A' at pixel offset 3 identical pixel for
pixel, the title, the character set and transparent text over colour bands
on the panel, **a screen of 6912 glyphs (128x54) in 9 frames** (150 ms, ~22
us a glyph from the Modula loop with the scanout live); over the bus, gpud's
`TEXT` command: `gpush print ...` 55 characters in 0 frames, `gpush type`
**54 lines of 128 characters in 7 frames = 59 k characters/s** including
the host's command rate, 0 rejected. **In the module's flash since 2026-11-23
(night)**: written, verified, reloaded from the flash, boots to login,
`gputest glyph` clean on the flashed image.

## 7. The bus side (the plan; as built below; direction 2 owns the transport)

One message format for pixel writes and commands, carried by `kbusd`'s
packets (header: destination node, channel, payload <= 255 words; `kbusd.m`).

- **Channel 2, memory write**: payload word 0 = SDRAM word address, words
  1..254 = data. Executed by the 20K's bus node in HARDWARE (a DMA path from
  its receive buffer into the SDRAM, no CPU) — step 2d's second half; its
  first half does it in software on the 20K to prove the semantics.
- **Channel 3, GPU command**: payload word 0 = opcode (`FILL`, `COPY`,
  `SCROLL`, `TEXT`, `FLIP`, `MODE`, `PLAY`, `STATUS`), words 1.. = the register
  values of section 6 in order. Executed by a server process on the 20K's
  Excelsior (`gpud`) that pokes the registers; a `STATUS` request answers on
  the same channel. Commands that prove slow in software move into the node.
- A DOOM frame from the host = 63 memory-write packets (64,000 B), 6.4 ms at
  10 MB/s, 22 % of the bus at 35 fps; this is the first real customer for the
  DDR payload of BUS.md 4a.
- The host sees vblank on its own VS wire (section 9); no message is needed
  for it.

**As built, software stage (2026-11-23), `vm/vhdl/gpu/kronos/gpud.m` on the
20K and `gpush.m` on the host**, both through `kbusd`'s devices. Channel 2
`MEMWR`: payload word 0 = SDRAM word address, words 1..254 = data; gpud copies
it into 1B0000h..1F3FFFh only (anything else is dropped and counted). Channel 3
`GPUCMD`: word 0 = opcode — 0 `STATUS` (reply on channel 3: 100h, the nine
registers VMODE..GPU_WIN, then gpud's counters), 1 `MODE vmode base stride w
h`, 2 `FLIP next`, 3 `FILL dst w h dstride colour`, 4 `COPY dst src w h
dstride sstride` (rows in the overlap-safe order), later the same day 5
`SETADR adr` (the stream address, channel 4) and 6 `TEXT dst stride attr n
chars...` (through the text drawer); no `SCROLL` (it is COPY) and no `PLAY`. Measured over the bus from
the host: a STATUS round trip answers; **10 DOOM frames = 630 packets in 50
GPU frames = 83 ms a frame (12 fps, 192 k words/s), 0 failed writes**; gpud's
software FILL of the full frame 11 frames (1.07 M words/s), its COPY of 752
rows 12 frames; the full picture pushed from the host (775 packets) — these
are the baselines the node's DMA path and the blitter have to beat. Pushing a
frame costs about 1.3 ms a packet in the two software stacks against 80 us of
bus time.

**As built, the hardware stage (2026-11-23): the node's DMA path — ON SILICON the same night.**
`kbus_regs` gained the generic `HW_CHANS` (bit i = channel i of 0..15,
default empty, so the host is untouched): a good packet on such a channel never
raises RX_PKT and never interrupts — the CPU cannot see it — it surfaces on
`hw_pkt` with its header on `hw_hdr`, is read out of the receive buffer through
`hw_raddr`/`hw_q` and is freed by one `hw_free` pulse (`kbus_node` passes it
all through). The 20K's node has channels **2 and 4** in the mask. `sdram20k`
gained a **write port** beside the line port: a run of up to 128 consecutive
words, one WRITE per clock while the producer holds `wr_vld`, served after the
line port and by turns with a waiting CPU, with a 256-clock silence guard so a
dead producer cannot hold off a refresh. `gpu_dma` sits between them: channel 2
= addressed (word 0 the SDRAM word address), channel **4 = stream** (data only,
at `DMA_ADR`, which advances — one `bio.write` of a whole frame becomes 63
packets that land back to back), a per-source SEQ duplicate filter (a retry
whose acknowledge was lost is dropped, as kbusd does in software; note it sees
only DMA packets, so 15 non-DMA packets in between can alias), the range check
[1B0000h, 1F4000h), a four-word prefetch FIFO out of the packet buffer so the
write port never stalls. `gpud` keeps channel 3 and gained `SETADR`; `gpush
stream` = SETADR + one write of 16000 words + FLIP per frame. **Proof in
GHDL:** `card/run_dma_sim.sh` (the engine on the real controller and the strict
model: 254-word addressed packet, a bank-boundary crossing, a 700-word stream
with `DMA_ADR` advancing, a duplicate dropped with the memory unchanged,
out-of-range and empty packets dropped, the CPU port served meanwhile — all
pass, no protocol violation), `kbus/sim/tb_kbus_hw` (two real nodes on the
wires: channel-2 packets of 5 and 255 words surface on the card's `hw_pkt`
with RX_PKT clear and no interrupt, a channel-3 packet still comes the old
way; in `run_kbus.sh`), the scan bench and the SDRAM checks unchanged, the 20K
boot sim to Loaded OK.

**On silicon (2026-11-23, night; first from the module's SRAM, then **in the
module's flash the same day** — written and verified, reloaded from the flash
with `openFPGALoader -r`, boots to login, and `gpush status` / `stream` work on
the flashed image: 36 ms a frame, 0 dropped; `openFPGALoader -f` alone does
NOT restart a running module, only `-r` or a power cycle does):**
`gpush status` reads the DMA registers through gpud; `gpush doom n=10`
(channel 2, one `bio.write` per packet) — the hardware took all 630 packets,
gpud saw none, and the frame still took 83 ms: that figure was the host's
~1.3 ms per BIO call all along, not the 20K; **`gpush stream n=100` (a
hardware-SETADR packet, ONE write of 16000 words, FLIP, per frame): 6400
packets, 1,600,000 words, 0 dropped, 0 duplicates, `DMA_ADR` ending exactly
at the buffer's end, 36 ms a frame = 28 fps, 442 k words/s (1.7 MB/s) — 2.3x
the software path, with the 20K's CPU out of the loop.** The first run, with
SETADR still a gpud command, dropped 12 packets and misplaced 9: the race the
hardware SETADR closes (an address-only channel-2 packet). What remains is the
HOST's send path: kbusd spends ~0.5 ms per 255-word packet against 80 us of bus
time, and the host refused only 111 of 9491 headers, so the single packet
buffer of the 20K is not what waits. **The host's cost model, measured with
`gpush doom chunk=254|64|16`** (63, 250 and 1000 packets a frame: 83, 120
and 283 ms): about **0.2 ms per packet** (BIO call + kbusd's bookkeeping) and
about **4.4 us PER WORD** in the per-packet path (gpush's copy into the
packet, kbusd's copy into tbuf, the paced move into the window); the stream
path, with one BIO call a frame, comes to ~2.2 us a word for kbusd's two moves
alone — against 0.31 us a word on the wire. The host moves words slowly, not
packets: the next factor comes from the host side — kbusd moving straight from
the caller's buffer into the window (one copy less), then the buffered
transmitter the freed M4Ks were set aside for (decision 7: the CPU fills a
BSRAM at its own pace and the hardware streams and retries), and in the end a
node that fetches its payload from the host's memory itself. The card's path
is done: it drains a packet in ~10 us.

**The first host step, done 2026-11-23 (night): kbusd sends straight from
the caller's buffer** (`packet(hdr, n, src)`; `tbuf` and its copy are gone;
the IP path sends from `ipbuf` the same way). Measured after a cold start of
the host with the new `kbusd.cod` in `/usr1/rc.@`: **`gpush stream n=100`
19 ms a frame (was 36), 820 k words/s (was 442 k)**, `gpush doom n=10` 60
ms a frame (was 83), 13,838 packets with 0 retries, 0 aborts, 0 failures.
The remaining ~1.1 us a word is the one move left: each window write is
held until the word is on the wire (the host transmits unbuffered), in
series with the SDRAM read of the next word. The buffered transmitter
(decision 7) lets the move run at the SDRAM's pace and the node send
behind it — a build with `KBUS_TX_AW` 8 fits (10,617 LEs, 34/52 M4Ks,
slack 2.72 ns) and waits in `~/dev/kronos-backups/2026-11-23-host-txbuf/`;
with one packet buffer the CPU still waits for each packet to leave before
loading the next, so the expectation is ~15 ms a frame plus the end of the
abort class. The wire-bound 5 ms a frame needs the node to fetch the host's
memory itself.

**The buffered transmitter on silicon (2026-11-23, late): slower, and
instructive.** Flashed and power-cycled (`kbusd stat` reports id 0270 = tx
buffered): `gpush stream n=100` **23 ms a frame (19 unbuffered)**, 676 k
words/s; `gpush doom n=10` 65 ms (60); `chunk=64` 118 ms (120); 16,601
packets, 0 retries / aborts. So the CPU's move costs ~1.1 us a word into a
buffer that never waits just as it did into the held window: the pace is the
CPU's own (an SDRAM read of ~13 cycles per word, the I/O write, the move's
loop), not the wire; and the buffered node sends a packet only once its last
word is in, so the 80 us of wire time per packet now follow the fill instead
of hiding inside it: 64 x (280 + 80) us = 23 ms. The host's send rate is
therefore the host CPU's memory-to-I/O copy rate, full stop, and no buffering
arrangement changes it; the buffer stays because it is the vessel the next
step fills: **a DMA engine on the host that reads the packet's words from the
SDRAM into the transmit buffer itself** (the disk already has a DMA master
on the host's memory bus, `granted_dma`, to share the arbitration with), so
the CPU issues one command per packet. Single-word reads at ~13 cycles give
~128 us a packet (~13 ms a frame, the CPU free meanwhile); a double buffer
overlapping the fill with the wire ~8 ms; a burst read port on the host's
SDRAM controller, like the 20K's line port, the wire's ~5.5 ms.

**Step 3 built (2026-11-23, night): `vm/vhdl/kbus/rtl/kbus_txfill.vhdl`.**
It sits between the CPU and the node's port and owns two registers of the
node's page: **0x0EA `TXDMA`** (write: source word address 22..0, length
30..23 — after `TXHDR`, the engine reads the words from the SDRAM as a third
master beside the CPU and the disk's DMA and writes them into the window as
the CPU would; read: DAh in the top byte, busy, words left) and **0x0EB
`STGWIN`** (bit 0 opens the **staging window**: the SDRAM above RAM_TOP,
7F0000h..7FEFFFh less the bus window, becomes real memory — uncacheable by
address, which is what makes it the one place the fill may read from: the
write-back cache has no flush, so a source below RAM_TOP could be stale;
closed at reset so the boot-time probe still finds RAM_TOP). The fill holds
its memory request from word to word and the arbiter keeps its grant while
the CPU is quiet, giving it back at the next acknowledge when the CPU asks;
on the node side the fill goes first, one word per grant, so a polling CPU
waits two clocks. `kbusd` detects the block by the DAh, opens the window at
start and uses the fill for every payload at or above 7F0000h (`-m` forces
the CPU's move); `gpush` keeps its two pictures in the window (7F5000h,
7FB000h) when the fill is present. Bench `kbus/sim/tb_kbus_txfill.vhdl`
(two real nodes, a 12-clock memory model behind the host's arbiter with a
CPU stand-in reading through it; in `run_kbus.sh`): 5, 255, 255+100 words
by DMA intact, the CPU's path after them, the CPU stand-in's 514 reads
right, a full packet 210 us on a quiet bus in the model (130 of reads).
Quartus 11.0: 10,890 LEs (90 %, +273), 34/52 M4Ks, worst setup slack 2.76
ns (vid_pclk), 3.35 ns (system clock). The OCB GHDL model boots its loader
with the wiring. Backup `~/dev/kronos-backups/2026-11-23-host-txfill/`.
**On silicon (2026-11-23, night).** The first image hung the host at kbusd's
start: the block derived "this access is mine" from the strobe, which the
top masks with its own acknowledge, so its acknowledge for TXDMA went astray
in that very cycle (the bench's CPU had held its strobe; it now masks it like
the top, and the committed block fails at the first read, the fixed one
passes). With the fix flashed: `kbusd stat` says "transmit DMA fill present;
staging window open"; **`gpush stream n=100` 17 ms a frame, 923 k words/s
(19 with the CPU's move unbuffered, 23 buffered)**, `gpush doom n=10` 51 ms
(60 / 65), `chunk=64` 91 ms (120 / 118); 16,602 packets, 0 retries, 0
aborts; and **both DOOM buffers on the card bit-exact against the pictures'
formula after the stream (`gputest check`: 0 of 16,000 words differ in
each)** — the whole chain, staging window → fill → bus → the card's DMA path
→ SDRAM, verified. The CPU no longer touches the words. The fill paces at
~19 cycles a word (17 ms = 64 x (186 + 80) us): that is the host SDRAM
controller's cost of a single read from this master, now the number to
attack — a burst read port on `sdram_controller` like the 20K's line port
(one word a clock in the open row) would bring a packet's fill to ~10 us
and the frame to the wire's ~6 ms; a second transmit buffer would overlap the
fill with the wire.

**Step 4 built (2026-11-24): the line port of the host's SDRAM controller,
and the fill fed by bursts.** `sdram_controller` gained a line port after the
20K's pattern: a burst of up to 64 words out of one row — ACTIVE, then a
READ every second clock without auto-precharge (BL=2 makes the half-words a
gapless stream), the last READ with auto-precharge, the usual `read_lat`
capture in a pipeline — one word per two clocks on `ln_vld`/`ln_dat`,
`ln_done` with the last; ~11 + 2N clocks for N words against ~13 per word
on the CPU port. It is served ahead of the CPU at idle, except that a CPU
request that waited through a burst goes first (`ln_turn`); 64 words keep a
refresh from being late by more than a burst; the requester keeps a burst
inside a row (256 words). The behavioural SDRAM model needed its read
pipeline turned into a queue first: its single pending READ clobbered the
previous burst's second half-word, which a device streaming BL=2 READs every
two clocks does not do. `kbus_txfill` now asks for bursts into a 256-word
FIFO (two M4Ks), read ahead into four registers for the node side (two
clocks a word, priority over the CPU's accesses), the next burst as soon as
64 words of room are sure. Benches: `onechipbook_kronos/sim/tb_sdram_line`
(in `run_sdram_checks.sh` beside the three mutations, which still fail as
intended): 1 word 10 clocks, 7 words 39, 64 words 154-159 with a CPU access
or a refresh in front, a burst ending at a row's last word, a CPU request
served between back-to-back bursts, refreshes undisturbed; `tb_kbus_txfill`
now on the real controller and model: every packet right, a packet crossing
a row split correctly, **a 255-word packet 111 us from `TXDMA` to `TX_DONE`
(~30 us of fill, the rest the wire)**, so a DOOM frame should land near 7 ms.
Quartus 11.0: 11,178 LEs (93 %), 36/52 M4Ks, worst setup slack 2.51 ns on
the system clock; backup `~/dev/kronos-backups/2026-11-24-host-lineport/`.
**On silicon (2026-11-24, in the host's EPCS):** `gpush stream n=100` **9 ms
a DOOM frame, 1.68 M words/s** (17 with the single-read fill, 19 with the
CPU's move, 36 this morning); `gpush doom n=10` 51 ms and `chunk=64` 91 ms,
unchanged — those are the per-packet BIO calls; 16,602 packets, 0 retries,
0 aborts; **`gputest check` on the card: both DOOM buffers bit-exact (0 of
16,000 words differ in each)**, so the burst reads deliver on silicon what
the model promised. The 9 ms are 64 packets of ~140 us: ~30 us of fill, 80
us of wire, ~30 us of the driver's turnaround per packet (TXHDR, TXDMA, the
TX_DONE poll). The wire alone would be 5 ms; what is left is a second
transmit buffer to overlap the fill with the wire, and a leaner per-packet
path in kbusd. The send-path campaign, one day: 36 → 19 → 23 → 17 → 9 ms.

## 8. Audio

**Since 2026-11-30: the sound travels INSIDE THE VIDEO STREAM and plays on the
laptop's own DACs — no wire, no soldering.** The analog path of the first
design (below, "the fallback") was never built: the carrier's RC network is not
soldered. Two facts made it unnecessary: the OneChipBook has its own stereo
6-bit resistor-ladder audio DACs (TR p.7: SR5..0 = FPGA 120..115, SL5..0 = 114
113 108 107 106 105) into the same amplifier, speakers and volume knob, unused
by Kronos until now; and the card already sends the host a byte bus 48,363 times
a second, with a 136-clock sync pulse per line in which VD carries nothing.

- **Transport** (`card/gpu_aud.vhdl` → `host/audio_in.vhdl`): in every
  horizontal sync pulse, six bytes on VD at offsets 8..13 after HS falls:
  `A5h`, left low, left high, right low, right high (signed 16-bit), check =
  `5Ah` xor the four. One stereo sample a line = **48,363 Hz, and the sample
  clock IS the line clock at both ends**: no FIFO, no rate matching. A line
  without the marker is not audio (a card bitstream without sound); a line with
  the marker and a wrong check (the link's measured ~1 error in 10^9 pixels: one
  every ~80 minutes) keeps the previous sample and is counted. HS/VS pass
  untouched and VD keeps its register → mux → pad shape. The host forces RGB
  black inside the sync pulse.
- **PCLK moved to 315° for it** (measured 2026-11-30, `build.sh VPSDA=`): the
  host samples HS in an I/O cell but VD in the palette RAM's address register,
  so the fixed offset frames the payload only where both land in the same PCLK.
  Received / rejected per second at 48,360 sent: 45° and 90° 0 / 0 (the
  payload a whole clock off), 135° ~10 K received, 157.5° ~31.8 K, 180° and
  202.5° rejects saturated (hundreds a second), 225° ~10 rejects/s, 247.5° 0-1,
  **270° to 0° clean**. 315° = the band's middle. CAUTION: §3's pixel sweep
  (70 k errors/s in the `00/FF` band at 315°) was taken with the probe's own
  receiver, which sampled VD in a plain register; today's host samples VD in
  the palette RAM's address register, so that table does not carry over — but
  the pixels at 315° have not been measured with this receiver (re-run the
  probe pair's bands through `video_in` to settle it).
  Soak at 315°: 300 s, **3 rejected of ~14.5 M**; one is inaudible (the
  previous sample is held). A receiver that SEARCHES for the marker instead of
  expecting it at offset 8 would make the phase matter less — not built.
  The host's `vd_r` must stay the palette RAM's address register: the palette
  is 26 bits wide (bits 25..18 = each entry's own index, so `vd_q` comes out of
  the RAM) — a second fanout of `vd_r` moved it into the I/O cells and changed
  its sampling time.
- **Host** (I/O 046h-047h, ~170 LEs): the receiver, a test tone (~440 Hz square,
  1/8 scale, from the line rate) and two first-order error-feedback modulators
  that put the top 12 bits of each sample on the 6-bit ladders, updated every 16
  PCLKs (~4 MHz; the amplifier's input filter takes the shaped noise). All on
  the card's PCLK: no card video, no sound. `ACTL` resets to "the card", so card
  sound needs no host software. `ASTAT` counts good / rejected samples.
- **Card** (I/O 120h-13Fh of the GPU block, `card/gpu_aud.vhdl` has the register list): the sources, in the CPU clock
  domain. The pixel side latches the current sample at the HS fall and asks for
  the next one by a toggle right after the payload, ~20 us before it is needed —
  the slot for the mixer below. v1 (2026-11-30): a 256-point test sine (`TONE`
  phase step per line) and the **stream FIFO** (512 stereo samples, one BSRAM,
  `SPUSH`, popped at `SSTEP` per line in 16.16: 3A5Ch = 11,025 Hz; an empty FIFO
  repeats the last sample and counts an underrun).
- **On silicon 2026-11-30 / 12-01** (both flashes): `snd beep` heard, left and
  right correct; the card's line counter 48,363 a second exactly; `snd watch`
  48,360 of 48,360 a second, 0 rejected; `snd play DSPISTOL` / `DSSHOTGN`
  heard, 0 underruns while playing; DOOM demo1 unchanged (9,156-9,187
  realtics, 4 of 4 in SRAM, 9,165 from the flash). DOOM itself is silent:
  its sound calls are step 2e (3).
- **What it cost.** *Host:* it did not fit — the fitter's tight-pack retry put a
  23 ns wire on the CPU path (-13.8 ns); removing the cache's TLB, which the OS
  never turns on (`tlb_off` is always true), gave 98 % LEs and timing back
  (`DataCacheFM.vhdl`, NO TLB). *Card:* the sound's registers joined the GPU's
  read mux, and the CPU's I/O read path (decode → mux → the instruction
  cache's fill RAM) became critical: Fmax 62.0 → 52.3 MHz at 51.0, and DOOM
  hung once and trapped once in two runs. Gowin's P&R options cannot help
  (the placer is deterministic: `place_option` 1 and 2 give the same result bit
  for bit, 0 is worse, 3 and 4 do not exist in 1.9.9.03). The fix: **I/O reads
  take one cycle more and come from a register** (`TangNano20K.vhdl` io_rdw /
  io_hold / io_q, latched at the edge the CPU used to sample, so the data is
  the same): Fmax 58.8 MHz, the boot sim identical.
- **Mixer** (source 3, on silicon and in the card's flash 2026-12-01): 8
  voices, each 8-bit unsigned PCM from the SDRAM (a byte address `VSTART` up to
  `VEND`) at its own 16.16 step a line (`VSTEP`, ≤ 3FFFFh), volume left/right
  0-255 (`VVOL`, 255 = a full-scale voice), on/loop (`VCTL`), chosen by `VSEL`
  (I/O 128h-12Dh); `MSTAT` (126h) = the voices on + the late mixes. Plus the
  stream FIFO, clamped to 16 bits. Once a line the mixer walks the voices: the
  state is eight words a voice in ONE block RAM, read word by word (~20 clocks
  a voice of the ~1,050 a line); each voice keeps the last SDRAM word it read
  (at 11,025 Hz a read every ~17 lines) and reads through the line port behind
  the scanout and ahead of the blitter (a second `ln_arb`). A mix not done by
  the next line is counted; the next one starts as soon as it is. VSTART is
  one RAM write + a restart flag the mixer applies when it next loads the
  voice. The CPU cleans its cache (I/O 058h) before starting voices. DOOM runs
  ON the card, so I_StartSound gives a voice the lump's address in memory —
  no upload: **DOOM's sound effects play since 2026-12-01** (step 2e (3),
  `vm/doom/src/i_sound.c`: a free voice or the oldest, the lump's rate x
  DOOM's pitch, linuxdoom's x² stereo law, lumps PU_SOUND while playing then
  purgeable, a clean after each fresh load; demo1 traced identical to the
  host, ~1 % of the frame rate).
  *The first version kept the voice state in flip-flops*: +1,385 logic units
  (70 → 77 %) for the 8-way muxes, and the CPU's own paths lost placement —
  Fmax 54.0 MHz. In the block RAM: 76 % logic, **Fmax 63.3 MHz**.
  On silicon: 1, 4 and 6 voices at once heard, 0 late mixes; the host received
  48,360 of 48,360 a second during a looping mix; DOOM demo1 9,156 / 9,161
  realtics with the mixer idle and **9,114 under four looping voices, 0 late
  mixes** — the mixer costs DOOM nothing. Bench `card/run_mix_sim.sh`: the real
  arbiters, a fake scanout at its worst mode (two 128-word bursts a line) and a
  fake blitter, the samples taken off VD and compared LINE BY LINE with
  `card/mix_model.py`; a hogged port must count late mixes and recover; three
  mutations (byte lane, loop fraction, restart) are each caught. Cosmetic: in
  source 3 an unused FIFO counts an underrun every line (SSTAT saturates).
- **Music — the FM synthesizer** (`card/gpu_fm.vhdl`, on silicon and in the
  card's flash 2026-12-04): **DOOM's music plays.** An OPL-style engine: 18
  two-operator channels programmed through two OPL2 register banks (the OPL3's
  layout, with its left/right bits in C0h), so the GENMIDI patches in DOOM's
  WAD load as they are; waveforms 0-3, KSL, tremolo, vibrato, feedback, the
  envelope with ymfm's rate patterns and exponential attack; no rhythm mode,
  timers or 4-operator modes. One sample a line, computed serially (~850
  clocks of the ~1,050 a line): the registers and every operator's state in
  ONE block RAM, the log-sin and exponent tables in one ROM. Its output joins
  the mixer's sum. Registers (I/O 12Eh-131h, gpu_aud 14-17): `FMW` a register
  write, `FMCTL` the volume (64 = x1) + clear + late samples, `FMQ` a **timed**
  write (bits 31..17 the lines to wait after the write before it), `FMQS` the
  queue's count / flush. The queue (512 entries, one BSRAM) is what makes the
  notes keep time: DOOM's frame rate wanders, so its sequencer runs ~0.2 s
  ahead and every note lands on its own line, whatever the CPU is doing.
  *DOOM* (`vm/doom/src/i_sound.c`): the MUS sequencer (140 Hz = 345 63/140
  lines a tick) and the DMX voice logic ported from Chocolate Doom's
  `i_oplmusic.c` (voice allocation and replacement, double voices, the
  percussion channel, vol_map, the frequency curve scaled to 48,363 Hz);
  `I_MusicPoll` tops the queue up from `I_GetTime`; the music volume is x4
  (`-fmvol N` overrides it, after the user found it too quiet next to the
  effects), `-nomusic` turns it off.
  *Spec and benches*: `card/fm_model.py` is the spec; `card/run_fm_sim.sh` =
  `tb_fm` (random stimulus over both banks, retriggers, blocked addresses,
  writes while it runs — every sample compared with the model) + `tb_fmq`
  (the queue's schedule); mutations caught. `vm/doom/fmtest/run.sh SONG` runs
  i_sound.c's sequencer on the PC through the model and writes a WAV
  (E1M1's bass E2 at -3 cents).
  *Cost*: ~1,070 LUT + 236 ALU + 751 FF, 3 DSP, 3 BSRAM; logic 94 %. At 57.86
  MHz eight placement draws reported 56.9-61.35 MHz (the margin rule asks
  61.86); the best (OC_PER 15.8, 61.35) passed on silicon and was flashed: the
  13-run soak 13 x 50/50 with music, DOOM demo1 7,922-7,974 realtics (7,672
  without music: ~3.5 %); cold start: heard, and demo1 -fsum 100 after it
  50/50 (7,945 realtics). It held the flash only until the same evening:
  direction 8's d4f image — DLINE+WBUF, OC_PER 16.3, reported 60.42, the FM
  engine included — replaced it (7dab042).
- **The Labtam bell — ARCHIVED, not in the card** (branch
  `archive/labtam-bell-20k`, 2026-12-04). Excelsior's own programs made sound
  through the Labtam 3000 terminal: `ESC ?41;<n>T` sets the pitch (n = a
  period of a 2 MHz clock: 4545 = 440 Hz), `ESC ?42;<d>T` the length (d x 20
  ms), BEL plays it (`sys/drv5/TT5LBXT.m` turns `Keyboard.set_bell` into
  them). Users: `users/misc/games/piano.m` (Für Elise, raw sequences;
  `gusi.not` = more notes for it), `Music.m` (a 1986 note library, no
  client), and BEL everywhere (games, editors, utilities). Today the card's
  console drops BEL and prints the `?` sequences as text, so all of them are
  silent. The branch parses them in `vga_console` and plays a square wave in
  `gpu_aud`'s pixel side; **on silicon at 51 MHz piano played** (compiled on
  the 20K with mx in /usr1/labtam, run in the host's kterm). But the card's
  logic is 95 % full: at 57.86 MHz the best images (60.98 and 61.75
  reported) hang at boot, and 51 MHz costs DOOM too much. **Next: the bell
  on the OneChipBook's FPGA**, where the console bytes leave the DL11 — the
  host's `audio_in` already has a test tone generator next to the DACs.
- **Not done**: MP3 — a large RTL job, and a Kronos core cannot decode it in
  software either. PCM and ADPCM only. The FM engine has no rhythm mode,
  timers or 4-operator voices (DOOM uses none of them).
- **The fallback** (the first design, not built): a first-order sigma-delta on
  20K pad 56, RC filter, DC block and attenuator on the carrier into slot
  contact 49 = the laptop's SOUND_L, mono. Only worth building if sound must
  work without the video link.
- Tools: `kronos/snd.m` (one program for both machines: `snd beep` on the
  host = its own tone, `snd sine` / `snd play DSPISTOL` / `snd mix NAME...
  [loop] [v=] [d=] [s=]` on the card; its waits SLEEP — a spinning `snd` in the
  background halved DOOM's frame rate); bench
  `host/run_audio_sim.sh` (console raster → gpu_aud → slot → video_in +
  audio_in → DAC line averages, 20 checks incl. a flipped bit on the slot).

## 9. The host side (the Cyclone)

What the Cyclone keeps when the console has moved (step 2c):

- The video receiver: `PCLK` (contact 8, DPCLK5) clocks input registers for
  `HS`, `VS`, `VD[7:0]`; the palette RAM 256 x 18 (exactly one M4K) maps the
  index to the DAC; syncs pass through. The same registers feed a ~100 LE
  fallback pattern when PCLK is absent ("no video card").
- Registers in the host's I/O page: `PAL_ADDR`, `PAL_DATA` (18 bits, shadow,
  committed at vblank), `VSTATUS` (vblank, frame counter, PCLK present),
  `VIRQ` — a vblank interrupt from the VS wire.
- `CON_TX`: a ~30 LE serial transmitter of the console bytes (the DL11 TX
  tap) on one wire, so the console works with no bus driver and no OS.
- **Gain**: 21 M4Ks freed (text RAM 13 + font 8), 1 back for the palette =
  **20 net**, plus ~770 LEs. Claims on them, in order: the buffered bus
  transmitter (direction 2 q. 1, the cure for the host's aborted sends; 1-2
  blocks), then the data cache. The August model says all OCB misses are
  conflict misses: a doubled 2-way cache (+6) made the median layout equal to
  the best (+4 % median, +30 % worst, the ceiling unchanged); a 4-way cache
  was not modelled and is the one to try. Expect single-digit per cent on
  dhrystone, more consistency, more on big programs.

**As built, step 2c (2026-11-22).** `vm/vhdl/gpu/host/video_in.vhdl`:
input registers on `vid_pclk` (DPCLK5), the palette 256 x 18 in one M4K
(power-on RGB332, written from the CPU side, read in the PCLK domain), the
presence detector (no VS edge for 100 ms = no card), the fallback raster
from the host's own 64.43 MHz video PLL (dim colour bars in a white frame),
the output choice. Registers at I/O page **0x040 `PAL_ADDR`, 0x041
`PAL_DATA` (bits 17..12 R, 11..6 G, 5..0 B, auto-increment), 0x042 `VSTATUS`
(bit 0 card present, bit 1 in vblank, bits 15..8 frame counter, bit 16 = 1)**.
`CON_TX` is the DL11's own transmit line (pin 128), no second transmitter:
same bytes, same 57600 timing the old console was fed at. The host build
went from 11,279 to **10,391 LEs and from 51 to 32 M4Ks** (20 free, as
promised above), timing closed on all three clocks. One correction on the
way: contact 7 (pin 128) was still the bus's reserved `GNT3#`; that line
moved to contact 21 (pin 156), BUS.md 4. GHDL: `host/tb_video_in.vhdl`
(card console -> modelled slot -> video_in: raster, default palette, palette
write, presence timeout, fallback).

**As built, the host's vblank interrupt (2026-11-23, night), step 2d's last
hardware item.** 0x043 `VIRQ`: write bit 0 enable, bit 1 acknowledge (clears
pending), bit 2 clear the count; read bit 0 enabled, bit 1 pending, bits
31..16 the interrupts raised. The line to the CPU is `enabled and pending`
(a level), so the OS never sees it unless software asked; a frame arriving
in the acknowledge's clock still sets pending (set after clear). It is **CPU
interrupt line 4 = trap 14h**: the Kronos core (shared `5.0/cpu` Decode /
Kronos, the OneChipBook's DataStorage; the 20K's forks and the GHDL copies
re-synced) gained a generic `NINT` (default 4, the OneChipBook passes 5) —
the priority encoder became a loop over the lines, `int_vec` three bits
(microcode `0x6E0 + 2*line`, whose `int4..int7` entries were always there),
and line 4 is enabled by M bit 0 like the other device lines. Build: Quartus
11.0, 10,431 LEs (86 %, +40), timing closed (worst setup slack 2.74 ns).
GHDL: `host/tb_video_in` (+6 checks: off at power-on, pending and the line
after a frame, acknowledge, the next frame, disable), the OneChipBook model
boots its loader with the five-line core, the 20K boot sim with the
re-synced forks. Software: `vm/vhdl/gpu/kronos/vsync.m` (host) — an
interrupt coroutine on vector 14h, installed as kbusd's on 13h, counts the
interrupts over n frames and how many came inside the ~125 us sync pulse
(a latency bound). **On silicon 2026-11-23 (night), in the host's EPCS:**
after a cold start `vsync` counted **300 interrupts for 300 frames and 600
for 600, every one inside the ~125 us sync pulse**, the hardware count equal,
nothing pending afterwards; the bus, gpud's commands and the text drawer
work from the new image as before. The host has no JTAG path (the Blaster is
on the AS header): the EPCS was programmed with `quartus_pgm -m AS` (silicon
ID 0x12) and the user power-cycled; two attempts that failed at the ID read
were the ribbon being off the ASP header. Backup
`~/dev/kronos-backups/2026-11-23-host-virq/`; the 2c image is in
`2026-11-22-video-2c/`.

## 10. Pin plan v2 (hand-wired on the perfboard 2026-11-22, walking-zero 28/28; the PCB `hw/carrier20k/` carries the same plan, not ordered)

Replaces the 20K table of BUS.md 9a (stale: pad 48 carries `VLD#`, pads 52/53
are configuration pins, the HDMI connector is gone so 33-40 are free IO).

| signal | 20K pad | slot contact | Cyclone pin | note |
|---|---|---|---|---|
| `PCLK` | 49 | 8 | 131 | DPCLK5, dedicated clock input; pad 49 = the last clean 20K pad |
| `VD0..VD7` | 15 16 17 18 19 20 26 79 | 9 10 11 12 13 14 16 17 | 132 133 134 135 136 137 138 139 | the module's header: LED0-5 (bank 6), LCD_VS (bank 5), WS2812 DIN (bank 1); the HDMI pads 33-40 of the first plan are unreachable from a carrier PCB. **VD6 = 26 and CON_TX = 25 since 2026-11-22: the two wires were soldered swapped and the pads are equivalent, so the plan follows the wires** |
| `HS` | 54 | 18 | 140 | the module's I2S WS pad |
| `VS` | 55 | 19 | 141 | the module's I2S DIN pad |
| `CON_TX` | 25 | 7 | 128 | host -> card (pad 25 as wired; was 26 in the plan). Contact 7 was the bus's reserved `GNT3#` until 2026-11-22; that moved to contact 21 / pin 156 |
| `AUDIO` | 56 -> RC -> C -> attenuator | 49 (Audio-L) | — | analog, not an FPGA pin on the host; **the fallback only since 2026-11-30**: the sound rides in the video stream (section 8) |
| `PA_EN` | 51 low | — | — | mutes the module's amplifier |

The bus keeps 77 76 48 74 73 72 71 27 28 29 30 31 41 42 86 (BUS.md 5b). The
20K pads 49/51 were REQ2#/GNT2# in the bench's host-role pin file; the card
never plays host, so they are free here. **Pads 54, 55 and 56 are the
package's SSPI configuration pins**: the Gowin flow places user IO on them
only with `set_option -use_sspi_as_gpio 1` (Sipeed's own audio demo drives
the amplifier on them this way); `build_probe.sh` sets it, every later 20K
build with video must too. **Wire count: 12 digital
wires** (PCLK, HS, VS, VD0-7, CON_TX) (the 13th, the analog audio line,
was never built — section 8); `PA_EN` is a pad tied low inside the 20K, no wire. Left spare:
slot 20, 22-25, 34-36, 39, 44, 46 (3, 5, 6 and now 21 are the bus's REQ2#/GNT2#/REQ3#/GNT3#, unwired; all on the carrier PCB's J2); 20K 75, 80, 85,
52, 53 (its J3). After any rework: the walking-zero check of
`vm/vhdl/kbus/boards/walk/`, extended to these lines.

**The carrier PCB (2026-10-26).** The perfboard cannot take 13 more wires
beside the 15 bus wires (user), so the carrier is now a 2-layer KiCad board,
`hw/carrier20k/` (README there): the TR p.12 outline (120.4 x 74 mm, notch to
the I/O window, M2.5 holes), the 2x25 slot header, the 20K turned with its
USB-C into the window, 47 R / 33 R series resistors level with the module
pads, the pull-ups, the audio network, the slot power chain, spare headers,
ground pours. Generated from `design.py` (schematic and board from one
model), ERC 0, DRC 0 errors, net lists identical. Not ordered: the user
decided on 2026-11-22 to hand-wire the perfboard instead (table below); the
KiCad project stays the reference design.

**Hand-wiring table (2026-11-22: the PCB could not be ordered, so these go
in by hand on the perfboard, same pin plan; the complete printable version
is `doc/CARRIER-WIRING.md`).** Row/column as in BUS.md 5b:
column k = contacts 2k-1 (inner row, toward the board's middle) and 2k (outer
row, at the edge); the 20K pad numbers are the ones printed on the module.
Series parts optional: 33 R on each card-driven line if at hand, else a wire
(the motherboard's 100 R is on every slot line anyway).

| signal | slot contact | row / column | Cyclone pin | 20K pad | in series | direction |
|---|---|---|---|---|---|---|
| `CON_TX` | 7 | inner / 4 | 128 | **25** | - | host -> card |
| `PCLK` | 8 | outer / 4 | 131 | **49** | 33 R or wire | card -> host |
| `VD0` | 9 | inner / 5 | 132 | **15** | 33 R or wire | card -> host |
| `VD1` | 10 | outer / 5 | 133 | **16** | 33 R or wire | card -> host |
| `VD2` | 11 | inner / 6 | 134 | **17** | 33 R or wire | card -> host |
| `VD3` | 12 | outer / 6 | 135 | **18** | 33 R or wire | card -> host |
| `VD4` | 13 | inner / 7 | 136 | **19** | 33 R or wire | card -> host |
| `VD5` | 14 | outer / 7 | 137 | **20** | 33 R or wire | card -> host |
| `VD6` | 16 | outer / 8 | 138 | **26** | 33 R or wire | card -> host |
| `VD7` | 17 | inner / 9 | 139 | **79** | 33 R or wire | card -> host |
| `HS` | 18 | outer / 9 | 140 | **54** | 33 R or wire | card -> host |
| `VS` | 19 | inner / 10 | 141 | **55** | 33 R or wire | card -> host |
| `AUDIO` | 49 | inner / 25 | Audio-L | **56** | 1k -> 10n to GND -> 1k -> 10n to GND -> 1u -> 10k; 2k2 from contact 49 to GND | card -> host |
| `PA_EN` | - | - | - | **51** | 10 k to GND, optional (the bitstream drives it low) | - |

Contact 15 (`RST#`) is in column 8's inner row, next to `VD6`'s outer-row
contact 16 — mind it. Pads 15-20 are the module's LEDs (they will flicker with
pixel data, harmless), 26 is LCD_VS, 25 LCD_HS, 79 the WS2812 data pin. After wiring:
the walking-zero check of `vm/vhdl/kbus/boards/walk/` extended to these 12
lines, then the probe pair (step 2b).

## 11. Risks, and the measurement that retires each

1. **Eight lines at 65 MHz across the slot** (two GND contacts, 100 R, a
   perfboard). Retired by step 2b: the probe pair's mismatch counters at zero
   for minutes on every band, the picture clean on the panel.
2. **Scanout bandwidth**: 47 MB/s for the full-resolution mode is a large
   share of a 32-bit SDRAM at 30.857 MHz (123 MB/s peak), and the CPU's cache
   competes. Retired by step 2d: a line-buffered scanout with burst reads
   (open rows), scanout first in the arbiter, the CPU's dhrystone measured
   with the full-resolution mode live. If it does not hold: a wider line
   buffer and longer bursts, or the SDRAM clock decoupled from the CPU's.
3. **Gowin BSRAM 2-cycle read latency** (`vhdl-sim`): every block has a
   testbench; the boot sim (`sim/run_boot_sim.sh`) runs before silicon.
4. **The 20K's UART debugger wedges under console floods** — probes report
   once a second, never faster.
5. **RAM_TOP change on the 20K**: the OS reports the new size at boot; the
   k20 volumes and `pushcod.sh` are unaffected (they live on disk).

## 12. Steps and proof criteria

- **2a — the wires** (user, with direction 3): the plan of section 10 on the
  carrier as built; the walking-zero check passes on the 12 new digital lines — **DONE 2026-11-22, 28/28 on silicon** 
  (the 13th, `AUDIO`, is analog and is tested by ear at 2e).
- **2b — the probe pair** (`vm/vhdl/gpu/probe/`, built and simulated
  2026-10-26, waiting for the wires): the 20K drives the bundle with four
  self-predicting worst-case bands at 64.8 MHz; the host shows the picture on
  the panel and counts mismatches per band, reporting on the console UART once
  a second. Proof on silicon: `e=` all zero over minutes, `l=0540 f=0326`, a
  clean picture. SRAM-only on both ends: a probe is not a bus node. **Status:
  GHDL (`run_probe_sim.sh`, 130 ms, three phases) all pass — clean link 0
  mismatches with 1344/806 measured, one flipped bit = exactly 2 in its band,
  a stuck line = thousands in every band; `vid_probe_20k` 168 LUTs, vclk Fmax
  234 MHz; `vid_probe_ocb` 874 LEs, no memory, pclk Fmax 83 MHz, inputs
  constrained as centre-aligned (`-clock_fall`).**
- **2c — the console moves** — **DONE 2026-11-22, proven on silicon**:
  `vga_console` + `font_rom` moved to `vm/vhdl/gpu/card/` (fed by `con_rx`
  from CON_TX, packed to indexes by `vid_console`, inside the 20K's Kronos
  build under `WITH_VIDEO` with its own PLL, 61 % BSRAM, pixel clock closes
  at 85 MHz; a bare `vid_card_top` exists for tests); `video_in` on the host
  (section 9). Proof: the login screen on the panel through the card after a
  cold start of the whole machine with nothing on the module's USB; the
  fallback bars show for about a second while the module configures; the
  host build has 20 M4Ks free; the UART console works as before. GHDL:
  `card/tb_vid_console`, `host/tb_video_in`, the 20K boot sim with the block
  in ("Loaded OK"). The host boot sim (`tb_onechip`, TURBO, ghdl-llvm) does
  not reach the booter's output within 1.2 s for the committed design
  either — a pre-existing property of that bench, not investigated.
- **2d — the framebuffer — COMPLETE 2026-11-23**: scanout engine (full-resolution and DOOM modes),
  `FB_*`, `STATUS`, vblank interrupt; `gpud` + channel 2/3 messages in
  software; then the memory-write DMA in the node; the blitter and the text
  drawer. Proof: a host program fills the screen over the bus; a 20K program
  draws directly; fill/copy rates measured; the 20K's dhrystone with scanout
  live. **First half DONE 2026-11-23, on silicon:** `sdram20k` gained a line
  port (up to 128 consecutive words at one word per clock through the CAS
  pipeline, served ahead of the CPU; strict-model checked, 0 wrong words);
  `vid_scan` = double line buffer in one BSRAM, exact rational scalers,
  modes text/framebuffer, flip at vblank, frame counter, vblank IRQ, underrun
  flag, `GPU_WIN`; GHDL on the real controller + strict model: every pixel of
  a frame right in DOOM mode, after a flip and at full resolution, no
  underrun (`card/run_scan_sim.sh`). The 20K build (logic 46 %, BSRAM 64 %; Fmax 98 MHz on
  the 64.8 MHz pixel clock, 55 MHz on the 30.9 MHz CPU clock) boots to
  Loaded OK in simulation and on silicon; **in the module's flash since
  2026-11-23** (backup `~/dev/kronos-backups/2026-11-23-gpu-2d/`). `vm/vhdl/gpu/kronos/gputest.m` (Modula-2) drives it from the
  20K's Excelsior: the DOOM test picture (bars, diagonals, border, the
  byte-order band) and the 1024x768 gradient came out pixel-sharp on the
  panel; **300 flips in 300 frames; a plain word fill from the CPU runs at
  363 k words/s** (a full screen in 0.54 s, a DOOM frame in 44 ms — the
  Modula-2 loop's pace, with the scanout running underneath, no underrun);
  the full picture with four procedure calls per word took 404 frames. That
  fill figure is why the blitter is next. **Second half:** channel 2/3 in
  software (`gpud`) — **DONE 2026-11-23** (section 7: the host fills the
  screen over the bus, 12 fps for DOOM frames through the software stacks);
  **the node's DMA path — built and proven in GHDL 2026-11-23** (section 7:
  `HW_CHANS` in kbus_regs, the SDRAM write port, `gpu_dma`, channels 2 and 4;
  **on silicon 2026-11-23: 100 streamed DOOM frames, 6400 packets, 0 dropped, 36 ms a frame = 28 fps, host-bound; in the module's flash since 2026-11-23**, backup `~/dev/kronos-backups/2026-11-23-gpu-dma/`);
  **the blitter `BLT_*` — DONE ON SILICON 2026-11-23** (section 6 as built:
  fill / copy / transparent copy at any byte alignment, scrolls both ways,
  DQM-masked edges, behind two arbiters; 20K build Fmax 53 MHz on the CPU
  clock, BSRAM 66 %; **a full-screen fill 11.9 ms with the scanout live, a
  console scroll 23 ms = 1.4 frames, every read-back check clean**; in the
  module's flash since 2026-11-23); **the text drawer `TXT_CHAR` — built and
  proven in GHDL 2026-11-23 late evening** (section 6 as built: the blitter's
  fourth operation, the console font, auto-advance) **and DONE ON SILICON
  the same night: a screen of 6912 glyphs in 9 frames, 59 k characters/s over
  the bus, the glyph pixels identical to the ROM's; in the module's flash
  since 2026-11-23**; **the host's `VIRQ` — DONE ON SILICON 2026-11-23
  night (section 9 as built: a fifth CPU interrupt line, trap 14h; 600
  interrupts for 600 frames, all inside the sync pulse; in the host's
  EPCS)**; **the 20K's dhrystone with the scanout live (2026-11-23, late
  night): text mode 22,935 / 23,041 / 22,935; the 1024x768 scanout live
  22,831 / 22,831 / 22,727 (-0.5 to -0.9 %, the line port's 42 % of the
  SDRAM costs the cached CPU under 1 %); DOOM mode 22,935 x3; DOOM mode with
  the host streaming 600 frames into the same SDRAM over the DMA path 22,935
  / 22,831 — the scanout and the DMA together cost the CPU under 1 %.** With
  that, step 2d is complete.
- **2e — audio** (redesigned 2026-11-30, section 8: in the video stream, on
  the host's DACs): (0) the host's own test tone (`snd beep`) — proves the DAC
  pins, the amplifier and the volume path; (1) the card's sine and the stream
  FIFO (`snd sine`, `snd play DSPISTOL`) — proves the transport, by ear and by
  `snd` on the host (48,363 samples a second, 0 rejected); (2) 8 voices from
  the SDRAM; (3) DOOM's sound calls. **(0) and (1) DONE on silicon 2026-11-30
  / 12-01, in both flashes; (2) DONE 2026-12-01, in the card's flash;
  (3) DONE 2026-12-01: DOOM's sound effects** (section 8). **Music (MUS):
  DONE 2026-12-04 on the card's FM synthesizer** (section 8, in the flash).
- Later: the text overlay (VMODE bit 4, not built), the 2-tap scaler if
  needed, column/span drawers in the card if DOOM's renderer ever needs them
  (`BLT_OP` 3 is reserved; DOOM's drawers run as CPU microcode, SYS 10h-17h).
  (The IGD480 mode with `ADDR_BITS` 22 is done: section 13.)

**Step 2b on silicon (2026-11-22).** The pair runs across the hand-wired
carrier: `VP l=0540 f=0326`, the four bands clean at the measured eye centre
(202.5 degrees), 7 mismatches in 177 s, about one flipped bit per 50 s of 47 M pixels/s. Residual errors at
that rate are invisible on a display; the margin (about 3.5 ns of eye) is the
number to improve if the link is ever reworked (ground return twisted with
the data wires).

**Step 2c on silicon (2026-11-22, same night).** Host flashed with `video_in`
(the module still running the probe showed the probe's bands through the
palette, which proved the receiver before the console did), then the Kronos
+ console bitstream into the module's SRAM: the console text appeared on the
panel as it was typed; then into its flash, USB unplugged, cold start: the
fallback bars for a second, then the OS boot and the login screen through the
card. Both machines boot from their flashes as before.

## 13. The IGD480 mode — design (2026-11-24, from the original driver)

**What the software expects** (`excelsior/src/sys/drvvm/IGD480.m`, Leo 1990,
the only description we have — the VM's model was never written, `vm/int`
only reserves the regions). Everything is MEMORY-mapped, nothing is I/O:

| word address | register | the driver's use |
|---|---|---|
| 1F0000h `SHIFT` | write `((row * 512 + col) << 10)`: the plane position shown at the top-left; read: bit 0 toggles once a frame (init waits for a 0 then a 1) | `row = (663 - ldcy) mod 512`, `col = ldcx` (a multiple of 16); ldcx/ldcy = the window's lower-left corner in bitmap coordinates, both 0 at start |
| 1F000Fh `LOCK` | a word the driver writes (TRUE/FALSE) | "VM only": a scratch register is enough |
| 1F0010h-1F001Fh `PALET` | 16 words: colour i = `ptrans[R] + ptrans[G] << 4 + ptrans[B] << 8` with R,G,B in 0,4,8,12 (2-bit intensities x 4) and `ptrans` = the 4-bit value complemented and bit-reversed (an involution: decode with the same table) | written during the pause (vertical blanking), all 16 or a range |
| 1F0020h `pause` | read: bit 0 = in vertical blanking | polled before a palette or SHIFT write |
| 1F8000h-1FFFFFh planes | 4 x 8192 words: plane p at `1F8000h + p * 2000h`, 512 lines of 16 words (512 pixels), 1 bit per pixel; the four bits of a pixel = its colour index | `low._zero(1F8000h, 32768)` clears the screen; BMG draws into them with the Kronos bitmap instructions, so the bit order is the CPU's: pixel x of a line is bit `x MOD 32` of word `x DIV 32`, LSB first (to be confirmed by the first picture, like byte 0 was) |

Visible window 480 x 360 of the 512 x 512 planes, panned by SHIFT with
wrap-around. The vertical convention (which plane row the top raster line
shows, and whether BMG's y grows upwards in memory) is not derivable from the
driver alone: with ldcy = 0 it points at row 151. The scanout takes `SHIFT`
bits 27..19 as the first row shown and 18..10 as the first column; if the
first picture comes out shifted or upside down, that mapping is the one
constant to change.

**The mode on the card.** `VMODE` source 2. 480 x 360 doubled to 960 x 720,
centred on the 1024 x 768 raster (borders 32 px and 24 lines, black = index 0).
Per source row the fetcher reads the whole 16-word line of each plane (64 words
into one half of the line buffer, offsets 0/16/32/48 — a row is shown twice, so
41 us for 64 words), and the pixel side reads the four planes at bit
`(col + x) MOD 512`, combines the four bits into the index 0..15 and emits each
pixel twice. The host's palette entries 0..15 then colour it; the console
keeps using 00h/FFh, unaffected.

**Registers on the card** (`igd_regs`, `gpu/card/igd_regs.vhdl`, step 3): the
memory range 1F0000h-1F00FFh is decoded by the top to CPU-side registers, not
the SDRAM, ahead of the GPU-memory decode and independent of `GPU_WIN` (the
driver READS SHIFT and pause). A SHIFT write goes to vid_scan's `IGD_SHIFT`
through a second write port (so the I/O register 0Ah and the driver's word are
one register); SHIFT reads back that register with bit 0 = in vertical
blanking, pause (1F0020h) bit 0 the same. "In vertical blanking" is the WHOLE
blanking, raster lines 768..805 (38 lines, 786 us — the driver's window for
its palette and SHIFT writes), not the 6-line sync pulse; `STATUS` bit 0 stays
the sync. LOCK (1F000Fh) is a scratch word. PALET holds 16 words; any write
sets a "changed" flag that our own word **1F0021h `PALSTAT`** reports in bit 0
and any write to it clears — the palette daemon's poll. Unused words read 0.

**The palette path** (step 4, built 2026-11-24): the host owns the palette RAM
(section 9). A card-side daemon in kbusd (as the clock: channel 7) polls
PALSTAT once a tick, clears it first, reads the 16 PALET words and sends
them to node 0; the host's kbusd decodes each word's nibbles through
`ptrans` (R = bits 3..0, G = 7..4, B = 11..8, each complemented and
bit-reversed), widens 4 to 6 bits (`v*4 + v DIV 4`) and writes PAL_ADDR 0
then 16 PAL_DATA words. `kbusd stat` counts them (CONTROL 6); `-p` disables
a card's poll. `gputest pal` writes the driver's default palette `palet0`
(black, red, green, yellow, blue, magenta, cyan, grey, dark grey, then the
same six bright, white), `gputest pal test` the pattern i*111h+5.

**Addresses**: plane 3's upper half (1FF000h-1FFFFFh) was the 20K's I/O page,
so the real plane addresses needed **`ADDR_BITS` 22** on the 20K: the I/O
page moves to 3FF000h by the microcode's own truncation of FFFFF000h, the
bus window to 3F4000h likewise (the host's 7F4000h; kbusd unchanged),
`GPU_TOP` becomes 200000h, 200000h-3FEFFFh is out of range, everything below
stays. What it touched (2026-11-24): the top's `ADDR_BITS`, the two page
decodes (`IO_PAGE`, `KWIN_PAGE` constants derived from the width), `GPU_TOP`
and the engines' `LO`/`HI` range generics, the BIST address zero-extended;
the data cache generator's non-cacheable gate, which compared bits 20..16 of
the CPU's address and now spans `address_size-1 downto 16`; gputest's
`PLANES`. Not touched: sdram20k (it uses bits 20..0 and ignores bit 21, which
never reaches it from the CPU), vid_scan/gpu_dma/gpu_blt (generic already),
the OS (its memory probe stops at RAM_TOP as before, its I/O and bus-window
addresses truncate to the new pages by themselves).

**Order of work.**
1. vid_scan mode 2 with a `PLANE_BASE` register (default 1F8000h): built and
   proven first with the planes in the spare GPU region 1B0000h-1B7FFFh,
   which exists today and is exactly 32K words; bench in `run_scan_sim.sh`,
   `gputest igd [row= col=]` draws a pattern into four planes and pans it.
   **Built 2026-11-24: VMODE 2, registers 09h-0Bh (PLANE_BASE, IGD_SHIFT,
   IGD_PAUSE), four 2x16-word plane RAMs beside the line buffer, four
   16-word bursts a source row; `tb_vid_scan` shows three panned frames
   pixel-exact (row 151 column 16, 0/0, 300/496 wrapping both ways), no
   underrun, the other modes unchanged; the bitstream meets timing (cpu_clk
   50.3 MHz against 30.9). ON SILICON the same afternoon (SRAM load): `gputest
   igd` reports VMODE 2, IGD_SHIFT 04B84000h, no underrun, frames running — the
   panel shows the 960x720 window in the host palette's first 16 RGB332
   shades (dark) with the index-15 frame. **The eye confirmed the geometry
   the same afternoon** (the centred 960x720 window, the blocks, the frame);
   the colours were black to dark greens and blues, which is right: RGB332
   indices 0-15 have no red bit (two bits of green, two of blue) — the IGD480
   colours come with step 4. **IN THE MODULE'S FLASH since 2026-11-24 (16:38,
   verified; backup `~/dev/kronos-backups/2026-11-24-igd480-step1/`). The
   write itself restarted the module this time (it had not the day before),
   which made the cold start the proof: the card booted from the new image to
   login with the right clock (channel 6), rc started kbusd/gpud/TT2KB,
   `gputest regs` and the host's `gpush status` answer.**
2. `ADDR_BITS` 22, planes at their real address, boot sim and silicon.
   **DONE 2026-11-24 (17:04):** the changes listed under *Addresses* above;
   the cache unit bench passes in its three modes; the boot simulation
   (BLK 2, partitioned image) prints exactly what the 21-bit reference of
   2026-10-25 printed (512 KB, Loaded OK); the build is clean (cpu_clk Fmax
   50.0 MHz, logic 60 %). ON SILICON from an SRAM load: the card boots to
   login, its clock arrives through the moved bus window (the host's kbusd
   untouched), `kbusd stat` clean, `gputest igd` draws the planes at
   **1F8000h** with no underrun (the same picture on the panel), `gputest
   bfill` 11.2 ms, the host's `gpush status` and `gpush stream` (10 frames,
   0 failed, 0 dropped, 10 ms a frame) work. Not yet in the flash.
3. `igd_regs` (SHIFT, LOCK, PALET, pause) at 1F0000h; `gputest` pans.
   **DONE 2026-11-24 (17:40):** the block as described under *Registers on
   the card*, plus vid_scan's second write port and whole-blanking flag;
   `tb_vid_scan` 31 checks (a frame panned through the memory-mapped SHIFT,
   the palette round trip, PALSTAT, the blanking flag set in the sync, still
   set 400 us after it, clear in the visible lines); boot sim as before;
   build clean (cpu_clk Fmax 53.3 MHz, logic 60 %). ON SILICON from an SRAM
   load: `gputest igd` writes SHIFT at 1F0000h and the I/O register reads
   the same value, the picture is up; `gputest pal` 16 words back, PALSTAT
   1 then 0, LOCK 1, an unused word 0; `gputest vbl`: the driver's 0-then-1
   wait returns, 972 consecutive reads of blanking against ~20000 of
   visible lines = 37 lines per 806; the host's `gpush stream` 10/10
   meanwhile. Not in the flash.
4. The palette path over channel 7.
   **DONE 2026-11-24 (18:22):** kbusd's palette service on both ends (see
   *The palette path* above; kbusd.cod 7324/63059 on both machines, the host's
   live after its power cycle). Proven on silicon: `gputest pal` on the card
   writes palet0, PALSTAT reads 1 right after and 0 four frames later, the
   card's `kbusd stat` says palette sent 1, the host's says received 1 — the
   host's palette RAM holds the driver's default colours. (The card's serial
   console bridge died during the work and came back with the power cycle;
   the card itself was fine throughout, reached through the bus terminal.)
5. The original software: `/ipr/IGD480` already runs in the card's boot
   profile (it halted while nothing answered at 1F0000h); then BMG, the
   first picture; the vertical convention settled.
   **STARTED 2026-11-24 (18:33) — the driver works, the drawing library does
   not.** `gpu/kronos/igdfirst.m` (Screen + BMG, the original API) attaches
   to `$SCR` = `/dev/scr0`: the 1990 driver's init runs (its SHIFT wait
   returns), the screen it describes is the original (type 49h, 480x360, 4
   bpp, steps 16/1, RGB range 4) and so is the bitmap (512x512, 16 words a
   line, BASE 1F8000h, layers 1F8000h/1FA000h/1FC000h/1FE000h, mask 0Fh);
   `set_palette` through the driver's `set_rgb` reached the host (6 palettes
   sent and received). Then `BMG.rect` died with TRAP 7 (unimplemented
   instruction): BMG's inner loops are the Kronos 2.6 GRAPHICS MICROCODE —
   `bmg` (F9h; sub-ops inrect, dvl, bblt, dch, clip, line, circ, arc, ftri,
   fcirc), `bblt` (EEh), `bmv` (97h), `bbu`/`bbp` (ECh/EDh) — which the FPGA
   core's microcode (`5.0/cpu/Kronos.mkas`) does not have at all. The VM
   (`vm/int/src/VM.cpp`: BMG, gbblt, bitBlt, BBU, BBP) implements every one
   of them: the golden model. Three ways on: (a) the opcodes in microcode
   (weeks: line/circle/arc/triangle steppers in 40-bit words); (b) a
   SOFTWARE BMG — a new `BMG.m` behind the unchanged `BMG.d`/`BMG.sym` (an
   implementation compiled against the existing .sym keeps the key, so every
   client stays binary-compatible), the CODE wrappers replaced by Modula-2
   ports of the VM's C++, proven in the VM against the microcoded original
   plane for plane; (c) emulating the opcodes in the kernel's trap-7 handler.
   Recommendation: (b). Also settled by reading BMG: bitmap row = `H-1-y`
   (y = 0 is plane row 511 and grows UPWARD), so SHIFT row 151 at ldcy 0
   shows rows 151..510 = y 360..1 and y = 0 falls off the bottom — the
   original hardware most likely displayed rows SHIFT+1..SHIFT+360; the
   first drawn picture will confirm, and the fix is `+1` in vid_scan's row
   address.
   `pm` in earlier notes was a misreading (it is the Project Manager); the
   drawing programs are `users/leo/graph/testgraphics0.m`, fed, wnd, PCX.
   **Option (b) taken and built the same evening — `vm/vhdl/gpu/kronos/bmg/`
   (its README): `mk_bmg.py` derives a software `BMG.m` from the original by
   replacing only the CODE wrappers with Modula-2 ports of the VM's C++;
   compiled against the world's unchanged BMG.sym it is a drop-in `BMG.cod`.
   Proven in the VM against the microcoded original plane for plane
   (`bmgtest`, 125 checks, all identical with the `--vmclip` variant): every
   primitive, mode, block copy, scroll, pattern and text path; the only
   divergence is deliberate — the VM's `clip()` stops clipped lines one pixel
   short (a double `-1`), this library clips to the full rectangle. Three
   Kronos facts on the way: a BITSET's `<<`/`>>` ROTATE, `DIV` floors (the
   bisection's midpoints truncate like the VM's C), and anonymous array types
   are distinct. ON THE CARD (19:22): `igdfirst` from /usr1/c2 (where
   the new BMG.cod sits first on BIN) ran through — the first IGD480 picture
   drawn by the 1990 driver, Screen and BMG. INSTALLED 19:45: `/bin/BMG.cod`
   on the card is the software BMG (the original kept as
   `/usr1/kb/BMG.hw.cod`), `igdfirst` from `/` draws through it; the eye now
   settles the vertical convention.**
   **The first original program: `ped`** (21:30), the 1987-89 PCB editor
   (`excelsior/src/users/eugene/ped`, 29 modules; two later generations
   `ped.6`, `ped-exciv` share its core). `vm/vhdl/gpu/kronos/ped/`
   (README): `build_ped.sh` compiles all of it in the VM in 90 s (one source
   patched: `fs.root` is a function now; `cdsHash` left out, it wants the
   missing `mCodeMnem`); its VG addresses the IGD480 registers off the
   bitmap base exactly as igd_regs lays them out. It needs a mouse device or
   CPD's attach fails and it HALTs: `busmouse.m` is a `mou0` driver with
   MOUSEqq's protocol that reports no events (step 6 will feed it over the
   bus); `mknode /dev/mou0 mou0` once. Pushed to the card's /usr1/ped with
   `mbus.mdl`; run from the serial console (picocom on /dev/ttyUSB2) with
   the panel as the screen.
   **The vertical convention SETTLED (2026-11-24 23:40, by the software):**
   ped's VG writes SHIFT row 511 for its 360-row bitmap and the driver row
   151 for its 512 rows — both only make sense if the original showed rows
   SHIFT+1..SHIFT+360. **vid_scan adds the 1 since 2026-11-26** (plane row =
   SHIFT row + 1 + source row, mod 512; tb_vid_scan ALL PASS with the model
   moved the same way).
6. The input channel over the bus (keyboard, then MOUSEqq), for interactivity.
   **DONE 2026-11-26.** Keyboard: `kterm` on the host (channel 5) feeds
   TT2KB on the card; F5 there toggles a keyboard-mouse mode for busmouse.
   Mouse: a wired low-speed USB mouse on the host's Type-A socket
   (`onechipbook_kronos/src/usb/`: nand2mario's usb_hid_host in VHDL, UKP
   firmware patched to send SET_PROTOCOL(boot); I/O 044h STATUS, 045h
   MOTION; in the host's EPCS); `kterm` polls it and sends mouse words
   (4Dh in the top byte, buttons, dy, dx) in the key packets; the card's
   SIOkbus injects them into `busmouse` through READY with `r.len` = 'MOUS'
   (a CONTROL inject deadlocked against CPD's blocking READ — doio holds
   the device lock for everything but GET_SPEC and READY). ped and bCAD
   are driven by the mouse. Screen words: Ctrl-Q in kterm sets the card to
   text mode (54000000h), kterm's start restores the graphics mode it noted
   (47000000h). Wireless receivers (full-speed) do not work.

## 14. Decisions log

**2026-10-26 (kickoff, with the user).**
1. One card: the 20K is Kronos core + video + audio; the 9K leaves the bay.
2. One scanout engine with modes (text, framebuffer, DOOM scaled; IGD480
   later), rational nearest-neighbour scaling, palette in the host.
3. Bus: one message format for memory writes (channel 2, hardware later) and
   commands (channel 3, software on the 20K first).
4. IGD480 kept as a planned mode; its planes live in the SDRAM top, not BSRAM;
   needs `ADDR_BITS` 22 because of the I/O page.
5. Pixel byte order = pcc's byte order; verify at the first poke.
6. The frame buffers come out of the 20K's RAM top (`RAM_TOP_BLK` 27).
7. The freed host M4Ks go to the buffered bus transmitter first, then a 4-way
   cache experiment.
8. PCLK centre-aligned at the source (CLKOUTP 180 degrees).
- 2026-11-22: **PCLK phase 202.5 degrees, not 180** — the eye on the hand-wired
  carrier is 165-245 degrees for the all-switching pattern; 180 leaves the
  crosstalk-slowed edges of `55/AA` sampled early (3 bit errors/s), 202.5 is
  clean to 7 mismatches in 177 s (4 G pixels). The phase is a link parameter, kept adjustable.
- 2026-11-30: **sound in the video stream, not on contact 49** (section 8):
  the laptop's own 6-bit DACs, a sample in every HS pulse; **PCLK 202.5 →
  315 degrees** for the payload's framing; the host's cache loses its unused
  TLB to make room; the card's I/O reads are registered (one cycle more).
- 2026-11-22: **the console has moved** (step 2c): `vga_console` is the
  card's, unchanged; its pixels go out as indexes 0xFF/0x00 (RGB332 packing
  of its 6-bit outputs) and the host's power-on palette is RGB332, so the
  picture is right with no software. `CON_TX` = the DL11 transmit line,
  not a new transmitter. `GNT3#` left contact 7 for 21 (pin 156). The host's
  VGA registers live at 0x040-0x043.
- 2026-11-23: **byte 0 = the leftmost pixel** (decision 5 closed on the panel);
  **`RAM_TOP_BLK` 27 is in force** on the 20K; the GPU memory is write-always,
  read-through-`GPU_WIN` so the boot-time probe is undisturbed; the line port
  serves at most 128 words per run (a refresh is never pushed past its slot)
  and is taken ahead of the CPU; the CPU may stall up to ~4.5 us per run.
