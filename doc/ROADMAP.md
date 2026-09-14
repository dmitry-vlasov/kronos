# Kronos development roadmap — the control document

Written 2026-09-14. This is the one place that says what the seven development
directions are, where each one stands, what is fixed, what is open, and how a
session picks one up. The **control session** reads and updates this file; a
**specialized session** works on one direction and appends to that direction's
status log. Nothing here repeats what the handbook, the runbook or the pinout
document already say — those are linked.

Companion documents: `doc/KRONOS-EXCELSIOR-HANDBOOK.md` (how the OS and the
board fit together), `doc/MIGRATION-RUNBOOK.md` (what was done to the board and
how, 2026-09-07..13), `vm/vhdl/onechipbook_kronos/doc/ONECHIPBOOK_PINOUT.md`
(every connector and FPGA pin of the OneChipBook), the memory directory
`~/.claude/projects/-home-dmitry-dev-kronos/memory/` (index `MEMORY.md`).

## How the sessions work

- **Control session** — opened in this repository with `/roadmap`. It reads
  this file, reports the status of all directions in one table, decides what
  to launch next, hands out the session brief of a direction, and, when a
  specialized session reports back, folds the result into the direction's
  status log and commits. It does not do the engineering itself.
- **Specialized session** — opened with `/direction N` (N = 1..7). It reads
  only its own section plus the linked files and memories, does the work,
  appends dated lines to its "Status log", keeps the "Open questions" list
  true, commits with the attribution line, and ends with a handoff paragraph
  the control session can paste into the log.
- Both kinds of session follow the same rules: commit messages end with
  `Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>`; the board is
  **power-cycled** after a kernel change, never `boo`-ed over UART; anything
  deployed to the board goes over UART with `vm/uart/pushcod.sh` (kernel and
  userland loop in runbook step 2.5); code is verified in the emulator
  (`vm/int`) before the board whenever the emulator can model it; every RTL
  change is simulated with GHDL before flashing; the working directory for
  images is `~/dev/kronos-migration` and the last full card backup is
  `~/dev/kronos-backups/2026-09-12/`.
- The directions are not independent. The dependency order is at the end of
  this file. A session that needs a decision owned by another direction writes
  the question into that direction's "Open questions" instead of deciding.

## Where the machine is (2026-09-14)

- OneChipBook (Cyclone EP1C12, 31.75 MB SDRAM, 25.77 MHz Kronos) runs the
  December-2025 Excelsior world with a 128-column console, a DS3231 clock and
  the network kernel linked into SYSTEM.BOOT. It has reached 8.8.8.8 and set
  its own clock from time.google.com over the ESP-01S WiFi link (SLIP, NAT).
- Two Tang Nano boards (20K, 9K) lie on a 7x9 cm perfboard in the internal
  expansion bay; nothing is wired to the slot yet. A Tang Primer 25K with a
  64 MB SDRAM module is on its way.
- The 9K already runs a whole Excelsior machine on its own (branch
  `tang-nano-9k-psram`, 22,831 dhrystones); the 20K and the 25K have no port
  yet.
- The self-hosting C toolchain (pcc, ANSI front end) runs on the board and
  compiles Metamath; DOOM has not been compiled for Kronos yet.

---

## Direction 1 — TCP/IP over the ESP-01S

**Goal.** A Kronos program can open a TCP connection, resolve a name, and
exchange data with any host on the Internet, reliably, without rebooting the
board between requests.

**Where we are.** IP (RFC 791 byte order), ICMP echo and UDP with a real
checksum work end to end on the board: `NETslip csr=740b trap=110b &`, then
`slnet`, then `ntp tz=2 -r` set the RTC from time.google.com on 2026-09-13.
Runbook steps 2.4 and 2.5 hold the whole story, including every trap met
(BITSET shifts rotate, WITH-field shadowing, definepath never tied its path,
NAT corrupts a zero UDP checksum, bmv is not in the FPGA microcode).

**Fixed facts.**
- ESP-01S in the factory socket P15: TXD → FPGA 237, RXD ← FPGA 236, EN and
  3V3 on the always-on rail. Second DL11 at I/O 0x0F0-0x0F3, receive interrupt
  line 2 (`OneChipBook.vhdl` lines 24, 462, 521, 656). The DL11 has a
  **single-byte receive register, no FIFO** (`dl11_console.vhdl`).
- **New (2026-09-14): the ESP's RST pin is soldered to contact 3 of the rear
  2# DB9.** By the ribbon map in `ONECHIPBOOK_PINOUT.md` ("Resulting full
  rear-connector maps") that is **FPGA 14 through R20** (100 Ω). Rows 1, 5, 6,
  9 of that table are measured, row 3 follows the IDC convention and is not
  yet confirmed — the first test below confirms it. The ESP module has its own
  pull-up on RST; drive the pin **open-drain low for ≥1 ms, then release**,
  never push-pull high.
- Firmware: `martin-ger/esp_slip_router` (tree in `esp_slip_router/`,
  untracked). Console on TCP port 7777 at 192.168.240.1; `scan` (built with
  ALLOW_SCANNING=1), `set ssid`, `set password`, `save`, `reset`, `portmap`.
  Credentials live in the ESP's flash; it joins by itself at power-on.
  Kronos = 192.168.240.2, 115200 8N1, MTU 1500 on the ESP side.
- Emulator oracle: `vm/int` with `KRONOS_SLIP_PTY=1` (csr 177610b) and
  `vm/int/tools/slippeer.py` (answers ICMP, forwards UDP, checks checksums).
- Uncommitted local edit from 2026-09-06 in `os_util/NETslip.m`: MTU 300 /
  NBUF 2 instead of the committed 600 / 4. Decide which the board runs and
  commit or revert.

**Open questions.**
1. Why the link dies after heavy console traffic. Best hypothesis: receive
   bytes dropped while interrupts are masked (console, disk), and SLIP cannot
   resynchronise inside a frame. Candidates: a receive FIFO in the ESP DL11
   (RTL, cheapest), a lower baud rate on both sides, or RTS/CTS (needs two
   more wires to the module). Measure before fixing: count dropped frames in
   NETslip (a bad-checksum counter) under a `ls -l` storm.
2. Is FPGA 14 really the wire? (Test 1 answers it.)
3. TCP: `excelsior/src/sys/net/tcp.m` (1492 lines) is untouched and still in
   the Kronos-only byte order; it needs the same conversion ip.m and udp.m got.
4. DNS: nothing exists. A minimal resolver over udp (A records, one server,
   the ESP forwards to 8.8.8.8) is a one-file program.
5. C world: k_run/c_run bridge has no sockets; decide the API (BSD-like over
   the Modula tcp) once tcp works.

**First steps, in order.**
1. RTL: an `esp_rst` output on FPGA 14 (add the pin to `kronos_onechip.qsf`),
   one write-only bit at a free I/O offset next to the second UART (0x0F4 is
   free; check the decode near line 521), open-drain, self-clearing after a
   few ms. GHDL sim, flash, then from the OS `out(0F4h,1)` from a tiny
   program and watch the link drop and come back (slnet/ping). That is also
   the software ESP reset the user asked for.
2. `/usr1/c2/net.@` script: `NETslip csr=740b trap=110b &`, `slnet`,
   `ntp tz=2 -r`. Push with pushcod, mention in the runbook.
3. Instability: instrument, then fix (FIFO in the DL11 is the expected
   answer). Prove with a 30-minute ping loop while `ls -l` scrolls.
4. tcp.m byte-order port, tested against slippeer.py extended with a TCP
   forwarder (or slattach as root), then on the board against the ESP's
   port-7777 console — the first TCP client is a `telnet 192.168.240.1 7777`
   that lets the Kronos scan and configure its own WiFi.
5. DNS client; then an HTTP GET program; then the C socket bridge.

**Files.** `excelsior/src/sys/net/{ip,udp,tcp,netKernel}.m`,
`vm/vhdl/onechipbook_kronos/os_util/{NETslip,slnet,ipping,ntp}.m`,
`vm/vhdl/onechipbook_kronos/src/{OneChipBook,dl11_console}.vhdl`,
`vm/int/tools/{slippeer.py,mkoverlay.sh,worldbuild.sh,overlays/net/}`,
`doc/MIGRATION-RUNBOOK.md` steps 2.4-2.5.
**Memories.** `onechipbook-rtc-wifi`, `fpga-hardware-inventory` (ESP section),
`world-rebuild-closure`, `excelsior-handbook-and-worlds`.

**Status log.**
- 2026-09-13 — NTP from time.google.com sets the RTC on the board. Link
  unstable after console traffic.
- 2026-09-14 — RST wire soldered (DB9#2 contact 3 → FPGA 14, unverified).
  Direction opened.

---

## Direction 2 — The interprocessor communication bus

**Goal.** One bus over the OneChipBook's 42 slot GPIO that connects the host
Cyclone, the Tang Nano 20K, the Tang Nano 9K and the Tang Primer 25K, each
running a Kronos core with its own local RAM, with **any-to-any** message
passing between cores plus the pixel and audio streams for the GPU and the
sound card. This is the design the user calls VERY important; everything in
directions 3, 4, 5 and 7 hangs off it.

**Where we are.** Design only. The July design (`tang9k-card-design` memory,
written for a single write-only video card) is superseded in scope but its
electrical findings stand. No RTL, no simulation.

**Fixed facts.**
- 42 usable GPIO (contacts 1-40 minus contact 4, plus 44 and 46); contact 4 is
  slot-dependent (FPGA 125 external / 121 internal) — do not use; contact 15
  is the board RESET (FPGA 153, active low, also driven by FN+R); only two
  ground contacts (41, 43); every line has a 100 Ω series resistor on the
  motherboard; +5V on 45/47; ±12V on 48/50 (keep away); Audio-L on 49.
- **The internal and the external slot are the same FPGA pins in parallel.**
  So the 25K on the external slot and the two Nanos on the internal carrier
  are electrically on the same 42 wires whatever we decide: the topology IS a
  multi-drop bus, and the idle slot is a stub on every line. The design
  problem is arbitration and protocol, not topology.
- Clock resources: FPGA 144 (contact 42, PLL2 output, flanked by the two GNDs)
  is the natural host-forwarded bus clock; FPGA 131 and 170 (contacts 8, 34)
  are Cyclone dedicated clock inputs if a card ever drives a clock in.
- Cyclone EP1C12 speed grade C8; the July signal-integrity plan was slow slew
  and 12.9 MHz (LINK_CLK/2) as the fallback, 25.8 MHz as the target.
- Bandwidth needs known so far: DOOM frame stream 320x200x8 at 35 fps =
  2.24 MB/s; audio a few hundred kB/s; core-to-core messaging unknown.
- Historical model (kronos.ru, "Kronos in multiprocessor systems", 1986, the
  Kronos-P2.5 channel model): each processor module has its own memory
  manager and ~0.5 MB local RAM, and talks to the system bus through a
  communication module whose **channels are queues with synchronisation**;
  processes interact "data ↔ process", not peer to peer; hardware carries
  priorities, timeouts and channel protection. The user's statement: the
  original Kronos was designed as a transputer-like multi-core with
  any-to-any connections (not Inmos's 2-D grid). Design the bus so that this
  channel model is the natural software view.

**Open questions.**
1. Bus width and phases: 16 data + control (address/command phase, then data
   beats) versus 8 data + more control versus several narrow point-to-point
   links multiplexed through the 20K as a crossbar. The multi-drop fact above
   favours one shared synchronous bus with a single arbiter.
2. Who arbitrates: the host Cyclone (simplest, it owns the clock) or the 20K
   (most logic). Fixed-priority versus round-robin; how a slave signals
   "message waiting" (one request line per node costs 4 of 42 pins).
3. Addressing: node ids, and whether the bus carries memory-mapped windows
   (host reads/writes a card's RAM at 0x7F8000, as the July aperture design)
   or only messages/queues, or both.
4. Reset and boot over the bus: does a card boot from its own SD/flash or
   receive SYSTEM.BOOT from the host? (Both Nanos have microSD; the 9K port
   boots from it already.)
5. The 25K on the external slot adds a second stub and a cable-length
   difference; does the clock still close at 25.8 MHz?

**First steps, in order.**
1. Write `doc/BUS.md`: requirements (nodes, bandwidths, latency, boot,
   reset), the pin budget, three candidate protocols with pros/cons, and a
   recommendation. Get the user's decision before RTL.
2. Bus BFM (bus functional model) in VHDL + a GHDL testbench with one master
   and two slaves, hardened as in `sdram-open-row` (the polite-model lesson).
3. Host side: a bus master/arbiter block in `OneChipBook.vhdl` mapped into
   the 0x7F0000 hole (already uncached), and a card side block for the Gowin
   parts, both from the same BFM.
4. Bring-up with the NanoDLA logic analyser at 12.9 MHz.

**Files.** `vm/vhdl/onechipbook_kronos/doc/ONECHIPBOOK_PINOUT.md` (slot
section), `vm/vhdl/onechipbook_kronos/src/OneChipBook.vhdl` (address map),
`vm/vhdl/tang_nano_9k/` (untracked on master, from branch
`tang-nano-9k-psram`). **Memories.** `tang9k-card-design`,
`fpga-hardware-inventory`, `ram-32mb-extension` (the address hole),
`sdram-open-row`, `capture-dont-infer`.

**Status log.**
- 2026-09-14 — Direction opened. No design document yet.

---

## Direction 3 — Physical layout on the 50-pin internal/external connector

**Goal.** A signed-off assignment of every bus signal (direction 2) to a slot
contact, valid for both slots, and a way to verify it on the mated hardware.

**Where we are.** The contact map is complete from the vendor documents
(`ONECHIPBOOK_PINOUT.md`, "Expansion slots"); nothing is assigned yet. The
`expansion_beacon_epcs4.pof` bitstream transmits a 2400-baud identifier on
every slot line (and on 121) so a card can learn which contact it is touching
— use it as the first-mating self-test.

**Fixed facts.** See direction 2's list (contact 4, 15, 41/43, 45/47, 48/50,
49, clocks on 42 / 8 / 34, 100 Ω everywhere). The external slot is a standard
50-pin MSX card-edge slot (measured 2026-07-22; a KiCad base exists in
`~/dev/msx-cartridge/cartridge-breakout`; **never plug a real MSX cartridge
in — the power pins differ**). The internal slot is a 2-row 25-column
header socket on the motherboard edge (photos 2026-09-14); its pitch and
mating part are not yet measured.

**Open questions.**
1. Internal socket: pitch, orientation (does it accept a card lying flat in
   the bay through a right-angle header?), mating male part.
2. Layout rule for the 42 signals given two grounds: group clock and strobes
   next to 41/43, keep the data bus contiguous, put slow signals (reset,
   request lines) at the far end.
3. Whether the 25K's external carrier and the internal carrier use identical
   pin assignments (they must, same wires) and how the two carriers differ
   mechanically only.

**First steps.** (1) Measure the internal socket with calipers, identify the
part. (2) Take direction 2's signal list and produce the contact table in
`doc/BUS.md` §pinout. (3) Update the beacon to the final table and mate the
first carrier with it before any bus RTL is loaded.

**Files/Memories.** `ONECHIPBOOK_PINOUT.md`; `tang9k-card-design` (§10 pin
plan, §11 physical, connector reuse); `fpga-hardware-inventory`.

**Status log.**
- 2026-09-14 — Direction opened.

---

## Direction 4 — The components: GPU, audio codec, external CPU on the 25K

**Goal.** Three cards on the bus: the 20K as the graphics processor (HDMI out,
framebuffer, later blitter), the 9K as the sound card (mixer, sigma-delta or
I2S out, candidate: hardware MP3 decode — undecided), the Primer 25K as an
external, faster Kronos core with 64 MB RAM. Each also runs a Kronos core with
local RAM (the user's requirement), so each card is a Kronos machine with a
bus interface and a specialised peripheral.

**Where we are.** The 9K runs Excelsior from PSRAM (branch
`tang-nano-9k-psram`, `vm/vhdl/tang_nano_9k/`, untracked on master). The
20K has no port; its 828 Kbit BSRAM holds a whole 320x200x8 frame, which
removed the PSRAM-controller tax from the July design. The 25K is not here
yet (GW5A-25, 1008 Kbit BSRAM, 28 DSP, Dock with 3 PMOD + a 40-pin SDRAM
header taking the 64 MB module; the vendor page lists no HDMI on the Dock —
verify). July decisions still standing: DOOM needs no floating point;
audio = 8-voice MAC mixer with SFX uploaded once; vertical 200→240 scaler;
NOT CPU math offload over the bus.

**Fixed facts.** Power: the 20K must be fed 5 V into its 5V pin (its 3.3 V
and 1.0 V rails are bucks from 5 V) through a polyfuse and a Schottky from
slot +5V (decided 2026-09-10, `tang9k-card-design`); the OneChipBook's +5V is
a boost converter on a battery — meter it under load. The 2.4" SPI TFT on hand
is 320x240, exactly the scaled DOOM frame.

**Open questions.**
1. What the 9K is for: sound card (MP3 in hardware is a large RTL job; a
   MAC mixer + PCM/ADPCM playback is small) versus a second general core.
2. 20K port of the Kronos CPU: start from the 9K PSRAM port (same Gowin
   toolchain) with the in-package SDRAM as RAM.
3. Does the GPU expose a framebuffer window on the bus, a command queue, or
   both (direction 2 decides the transport, this direction the semantics).
4. 25K: HDMI or not; how many of its 75 IO are left after SDRAM + slot bus.

**First steps.** (1) Port the 9K PSRAM design to the 20K (CPU + SDRAM + SD +
console), measure dhrystones. (2) GPU v1 = framebuffer in BSRAM + HDMI
scanout + bus write window, driven from the host with one WMV blit. (3) Sound
v1 = PCM playback through Audio-L (contact 49) into the laptop speakers.
(4) 25K bring-up when it arrives: the 9K port again, then the bus slave.

**Files/Memories.** `vm/vhdl/tang_nano_9k/`, `vm/vhdl/5.0/board/TangNano9K`;
`tang9k-psram-port`, `tang-nano-9k`, `tang9k-card-design`,
`fpga-hardware-inventory`, `vhdl-sim` (Gowin 2-cycle BSRAM latency).

**Status log.**
- 2026-09-14 — Direction opened.

---

## Direction 5 — The components seen from the OS: drivers and applications

**Goal.** Excelsior on the host sees the cards as devices and the other cores
as peers: a GPU device (framebuffer/blit/palette/flip), a sound device
(play/mix), a bus channel driver, remote boot and a remote disk for cores
that have none, and the tools to flash a card's bitstream from the Kronos
itself.

**Where we are.** Nothing card-specific exists. What exists and is reusable:
the driver model (SYS.DOC part 10; the handbook §2), the pluggable network
kernel (`netKernel`/`netdrv`/`ip`, direction 1) whose link drivers are exactly
"a channel with queues", the I/O-page convention for new registers (the RTC
at 0x030-0x036, the ESP UART at 0x0F0, the sleep timer), and the UART deploy
loop for shipping new .cod files.

**Open questions.**
1. Channel driver = a `netdrv` link (IP between cores, the existing stack
   does routing and sockets) or a lighter native message layer (the 1986
   channel model: queues, priorities, timeouts)? Probably both, the native
   layer first.
2. Remote boot: a card without SD receives SYSTEM.BOOT over the bus from the
   host; the host exports /dev/xd1 read-only over the channel (a block driver
   on the card side).
3. Flashing Gowin parts from the Kronos: the Cyclone bit-bangs JTAG (4 wires
   per card, can be bus lines in a "configuration" mode) so a `.fs` delivered
   over UART/WiFi reprograms a card without opening the case — this decides
   whether the USB-C connectors need a case window (direction 7).
4. Applications: DOOM (direction 6), a framebuffer console on HDMI, a music
   player.

**First steps.** After direction 2's protocol is fixed: (1) the host bus
master driver as a kernel module (`IMPORT` in system.m like osNet), (2) a
user program that writes a test pattern into the GPU window, (3) the channel
driver + `ping` between two cores, (4) remote disk.

**Files/Memories.** `excelsior/src/sys/{os,net}/`, `doc/sys1..sys4.doc`,
`doc/KRONOS-EXCELSIOR-HANDBOOK.md` §2; `excelsior-handbook-and-worlds`,
`modula-def-time-version-keys` (rebuild rules), `world-rebuild-closure`.

**Status log.**
- 2026-09-14 — Direction opened.

---

## Direction 6 — DOOM, playable

**Goal.** DOOM (linuxdoom-1.10, `~/dev/DOOM`; chocolate-doom also on disk for
reference) runs on the Kronos with the GPU card at a playable frame rate —
the user's bar is "not 1-3 FPS", i.e. 15+ fps at 320x200.

**Where we are.** Not started; every prerequisite has been built for it. The
ANSI C toolchain self-hosts on the board and compiles Metamath; pcc is within
1.15x of the native Modula compiler; the host has 31.75 MB (DOOM needs ~8);
the July GPU design maps I_FinishUpdate to one WMV blit + FLIP and
I_StartSound to one PLAY word. Known hazards written down: the byte/word
pointer split (`kronos-pointer-punning`, the uniform-pointer decision is still
open), negative division semantics (OPTIMIZATION.md line 303), pcc eliding
all-zero static initialisers, switch-heavy code (MX-STUDY P4).

**The arithmetic to face.** The host Kronos does ~15,000 dhrystones ≈ 8.5
DMIPS; a 386DX-33 (≈11 DMIPS) ran DOOM at roughly 10 fps in low detail, a
486DX2-66 (≈54 DMIPS) at the 35 fps cap. So the host alone lands near 5-8 fps
even with a perfect compiler. Playable needs one of: (a) DOOM on the 25K core
(the 9K already reaches 736 dhrystones/MHz; a GW5A at 60-80 MHz should give
4-6x the host), (b) the column/span drawers and the frame copy moved into
the 20K (the renderer is ~60% of DOOM's time), (c) both. This decision
belongs to direction 2/4 and must be taken before the port, because it fixes
where the framebuffer lives.

**Open questions.**
1. Uniform byte pointers in pcc (one compiler change) versus per-program
   rewrites — DOOM has too many punned pointers for the second.
2. Which core runs DOOM (see arithmetic).
3. Input: PS/2 keyboard on the host; over the bus if DOOM runs on the 25K.
4. WAD storage: shareware doom1.wad (4 MB) on /usr1 via UART is slow
   (~1 KB/s); the FAT partition or the card's own microSD is faster.

**First steps.** (1) Compile linuxdoom-1.10 with pcc in the VM with stub
I_* files, count the compiler failures, decide the pointer model.
(2) Timedemo in the VM with a null video driver — this gives the CPU-bound
frame rate before any hardware exists. (3) I_video for the GPU window,
I_sound for the PLAY word, once directions 4/5 provide them.

**Files/Memories.** `vm/pcc-host/{ANSI-FRONTEND,OPTIMIZATION,MX-STUDY}.md`,
`~/dev/DOOM/linuxdoom-1.10`; `ansi-c-frontend-plan`, `ansi-next-steps`,
`kronos-pointer-punning`, `pcc-codegen-optimization`, `tang9k-card-design`,
`metamath-on-board`.

**Status log.**
- 2026-09-14 — Direction opened.

---

## Direction 7 — Physical layout of the Nanos on the breadboard; the case windows

**Goal.** A carrier that holds the 20K and the 9K in the internal expansion
bay, mates with the internal 50-pin socket, is powered from the slot, and
puts the right connectors in the case openings.

**Where we are.** The two boards lie on a 7x9 cm double-sided perfboard in
the bay (photos of 2026-09-14). The perfboard is slightly too wide and too
short for the bay — there is spare room to the right. Nothing is soldered.
The user does not yet have the male part for the internal socket.

**Fixed facts.**
- Tang Nano 20K: 22.55 x 54.04 mm; USB-C (BL616: JTAG + UART), HDMI, microSD,
  40-pin RGB LCD FPC, two 2.54 mm header rows. Must be fed 5 V (direction 4).
- Tang Nano 9K: same form factor class; USB-C, HDMI, microSD; 2.54 mm rows.
- In the photos both boards lie with their USB-C ends toward the DB9 side of
  the case and the SD/HDMI ends toward the bay's right wall.
- Bus development is planned on the EXTERNAL slot first (no case opening,
  MSX-edge carrier), the internal bay is the final home.

**Recommendation on the windows (to confirm with the user).** HDMI of the 20K
must reach a case opening: it is the permanent monitor output and video never
crosses the slot. The USB-C connectors are needed only for flashing and for
the BL616 debug UART; reach them from the outside during development, but
plan for direction 5's JTAG-from-the-Kronos so that the finished card needs no
USB access at all. If only one opening is available it goes to HDMI; a
microSD does not need an opening (the 9K port boots from its SD, but the SD
can be the host's remote disk later).

**Open questions.**
1. Internal socket: part, pitch, orientation (direction 3 measures it).
2. Board arrangement: side by side across the bay (as now) versus end to end
   along it; which puts HDMI at the opening and keeps the 20K's LCD FPC
   accessible.
3. Second perfboard versus a proper carrier PCB (MSX-edge base for the
   external slot; a header-based one for the internal).
4. Power jumper: when a USB-C is plugged for flashing while the card sits in
   the slot, slot 5 V and USB VBUS meet — a jumper or the Schottky pair must
   isolate them (direction 4's power chain).

**First steps.** (1) Photograph and measure the bay: length, width, height
to the lid, position and size of the openings. (2) Decide the arrangement on
paper (1:1 print). (3) Get the mating header; solder headers under the Nanos
so they are removable. (4) Wire only power + ground + the bus clock first, and
run the beacon test (direction 3).

**Files/Memories.** `ONECHIPBOOK_PINOUT.md`; `tang9k-card-design` (§11
physical interconnect, connector reuse), `fpga-hardware-inventory`.

**Status log.**
- 2026-09-14 — Direction opened. Photos reviewed.

---

## Dependencies

```
1 (net)  ────────────────────────────────┐
                                         ├─► 5 (OS drivers, apps) ─► 6 (DOOM)
2 (bus) ─► 3 (pin table) ─► 7 (carrier) ─┤
   │                                     │
   └──────► 4 (GPU / audio / 25K core) ──┘
```

Direction 1 is independent and continues now. Direction 2 is the critical
path: 3, 4 (bus side), 5 and 7 wait for its protocol. Direction 4 can start
the 20K CPU port and the HDMI scanout before the bus exists. Direction 6 can
start the compiler work (pointer model, VM timedemo) before any hardware.

## Suggested order for the next weeks

1. Direction 1: RST bit + net.@ script (a day), then the FIFO/instability
   fix — keep the link usable while the rest is designed.
2. Direction 2: `doc/BUS.md` with a recommendation, user decision.
3. Direction 6: DOOM compiles in the VM, timedemo number.
4. Direction 4: 20K Kronos port.
5. Directions 3 and 7: measure, then build the carrier to the BUS.md table.
6. Direction 5: drivers as the hardware appears.
