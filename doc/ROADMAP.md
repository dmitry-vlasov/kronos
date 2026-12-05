# Kronos development roadmap — the control document

Written 2026-09-14. This is the one place that says what the eight development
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
- **Specialized session** — opened with `/direction N` (N = 1..8). It reads
  only its own section plus the linked files and memories, does the work,
  appends dated lines to its "Status log", keeps the "Open questions" list
  true, commits with the attribution line, and ends with a handoff paragraph
  the control session can paste into the log.
- Both kinds of session follow the same rules: commit messages end with
  the `Co-Authored-By:` attribution line the session's instructions give; the board is
  **power-cycled** after a kernel change, never `boo`-ed over UART; anything
  deployed to the board goes over UART with `vm/uart/pushcod.sh` (kernel and
  userland loop in runbook step 2.5); code is verified in the emulator
  (`vm/int`) before the board whenever the emulator can model it; every RTL
  change is simulated with GHDL before flashing; the working directory for
  images is `~/dev/kronos-migration` and the last full backup of the host's
  card is `~/dev/kronos-backups/2026-09-12/` (the 20K's card images:
  `~/dev/kronos-backups/2026-10-25-tang20k-card/`).
- The directions are not independent. The dependency order is at the end of
  this file. A session that needs a decision owned by another direction writes
  the question into that direction's "Open questions" instead of deciding.

## Where the machine is (2026-12-05)

- **OneChipBook (the host):** Cyclone EP1C12, 31.75 MB SDRAM, 25.77 MHz
  Kronos, the December-2025 Excelsior world with the network kernel in
  SYSTEM.BOOT, a DS3231 clock, the ESP-01S WiFi link (SLIP, e1z0 firmware;
  direction 1). **Its EPCS holds the audio-receiver build of 2026-12-01**
  (b13d317): bus node 0 + arbiter (BCLK 12.9 MHz) with a 256-word transmit
  buffer filled by DMA from SDRAM bursts, `video_in` (the panel and the VGA
  connector show the picture the 20K returns over the slot — the console
  itself is rendered on the card), the card's vblank interrupt (VIRQ), the
  USB mouse on the Type-A socket and `audio_in` (the card's sound on the
  laptop's 6-bit DACs). Perf counters, panic capture and the unused TLB are
  out; the chip is ~98 % full.
- **The Tang Nano 20K** sits in the internal bay on a hand-wired perfboard
  carrier (HDMI connector removed; slot +5 V → PTC → 1N5822; the bus and
  the video-return wires, walking-zero test 28/28). **Its flash holds the d4f Kronos image**
  (57.86 MHz, ~51.4K dhrystones, flashed 2026-12-04, cold start proven;
  `~/dev/kronos-backups/2026-12-04-d4f-soak/`, direction 8). It boots
  Excelsior from its own microSD with the host's power, starts `kbusd`,
  `gpud` and TT2KB, takes its clock from the host over the bus, and is the
  GPU (framebuffers, blitter, text drawer, the IGD480 mode) and the sound
  card (stream, 8-voice mixer, 18-channel FM synthesizer).
- **Software:** the host's console logs into the 20K with `kterm` (the
  host's USB mouse goes along). DOOM plays on the 20K: demo1 24.55 fps
  headless, 18.84 fps on the panel with sound effects and music. The
  self-hosting C toolchains (pcc, the ANSI front end) and Metamath run on the
  host.
- **On the bench, not connected:** the 9K (a whole Excelsior machine on its
  own, branch `tang-nano-9k-psram`) and the Primer 25K + 64 MB SDRAM (no
  Kronos port yet).
- **Handling rules for the board with the 20K inside** (learned from a night
  when it stopped configuring): charger connected while the 20K is slot-
  powered; unplug the USB-Blaster ASP ribbon before power-on; plug the 20K's
  USB only while the host is on and unplug it before switching off. The 20K
  boots from its flash with the host, so it needs no reload after a host
  power cycle; only an SRAM-loaded test image is lost. Use `picocom
  --noreset` (a modem-line drop kills the 20K's serial bridge) and
  `openFPGALoader -r` only with the port closed; a wedged 20K serial bridge
  needs a host power cycle.

---

## Direction 1 — TCP/IP over the ESP-01S

**Goal.** A Kronos program can open a TCP connection, resolve a name, and
exchange data with any host on the Internet, reliably, without rebooting the
board between requests.

**Where we are (2026-12-05; unchanged since 2026-09-19).** IP (RFC 791 byte
order), ICMP echo, UDP, TCP, DNS and HTTP work on silicon: `net` (the
`/usr1/c2/net.@` script = `sleeptime 0; NETslip csr=740b trap=110b &; delay
2; slnet; ntp tz=2 -r`) brings the link up in one command; `ntp` sets the
RTC; `tget` (TCP), `dns` and `wget` (resolve + HTTP/1.0 GET) run on the
board, with the use-after-free and retry-loop fixes deployed (0 crashes in
~17 runs). The ESP-01S runs the e1z0 fork of the SLIP router since
2026-09-19 (the firmware's UDP/DNS NAPT bug is gone, DNS is reliable). The
ESP's RST wire is **FPGA 12**, driven through the 0x0F4 mask register;
`esprst` reboots the module and a reset revives a silent link. Left: the
marginal WiFi signal (RSSI -77..-80 dBm; a full `wget` needs a good window
— physical: antenna/AP), frames corrupted during disk I/O (the io2 blind
window, open question 3), the ESP's minutes-long WiFi silences (open
question 1), no C sockets (open question 6). Runbook steps 2.4-2.7 and the
status log hold the whole story, including every trap met (BITSET shifts
rotate, WITH-field shadowing, definepath never tied its path, NAT corrupts
a zero UDP checksum, bmv is not in the FPGA microcode, five 1991 TCP bugs).

**Fixed facts.**
- ESP-01S in the factory socket P15: TXD → FPGA 237, RXD ← FPGA 236, EN and
  3V3 on the always-on rail. Second DL11 at I/O 0x0F0-0x0F3, receive interrupt
  line 2 (`OneChipBook.vhdl` lines 24, 462, 521, 656). The DL11 has a
  **single-byte receive register, no FIFO** (`dl11_console.vhdl`).
- **The ESP's RST pin is soldered to contact 3 of the rear 2# DB9 (2026-09-14)
  = FPGA 12** (found by bisecting `esprst all`, 2026-09-14; the ribbon map in
  `ONECHIPBOOK_PINOUT.md` predicted FPGA 14 — off by one row). The ESP module
  has its own pull-up on RST; drive the pin **open-drain low for ≥1 ms, then
  release**, never push-pull high.
- Firmware: `martin-ger/esp_slip_router` (tree in `esp_slip_router/`,
  untracked). Console on TCP port 7777 at 192.168.240.1; `scan` (built with
  ALLOW_SCANNING=1), `set ssid`, `set password`, `save`, `reset`, `portmap`.
  Credentials live in the ESP's flash; it joins by itself at power-on.
  Kronos = 192.168.240.2, 115200 8N1, MTU 1500 on the ESP side.
- Emulator oracle: `vm/int` with `KRONOS_SLIP_PTY=1` (csr 177610b) and
  `vm/int/tools/slippeer.py` (answers ICMP, forwards UDP, checks checksums).
- **NETslip MTU = 576, NBUF = 4 (decided 2026-09-14).** ip.m's receive
  buffers are `(512+64)` bytes and `alloc` copies a frame into one with no
  length check, so the old MTU 600 was a latent arena overrun; 576 is also
  RFC 791's minimum, hence TCP's default MSS 536. The VM-only 300/2 edit was
  dropped. Raising the MTU means raising ip's buffer size too (kernel
  re-push).
- **I/O registers (2026-09-14 mask bitstream, `OneChipBook.vhdl` lines
  34-39):** 0x0F4 write bits 0-4 = which of the five spare 2# DB9 lines to
  pull low, open drain (bit0 FPGA 14, 1 = FPGA 12 = the RST wire, 2 = 13,
  3 = 15, 4 = 16), bit 8 = hold (else a 20 ms pulse), mask 0 = release
  (`src/esp_reset.vhdl`); read bit0 = active, bits 8-12 = the driven mask; 0x0F5 = rx-FIFO overrun count (write = clear 0F5/0F6);
  0x0F6 = rx-FIFO high-water mark; 0x0F7 = current fill. The ESP's DL11 has a
  16-byte receive FIFO (`RX_FIFO_DEPTH` generic); the console DL11 keeps the
  single register (`tb_dl11_rx`/`tb_dl11_glitch` regress unchanged).
- **All 52 M4K blocks were used** in 2026-09 (caches, microcode, VGA text +
  font), so the 16-byte FIFO is logic cells (+328 LE). (Since 2026-11-22 the
  console lives on the 20K and ~20 M4Ks are free again; the host's logic is
  ~98 % full.)
- **The io2 disk microcode polls inside one instruction** (`Kronos.mkas`
  `io2lp`), so interrupts are blind for a whole 4 KB transfer, ~170 ms at
  SD_CLK_DIV=64 = ~1960 bytes at 115200. No affordable FIFO covers that; the
  fixes would be an interruptible/DMA io2, a faster SD clock, or flow control.
- **Tools on the board** (`/usr1/c2`, sources in `os_util/`): `net`,
  `slstat [-c]` (NETslip counters via a private `doio` op `_stats`=2 + the
  FPGA registers), `esprst [-q]`, `slregs [-r]` (RCSR/XCSR peek). Compile
  recipe: stage the `.m` on a volume, one `vmdrive` boot of copies of
  `$W/world/{xd0,xd1}.dsk` with `{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx …`,
  `mkxd export`, `pushcod.sh /usr1/c2 …` (all of 2026-09-14 took ~3 min).
- Loss seen so far while the link is alive is UPSTREAM (replies that never
  reach the UART: tx > rx with zero bad/short/overrun counts), not UART
  overrun. The ESP's console (`show stats`: RSSI, free heap) is read over TCP
  from the Kronos itself: `tget show stats` (2026-09-14).

**Open questions.**
0. ~~Which 2# DB9 line is the RST wire?~~ **ANSWERED 2026-09-14: FPGA 12.**
   The mask bitstream is flashed; bisecting `esprst all` (only FPGA 12
   produced the boot banner) found it, and a real reset DID revive a silent
   module -- from a state where 8.8.8.8 gave 0/3 but the module answered its
   own address, `esprst` rebooted it and it re-associated in ~40-45 s and
   reached 8.8.8.8 again. `esprst` (no args) now pulses FPGA 12. So contact 3
   of the 2# DB9 is FPGA 12, not FPGA 14 (the ribbon map was off by one).
0a. **NAT-inbound reliability: two problems.** (ii) ANSWERED 2026-09-19: the
   ESP was reflashed with the e1z0 fork, DNS is reliable (status log); (i), the
   signal, stays open. (i) WiFi signal (RSSI -80,
   30 % loss at 1400 B) -- better antenna / AP. (ii) **A UDP/DNS-specific ESP
   firmware bug (2026-09-14):** ICMP to 8.8.8.8 is 10/10 but DNS/UDP to it is
   ~1/10; failing replies never arrive (NETslip tx up, rx flat, bad sum /
   overrun 0), so the ESP NAPT drops UDP returns in multi-second bursts, not
   our SLIP receive. `martin-ger/esp_slip_router`'s README flags it and points
   to the `e1z0/esp_slip_router` fork. `dns`/`wget` retry 8x with a random
   source port (1/10 -> ~5/10) but cannot beat the dead windows. The
   reflash with the e1z0 fork was done 2026-09-19 (the hotspot move was not).
1. **Why the ESP's WiFi side goes silent for minutes** (twice after a UART
   push, 2026-09-13 and -14; it self-heals). The "bytes lost while interrupts
   are masked" theory is REFUTED for the death (zero bad frames, zero bytes
   arriving). Candidates now: the 3.3 V rail sagging under CPU+disk load
   (ESP8266 brownout → radio wedge → SDK reconnect with backoff), SDK modem
   sleep losing the association, a weak RSSI inside the metal case. To
   measure: after the flash, `esprst` on a dead link (does it return in
   seconds?); find the ESP on the LAN and read `show stats`; try `set speed
   80`; a 100 µF on the module's 3V3.
2. ~~Is FPGA 14 really the wire?~~ — ANSWERED 2026-09-14: no, FPGA 12 (q. 0).
3. **Byte loss during real disk I/O is MEASURED and large**: a 64 s `csum`
   of `set100k.mm` with pings in flight → 43 requests out, 36 frames back,
   **14 of them corrupted (5 bad IP checksum, 9 short)**, on top of the
   upstream losses. This is the io2 blind window. The 16-byte FIFO cannot
   cover 170 ms; the FPGA overrun/high-water counters (0x0F5/0x0F6, once
   flashed) will say how many bytes each disk op costs. Fix candidates, in
   order of cost: raise the SD SPI clock (SD_CLK_DIV 64 → 8 shortens the
   window 8×, and speeds up every disk access — but touches the boot path and
   `SD_READ_LAT`), a DMA/interruptible io2 (microcode + cache coherence), or
   rely on TCP retransmission and accept UDP loss during disk I/O.
4. TCP on the BOARD: ~~works in the emulator only~~ — WORKS ON SILICON since
   2026-09-14 (`tget show stats`, `wget` through the NAT, 2026-09-19). Not yet
   exercised: retransmission, window handling under loss, a listening
   (server) session, several segments in flight (tcp sends up to `twin`).
5. ~~DNS: nothing exists.~~ — DONE 2026-09-14 (`dns`, `wget`); reliable since
   the e1z0 firmware (2026-09-19).
6. C world: k_run/c_run bridge has no sockets; decide the API (BSD-like over
   the Modula tcp) once tcp works.

**First steps, in order.**
1. ~~RTL: `esp_rst` on FPGA 14 at 0x0F4~~ DONE 2026-09-14 and flashed (the
   mask bitstream; the wire is FPGA 12 — the rest of this item is history)
   (`src/esp_reset.vhdl`, benches `sim/run_esp_checks.sh` 4/4 PASS, Quartus
   clean). **USER: flash `output_files/kronos_onechip.pof` (md5 dbebbd07…,
   `bash tools/flash.sh kronos_onechip --no-build`), unplug the Blaster,
   power-cycle**, then `cd /usr1/c2; net; esprst` → the link must drop and
   `ipping a=8 b=8 c=8 d=8` must answer again within ~10 s. That confirms
   FPGA 14 = the wire. If `esprst` says "no pulse seen", the pin is not the
   wire (try the beacon on the 2# DB9).
2. ~~`net.@`~~ DONE, deployed, in the runbook (2.6).
3. Instability: INSTRUMENTED and measured (status log); the bitstream is
   flashed and `esprst` revives a dead link. Still to do: `slstat -c`, run pings during `csum` of a multi-MB file,
   read overrun/high-water; on a dead link try `esprst` first, then reach
   the ESP console for RSSI/heap; decide between power decoupling, `set
   speed 80`, and a keep-alive ping from a `netwatch` task that calls
   `esprst` when N pings fail.
4. ~~tcp.m byte-order port, tested against slippeer.py~~ DONE in the
   emulator 2026-09-14 (`bash vm/int/tools/tcptest.sh`); on the board
   2026-09-14 (`tget show stats`) and through the NAT with `wget`
   (2026-09-19).
5. ~~DNS client~~ DONE 2026-09-14: `dns <name>` (A query over udp) and
   `wget <url>` (resolve + HTTP/1.0 GET with a Host header) -- both proven in
   the emulator against the real internet through slippeer; on the board
   (full HTTP, 2026-09-19). Next: the C socket bridge (q. 6).

**Files.** `excelsior/src/sys/net/{ip,udp,tcp,netKernel}.m`,
`vm/vhdl/onechipbook_kronos/os_util/{NETslip,slnet,ipping,ntp,slstat,esprst,slregs}.m`
+ `net.@`, `vm/vhdl/onechipbook_kronos/src/{OneChipBook,dl11_console,esp_reset}.vhdl`,
`sim/{run_esp_checks.sh,tb_dl11_fifo,tb_esp_reset}.vhdl`,
`vm/int/tools/{slippeer.py,mkoverlay.sh,worldbuild.sh,overlays/net/}`,
`doc/MIGRATION-RUNBOOK.md` steps 2.4-2.6.
**Memories.** `onechipbook-rtc-wifi`, `fpga-hardware-inventory` (ESP section),
`world-rebuild-closure`, `excelsior-handbook-and-worlds`.

**Status log.**
- 2026-09-13 — NTP from time.google.com sets the RTC on the board. Link
  unstable after console traffic.
- 2026-09-14 — RST wire soldered (DB9#2 contact 3 → FPGA 14, unverified).
  Direction opened.
- 2026-09-14 (session 1) — RTL: `esp_reset` (0x0F4) + 16-byte rx FIFO with
  overrun/high-water counters (0x0F5-0x0F7) in the ESP's DL11; 4 GHDL benches
  pass, full OneChipBook elaborates, Quartus 11,273 LE (93 %), slack +1.59 ns,
  `.pof` built (md5 dbebbd07…) — **awaiting the user's flash**. Software:
  NETslip MTU 576 + drain loop + counters + `_stats` op; `slstat`, `esprst`,
  `slregs`, `net.@` compiled in the VM against the board's world and pushed
  (all work; `esprst` correctly reports the missing register on the old
  bitstream). Measured: `net` → `ipping 8.8.8.8` 3/3, `ntp` OK on the 2nd
  try; after a `pushcod` the far side went silent (tx up, rx frozen, RCSR 40h,
  module answers its own address) and **came back by itself after ~6 min**;
  25 pings during small storms: 22/25, the 3 lost never reached the UART
  (no bad frames). The "bytes lost while interrupts are masked" theory does
  not explain the death — but it IS the second problem: during a 64 s disk-
  bound `csum` with pings in flight, 14 of 36 incoming frames were corrupted
  (5 bad checksum, 9 short). Two distinct faults, both now measurable.
- 2026-09-14 (session 2, later) — **TCP in the emulator, then ON SILICON.**
  tcp.m port (see Where we are); `slippeer.py` terminates TCP in user space
  (self-test `test_slippeer_tcp.py`), `tcptest.sh` = one-command end-to-end
  run; `tget` connected, sent a line, got 72 bytes, closed. Five 1991 bugs
  fixed (runbook 2.7). On the board: power cycle, one `net`, and `tget show
  stats`/`show` read the ESP console over TCP -- RSSI -80, 63 KB free, the
  firmware banner. NAT-inbound is lossy = the marginal WiFi signal (laptop
  ping to the module: 0 %/0 %/30 % at 56/500/1400 B), not TCP. tcp.cod in
  /bin, tget.cod in /usr1/c2. `sizeserver.py` sizes the inbound break.
- 2026-09-14 (session 2, user flashed the mask bitstream) — **the ESP RST
  wire is FPGA 12** (bisected `esprst all`: only FPGA 12 gave the 316-byte
  boot-banner overrun; 14/13/15/16 nothing). A reset REVIVED a silent module:
  from 0/3 to 8.8.8.8 with the module still answering its own address,
  `esprst` rebooted it, it re-associated in ~45 s (RSSI -78) and reached
  8.8.8.8 at 4/6. `esprst` now defaults to FPGA 12 (pushed). The software ESP
  reset the user asked for is done, end to end, on silicon. ESP reset: FPGA 14 is NOT the wire (no banner, module
  alive through the pulse); `esp_reset` v2 drives a 5-line mask + hold
  (bench 6/6, Quartus 94 % LE, slack +1.34 ns, md5 c5bcfa1c…, not flashed);
  `esprst [mask|all] [-h|-r]`, `slien 0|1`, `slregs` on the board.
- 2026-09-14 (session 2, after the user flashed) — the 2026-09-14 bitstream
  is LIVE: `esprst` reports the pulse, the FIFO counters read. "WiFi still
  down after esprst" turned out to be a THIRD fault, in NETslip: `ps` showed
  three NETslip tasks (two `stop`, one `run`). NETslip armed the interrupt
  vector BEFORE `definedriver`, so every later start in the same boot
  hijacked the vector and then halted on err.duplicate — its orphaned
  coroutine ate every byte (FIFO high-water 2, nothing waiting, NETslip's rx
  bytes frozen at 0, polled `slping` got 3-5-byte fragments). Fixed: NETslip
  now registers first and exits with "sl0 is already up" on a duplicate;
  pushed to the board (`NETslip.cod` 337 words). Needs a POWER CYCLE to clear
  the ghost, then `net` once. `slien 0|1` (disarm/arm the ESP rx interrupt)
  added for polled diagnosis next to a ghost.

 - 2026-09-14 (session 2, DNS + HTTP) — `dns <name> [<server>]` (A query over
   udp, like ntp; parses A records, handles name-compression pointers) and
   `wget [http://]host[:port][/path] [-H]` (resolve + HTTP/1.0 GET with a Host
   header -- which tget cannot send; -H strips headers on CRLFCRLF; imports
   both udp and tcp). **Proven end to end in the emulator against the REAL
   internet through slippeer**: `dns google.com` -> 142.251.x, `wget
   checkip.amazonaws.com` -> the public-IP body, `wget -H google.com` -> the
   301 page with headers stripped. On the board they run correctly but the ESP
   uplink hotspot (TS-5smA) had no internet then -- icmp/ntp/dns to 8.8.8.8 all
   timed out while the ESP gateway 192.168.1.1 answered 4/4, so the loss is
   upstream of the ESP, not the tools. dns.cod/wget.cod on the board.
 - 2026-09-14 (session 2, DNS reliability) — user: `dns` ~1/10. Localized:
   ICMP to 8.8.8.8 10/10 vs DNS/UDP ~1/10 (and ~2/10 to the local resolver);
   failing replies never arrive (tx up, rx flat, bad sum/overrun 0). Root
   cause = the ESP firmware's UDP/DNS NAPT (a KNOWN bug; its README points to
   the e1z0 fork). Shipped: `dns`/`wget` retry 8x with a random source port
   (-> ~5/10). Real fix = the e1z0 firmware or a stabler uplink.
 - 2026-09-19 (ESP REFLASHED) — the user flashed the ESP with the e1z0 fork
   (esptool, module on the CP2102, IO0->GND, EN->3V3, Kronos off; backup at
   ~/stuff/esp-backup/). Firmware now `V1.1.1mod1`, config preserved, IP
   192.168.1.109. **DNS fixed: ~1/10 -> reliable** (replies arrive, slstat rx
   up, bad sum 0); ICMP and DNS now track each other. **Full HTTP on silicon**:
   wget pulled 4096 B from a google IP and google.com's 301 page (773 B) by
   name. No crash (the use-after-free fix holds). Residual = the WiFi signal
   (RSSI -77), physical: better antenna/AP; the software/firmware side is done.
 - 2026-09-19 (the use-after-free fix was NEVER on the board) — the user still
   saw boot strings ("Loaded OK", "KB memory") from `wget google.com`, so the
   "fix holds" line above was premature: those earlier runs happened to close
   via a clean FIN and never hit the reset path. Cause found by `ls -l` dates:
   the board's `wget.cod` (Sep 14 23:33) and `tget.cod` (23:34) were compiled
   ~9 min BEFORE the fix commit f8ed4b5 (23:42) and were never redeployed to
   this SD -- they are the pre-`dead`-flag binaries that still `closesession`
   a session tcp already freed = double-free = the boot-string garbage. (The
   board's `tcp.cod` 16:53 is fine: it postdates the protocol-6 unregister /
   take-over commit ac0c8b7 16:51; `4f02165` only added debug prints.) Rebuilt
   both from HEAD in vm/int against `xd1_tcp` (KRONOS_YEAR=real, else mx trips
   the "come back after" time guard; wget 595 words vs the stale 594),
   `pushcod`'d to /usr1/c2. Verified on silicon: `tget 192.168.240.1:1` (a
   closed local port -> a deterministic lwIP RST over the reliable SLIP hop)
   now prints `[connection reset]` / `connect failed: 257` and returns to the
   prompt with NO boot strings; two back-to-back `wget google.com` each pulled
   the clean 773 B 301; `ps` clean afterwards. **Lesson: a committed source
   fix is not on the board until its .cod is rebuilt AND pushed** -- check
   `ls -l` .cod dates against the fix commit time before believing a board
   claim.
 - 2026-09-19 (the retry loop was ALSO unsound — two more bugs) — with the
   rebuilt binary the user hit the "KB memory" garbage AGAIN: `wget google.com`
   resolved, failed to fetch several times, then dumped garbage. Root cause was
   NOT the `dead` flag but the retry loop reusing STATIC request records across
   attempts. (1) Every request had `tout:=0`, so a stalled read was abandoned
   with `rrecv` still QUEUED inside tcp; on the board's lossy link the graceful
   close (FIN) never completed, the session lingered, and the next retry re-tied
   the same `rrecv` into a second session's queue = the arena corruption. Proven
   deterministically in vm/int: a silent server + `slippeer` dropping the FIN
   made the OLD wget deliver one session's bytes to another's receive
   (cross-talk); the fix (arm `rrecv.tout` so a stalled session RESETS itself
   and drains the queue before any reuse; never fake a close on a lull; retry
   only when the session is `dead`) ran 4 clean stalling retries with 4
   "RST from kronos" and no cross-talk. (2) The board then showed a *contained*
   `#TASK: TRAP(3h)` (OS survived — the fix had already turned the OS-killing
   heap smash into a per-task trap) on the reset-then-retry path: wget's fixed
   `waitsig(200)` connect wait raced a late SYN-ACK by `closeses`-ing a SYN_SENT
   session itself. Fix: arm `rcall.tout` (tcp deletes it on establish, `established`
   `delutimer s^.tran`) and make the connect wait event-driven on a `connected`
   flag, so a stuck connect is torn down by tcp's own locked timer. New test
   aids `SLIPPEER_DROP_FIN` / `SLIPPEER_RST_ON_DATA` (default off) model the
   board's lossy close/reset. Board after redeploy (wget.cod 620 words): ~17
   `wget google.com`/dotted-IP runs, retries and resets exercised, **0 crashes**;
   several recovered to the 773 B 301 after 1-2 retries; `ps` clean.
---

## Direction 2 — The interprocessor communication bus

**Goal.** One bus over the OneChipBook's 42 slot GPIO that connects the host
Cyclone, the Tang Nano 20K, the Tang Nano 9K (out of the plan since
2026-10-26: no room in the bay) and the Tang Primer 25K, each
running a Kronos core with its own local RAM, with **any-to-any** message
passing between cores plus the pixel and audio streams for the GPU and the
sound card. This is the design the user calls VERY important; everything in
directions 3, 4, 5 and 7 hangs off it.

**Where we are (2026-12-05).** **The bus carries the whole two-machine
system.** `doc/BUS.md` is the design (all user decisions taken, §12); the RTL
and its self-checking GHDL benches are in `vm/vhdl/kbus/` (`sim/run_kbus.sh`).
Host node 0 + arbiter (BCLK 12.9 MHz) is in the host's EPCS with a receive
buffer and a 256-word transmit buffer that a DMA engine fills from a staging
window with SDRAM bursts (a DOOM frame over the bus in 9 ms; ee247ca). The
20K is node 1, running Excelsior (no bench exerciser in the loop since
2026-10-25). On the Kronos side (`vm/vhdl/kbus/kronos/`, README there)
**`kbusd`** runs on both machines: `/dev/kbo0` (write = send; one write may
carry many packets), `/dev/kbi0` (read = next message; interrupt-driven
receive ring, duplicate filter), `kbi1` (channel 5's own ring), `kbusd stat`
(counters, failed tries by reason). Channels in use: 1 = IP (`kbnet`, the
netdrv link `kb0`), 5 = the console terminal (`kterm` on the host ↔ TT2KB on
the card, the host's USB mouse along), 6 = the card's clock from the host,
7 = DOOM's palette mailbox; the node's DMA path writes the card's
framebuffers. Open: q. 5 (the `:kbo0` BIO bug), q. 7 (host → card CRC
errors, recovered by the retry), q. 3 (a second card).

**How to pick it up (what the board has, how to drive it).**
- Board: the host's EPCS = the audio-receiver build of 2026-12-01
  (b13d317; bus node, TX DMA fill, `video_in`, VIRQ, USB, `audio_in`;
  `quartus_cpf -c -d EPCS4` after a compile, the user flashes with the
  Blaster). The 20K's flash = the d4f Kronos image
  (`~/dev/kronos-backups/2026-12-04-d4f-soak/kronos20k_d4f_58_oc163.fs`, md5
  4934e04f; rebuilt by `CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1
  ./build.sh` in `vm/vhdl/tang_nano_20k/`); test images go to SRAM with
  `vm/vhdl/tang_nano_20k/load20k.sh`. `kbusd.cod` and the bus tools live in
  `/usr1/c2` on the host and `/usr1/kb` on the 20K; the card's rc.@ starts
  `kbusd`, `gpud` and TT2KB; the host's `/usr1/rc.@` starts `kbusd`.
- A session can drive the console itself: `vm/uart/sercmd.py` with
  `PORT=$(ls /dev/serial/by-id/usb-Silicon_Labs_CP2102*-if00-port0)`, 57600
  (log in as guest; `ps` / `kill` swap the driver without a reboot). Push
  with `vm/uart/pushcod.sh` (GAP=0.0006, picocom closed). Build Modula-2 with
  `vm/vhdl/kbus/kronos/build_kronos.sh OUTDIR x.m ...` (emulator + mx against
  `~/dev/kronos-migration/world` copies; refuses empty output).
- The user does the physical steps (power, USB, flashing the host with the
  Blaster); ask before anything that needs hands.

**Open questions.**
1. ~~**Residual aborts**~~ — ANSWERED 2026-10-25: the stall (T_STALL 64 was
   too short for the unbuffered host TX); at 1024 they are gone. Was:
   **Residual aborts** (~2 % of first tries on small packets, ~7 % on full
   255-word ones; all recovered by the retry, all of reason ABORTED): a
   transmitter stall (the unbuffered host TX gives each payload word only
   64 BCLK) or a grant glitch? Today's registers cannot tell them apart.
   **Evidence 2026-10-25 (direction 4, host <-> 20K bulk two-way):** host TX
   386 aborted tries per 800 full packets, the 20K's buffered TX 0 on the
   same bus at the same time — the stall, not the grant, is the suspect.
2. ~~Host TX stays unbuffered until the video moves to the 20K?~~ —
   ANSWERED 2026-11-23/24: T_STALL 1024 ended the aborts; the host now has a
   256-word TX buffer (dbf28aa) filled by DMA with SDRAM bursts (ee247ca, a
   DOOM frame 9 ms). The buffer alone was slower (23 vs 19 ms): the CPU's
   move is the pace (direction 4's log, GPU.md 7).
3. With a second card on the bus: the deferred 47 Ω series resistors (§5b),
   REQ2#/GNT2# (20K pad 51), and the 9K/25K pin maps.
4. Reset and boot over the bus (§9): ~~does a card boot from its own SD or
   receive SYSTEM.BOOT from the host?~~ — the 20K boots from its own SD
   (2026-10-25; remote boot stays a direction 5 candidate). Card JTAG from
   the host: open (direction 5 q. 3).
5. **(From direction 4, 2026-10-25) The `:kbo0` form does not work, even as
   `sys`:** `kbdtest` with its default `:kbo0`/`:kbi0` gets `87h` (bad_desc)
   on every write, and `kbusd stat` (default `:kbo0`) gets an OK answer with
   uncleared memory in it (`sent 204587 ...`, the same on host and 20K). Through
   device nodes (`kbusd stat /usr1/c2/kbo0`, `kbdtest ... /usr1/c2/kbo0
   /usr1/c2/kbi0`) both are right. **DEFAULTS FIXED 2026-10-25** (kbusd
   makes `/dev/kbo0`, `/dev/kbi0`; stat and kbdtest default to them).
   **Worse than it looked:** a `:` open also leaks a reference that keeps the
   driver task from being removed — `kill` leaves it `stop` for ever, holding
   kbo0/kbi0, so a new kbusd fails 8Dh until a reboot (host task 28 is stuck
   that way now). Reproduced in vm/int with a 30-line driver + client; the
   park wait and the interrupt coroutine were ruled out the same way. Root
   cause in BIO's `_spec` path is OPEN (an OS-library bug — direction 5).
7. **CRC errors host -> card (2026-10-25, after the aborts were gone):** 15
   per 800 full 255-word packets at the 20K, 0 in the other direction, all
   NAKed and retried. Suspects: the deferred 47 Ω series resistors of §5b
   (reflections on the host's outgoing BD lines), BCLK-to-data skew at the
   card. Next: a long one-way host -> 20K bulk run to get a rate, then try
   the series resistors (or a slower BCLK as a control) — direction 3 owns
   the carrier.
6. ~~`kbdtest` stops draining when it exits~~ — FIXED 2026-10-25: drain until
   q idle polls, `tx`/`rx` modes for a two-process two-way run, and kbusd
   waits out refusals (receiver ring full) for ~1 s before using its TRIES.

**First steps, in order (from here).**
1. ~~**Next host bitstream:**~~ DONE 2026-10-25 (status log). T_STALL 64 → ~1024 BCLK for the host's
   unbuffered transmitter and the abort reason latched in STAT (sim first
   with `run_kbus.sh`, then full compile, `quartus_cpf -c -d EPCS4`, the user
   flashes). Re-run `kbdtest` / `kbdtest bulk n=1000` and compare `kbusd stat`.
2. ~~A card that is a real partner instead of the exerciser~~ — DONE
   2026-10-25: a Kronos core on the 20K, two Excelsior machines exchange
   messages (direction 4).
3. ~~IP over the bus~~ — DONE 2026-10-25 (direction 5: `kb0` in `kbusd`).
4. Second card (9K or 25K): resistors, REQ2#, arbitration under contention.

**Files.** `doc/BUS.md`; `vm/vhdl/kbus/{rtl,sim,boards,kronos}/`
(`boards/build_bench.sh` card bitstreams, `boards/ocb/` host bench,
`boards/{wirecheck,walk,sniff,bclkcount}/` bring-up tools);
`vm/vhdl/onechipbook_kronos/src/{OneChipBook,OneChipBookTop}.vhdl` (node,
`WITH_KBUS`), `kronos_onechip.qsf`; `vm/uart/{pushcod.sh,sercmd.py}`.
**Memories.** `interprocessor-bus-design` (the dated details),
`fpga-hardware-inventory`, `tang9k-card-design` (power chain),
`quartus-pof-not-automatic`, `capture-dont-infer`.

**Status log.**
- 2026-09-14 — Direction opened. No design document yet.
- 2026-09-19 — First step done as a DRAFT: `doc/BUS.md`. Inputs measured
  first: host fit 94 % LE and 52/52 M4K (so the host endpoint is small and
  unbuffered, all intelligence in the cards), the 25K Dock's 24 IO and no SD
  (so 8 data bits, 15 pins per card, boot over the bus). Open questions 1-4
  are answered in the draft (1: 8-bit packet bus; 2: host arbitrates,
  round-robin, REQ/GNT, "message waiting" = a bus request; 3: packets only,
  card memory through hardware-served channel 0; 4: own SD or `BOOT_HOLD` +
  channel-0 load); question 5 stays open until hardware. Next: the user's
  decisions in BUS.md §12 (section renumbered later the same day), then the BFM (first step 2).
- 2026-09-19 — The 25K arrived; the user showed it with the SDRAM module and
  a PMOD microSD module. BUS.md decision 4 RESOLVED (X boots from its own SD;
  one PMOD for SD, two for the bus, 15 of 16 signals). Decisions 1-3 still
  open. New open point: which PMOD balls are GCLK-capable (BCLK).
- 2026-09-19 — The user asked whether a 16-bit bus is possible if the 25K
  boots over the bus. Answered in BUS.md §4a: it fits (23 pins) only by
  giving up X's SD and every clean pin of the 20K (its 40-pin header = 34 IO,
  16-21 unencumbered), and buys nothing measurable — the host is slower than
  the 8-bit wire, DOOM's fps is X's CPU, the bus is ~20 % loaded. If X → G
  ever needs more: DDR payload between the Gowin cards first (no pins), then
  25.8 MHz, width last.
- 2026-09-19 — **The user decided: the bus is 8 bits wide.** BUS.md §11 now
  holds a historical note from the repo's own 1991 architecture manual
  (`excelsior/src/users/filippov/doc/ar1.doc`): Kronos 2.2 = Q-bus 22, 16
  data bits, two bus cycles per 32-bit word; 2.5 = 0.5-2 MB local memory +
  16-bit Multibus-1 for devices; 2.6 = own synchronous 32-bit local bus with
  an "interprocessor link adapter" board. Same shape as ours: full-width
  local memory, a narrow shared bus behind an adapter. Still open in §12:
  packet bus vs links (1), host receive buffer (2), carrier parts (3).
- 2026-09-19 — The user asked whether 16 wires connect two Kronos instances:
  15 signals (14 without a shared RST#) + grounds. Consequence folded into
  BUS.md §4/§7/§10: arbiter + clock source become a ROLE (`BUS_MASTER`
  generic), so the first hardware step is a bench link between two Gowin
  boards, before the full host FPGA and its 100 R pins are involved.
- 2026-09-19 — The user has ordered 26-wire flat cables. BUS.md §5a proposes
  the ribbon pinout (17 signals + 9 grounds, BCLK and strobes ground-flanked,
  room for a second REQ/GNT pair = a three-board bench bus) and the PMOD
  adapter rule for the 25K (3.3 V pins unconnected). To check on arrival:
  connector pitch (2.54 mm assumed) and keyed headers. For direction 3/7: a
  ribbon towards the slot only if ≤ 10-15 cm.
- 2026-09-19 — **Found while detailing decision 2: the host can probably free
  5 M4K at no CPU cost.** The VGA text RAM (6400 x 9) sits in 18 M4K as nine
  4096x1 bit-planes x 2; sliced 512 deep (`max_depth` on `tram`) it needs 13.
  Not yet built — the fit-only build of BUS.md §10 step 2 confirms or kills
  it. If it holds, the host endpoint gets real RX/TX packet buffers and the
  TLB stays at 512 entries.
- 2026-09-19 — **The user decided: shared packet bus (BUS.md candidate B).**
  On the host buffer the user's direction is larger than the question: move
  ALL video to the 20K and spend the freed M4Ks on buffers and cache. BUS.md
  §9a works it out: the laptop LCD and the VGA connector hang on the
  Cyclone's VGA pins only, so the 20K's picture must come back through the
  slot as video (PCLK on contact 8 + HS + VS + 8-bit palette index, 11
  contacts card → host, + 1 wire of console bytes host → card;
  `vga_console.vhdl` moves to the 20K unchanged; host keeps a 1-M4K palette
  and ~30 LE). Gain 25 M4K + ~770 LE; price = the screen depends on the 20K,
  27 of the 20K's 34 header IO, a 65 MHz signal over the slot. The bus does
  not wait for it. **For direction 3: reserve 12 more contacts. For direction
  4: new open question below.** Decision 3 (carrier parts) was re-explained
  to the user, answer pending.
- 2026-09-19 — **Decision 3 taken: series resistors (47 R) and pull-ups go on
  every card; the clock buffer is a socket with a bypass jumper, decided
  later by the oscilloscope.** All four BUS.md decisions are now answered
  (shared bus, 8 bits, buffered host endpoint with staged M4K sources, carrier
  parts). Next: the BFM + GHDL testbench (first step 2), then the fit-only
  host build. For direction 7: the user has ordered three 1N5822 (one per
  board, as the 2026-09-10 power decision wants); the polyfuses and the +5 V
  budget measurement are still open.
- 2026-09-19 — **The 20K's header is worked out (BUS.md §9a): all 34 IO are
  3.3 V, 17 are clean, and bus 15 + video 11 + console wire 1 = 27 fit** with
  every bidirectional bus line on a clean pin (BCLK on 77 = GCLKT_1). Source
  worth remembering: the Gowin IDE ships a bank/clock table per package
  (`IDE/data/device/<chip>/<package>.json`). The same table closes the 25K
  question: every PMOD has a GCLK ball, so the SD module can stay put. Parts:
  SN74AHC14N is not obtainable — use the FPGA pin's input hysteresis first,
  74AC14 (DIP) if a chip is needed, never 74HC14/HCT14/ACT14. For direction
  7: the user can get 0.5 A-hold PTC fuses locally — fine for the 9K, thin
  for the 20K and the 25K (hold current derates in a warm case, ~0.5-1 Ω adds
  0.2-0.4 V drop on top of the diode's 0.4 V); measure each board's 5 V
  current with a USB meter first, prefer 0.75-1.1 A parts if obtainable.
- 2026-09-19 — The user rejected the 640x480 graphics mode of the video
  return path: **the Kronos keeps the panel's full 1024x768**. BUS.md §9a
  now has one wire format and the scaler-compatibility unknown is gone.
- 2026-09-19 — **First step 2 DONE: the bus model, `vm/vhdl/kbus/`**
  (`bash sim/run_kbus.sh`, ~40 s, GHDL --std=93). `kbus_engine` (one node's
  protocol engine: word streams in/out, one attempt per packet, every
  timeout) + `kbus_arbiter` (round robin, one packet per grant, watchdog),
  both synthesizable; testbench = three nodes on modelled wires with delay,
  clock skew, a setup/hold police, dying nodes and bit flips; 18 scenarios
  over every failure path of BUS.md §6, four delay/skew sets, a 1500-packet
  soak. **Proven able to fail**: a setup-window violation, a rogue driver and
  seven RTL mutants are all caught; the first version of the bench let five
  broken designs through, which is how the setup/hold check and the
  back-to-back burst scenario came to exist. Findings: the round trip is 4
  cycles = one word, so a receiver needs exactly two words of storage; a
  packet costs 14 + 4·LEN cycles (64 KB frame ≈ 5.1 ms); nothing depends on
  cycle alignment between nodes (a node a whole cycle late works), so BCLK
  needs no phase trim; three ownership rules are pure margin (8-9 idle cycles
  between owners without them) and stay as insurance. BUS.md §6 now carries
  the model's numbers instead of guesses. Not committed (a parallel session
  shares the working tree). Next: the CPU register layer of BUS.md §8 on top
  of the engine, then the fit-only host build (the step that can veto).
- 2026-09-19 — **Register layer DONE and the host fit MEASURED.**
  `kbus_regs` (one register map for every node; optional packet buffers,
  hardware retry with back-off, CANCEL, MISUSE flag, no access can hang the
  CPU) + `kbus_node` (what a board instantiates; host = one clock domain on a
  2x clock, cards = own CPU clock) + a second bench with three CPUs running
  ONE driver. `run_kbus.sh` now has 36 checks (~6 min): 12 passing
  configurations, 2 that must fail, 19 mutants that must die, 3 margins.
  Two findings that changed things: **(1) a protocol hole** — a receiver that
  lost count (damaged LEN byte) kept RDY# low = "ready", which a level-sampled
  acknowledge took for an ACK = a packet lost in silence; the acknowledge is
  now a signature (RDY# high during the CRC check, then low), window measured
  at 4 cycles. **(2) the host fit** (Quartus 11.0, node alone, EP1C12): 867 LE
  unbuffered, **865 LE + 2 M4K with a receive buffer**, 1053 LE + 4 M4K with
  both — against 763 LE / 0 M4K free. It does not fit as the host stands; the
  engine was slimmed once already (shared CRC, no transmit buffer, header
  stored once) and area-optimised synthesis is worse. Host blocks worth
  knowing: sd_disk_controller 2180 LE, vga_console 796 LE + 26 M4K,
  ps2_keyboard 409, i2c_rtc 404, the ESP UART 352 (FIFO in registers),
  perf_report 149, suspend_ctrl 71. **Consequence for the order of work:**
  the first hardware is the Gowin bench link (needs nothing from the host);
  the host's bus bring-up bitstream drops `vga_console` (serial console only);
  the final machine gets the room from the video return path. **Decision for
  the user:** which of those, or perf_report + suspend out and a 99 %-full
  chip. Packet cost re-measured: 17 + 4*LEN cycles, 64 KB frame = 5.2 ms.
- 2026-09-19 — **The host CAN make room and keep its screen — measured.** Four
  full compiles of the host in a scratch copy (the user asked for the test;
  nothing flashed, the working project untouched): baseline 11,297 LE / 52
  M4K (reproduces the September report); text RAM re-sliced = 13 M4Ks instead
  of 18 (+10 LE; `max_depth` works in Quartus 11.0; the fitter then relaxes
  the microcode ROM 16 → 18, so 49 used now, 47 under pressure); performance
  instrumentation out = -338 LE; **panic capture out = -736 LE** (64 bytes in
  plain registers + LED/DIP readout, a relic of the days without a serial
  console). All out: 10,233 LE = **1,827 free**, CPU Fmax 26.63-28.16 MHz
  against 25.77, same CPU-internal worst path everywhere. The bus node with
  a receive buffer (865 LE + 2 M4K) then fits with ~960 LE to spare and the
  chip is LESS full than today. The change (generics `WITH_PERF`,
  `WITH_PANIC`) was first kept as a patch, NOT applied — it was applied in
  the next entry. So the earlier "drop the
  console for bus bring-up" is unnecessary. Decision for the user: apply the
  patch to the host project (loses the LED panic dump; a panic would then
  show only on the panic LED).
- 2026-09-19 — **The bus node is in the host design and the host closes
  timing with it (the veto step has passed).** The user said go on: the trim
  patch is applied (`WITH_PERF => false`, `WITH_PANIC => false` explicit in
  `OneChipBookTop.vhdl`), and `kbus_node` sits in `OneChipBook.vhdl` behind
  `WITH_KBUS` (default off): registers at I/O offsets 0E0h-0E8h, data window
  7F4000h-7F4FFFh (uncached hole, clear of memory_top's probe at 7F0000h),
  interrupt line 3 = trap 13h, own ack (writes are held), node 0 + arbiter +
  BCLK = clk/2 on FPGA 144, 256-word receive buffer, slot pins per BUS.md §4
  in the .qsf with weak pull-ups. Two full scratch compiles: bus OFF = 10,233
  LE, identical to the trimmed build (the code costs nothing when off); bus
  ON = **11,114 LE (946 free, 92 %), 51/52 M4K, CPU Fmax 28.54 MHz, pixel
  70.96 MHz, no critical warnings** — less full and faster than the September
  build. The host's GHDL sim still analyses and elaborates without the kbus
  sources (component, not entity instance). NOT flashed, NOT committed (a
  parallel session shares the tree). **For direction 3: the pin table in the
  .qsf is the PROPOSAL of BUS.md §4 — sign it off before anything is wired.
  For direction 5: the driver's addresses and trap number are fixed above.**
  Next for this direction: a CPU-less exerciser for the Gowin bench link.
- 2026-09-20 — **The bench link is ready to be wired.** `kbus_exerciser` (a
  driver without a CPU, through the same registers a CPU uses; payload =
  `kbus_pattern`, now in the synthesizable package and proven identical to
  the old testbench function on 640,256 points), `kbus_bench_report` (one
  text line per second on a UART: sent / given up / received / bad / WRONG
  CONTENTS / duplicates / error counters / misuse), `kbus_bench_top` (node +
  exerciser + report, real tri-state pins), and `kbus_node` got `BCLK_DIV`
  (a ~1 MHz bus for the first bring-up under the analyser). Third bench
  `tb_kbus_exer`: two bench tops (one master on the slow clock) + a CPU node
  on one set of wires, ~290 packets, no error; the exerciser notices a
  falsified word with a good CRC. `run_kbus.sh` = 40 checks (22 mutants), all
  as expected. **Real builds: `vm/vhdl/kbus/boards/build_bench.sh <board>
  <role> [slow]` makes bitstreams for the Tang Nano 20K, 9K and Primer 25K
  (Gowin V1.9.9.03 gw_sh); all three build, ~1750 LUT (9 % / 21 % / 8 %), bus
  clock domain >= 57 MHz against 13.** Pins in `boards/*.cst` (20K = BUS.md
  §9a; 25K = PMOD j6 + j5, BCLK on H5, needs the dual-purpose-pin options;
  9K = header 25-30, 33-35, 40-42, 48, 49, 76, 77, BCLK on 35 = GCLKT_4).
  Nothing loaded into any board. **The user's step: choose two boards, wire
  the ribbon of BUS.md §5a with 47 R in series on each card, load `master
  slow` + `card1`, watch both UARTs at 115200.** Unknown: the polarity of the
  25K Dock's two LEDs (assumed active low).
- 2026-10-24 — **The 20K is soldered onto the internal-slot carrier** (user's
  photos: perfboard cut to the bay, 2x25 right-angle header on the edge, HDMI
  connector removed for height — the keyboard leaves < 1 cm, the assembly is
  ~9 mm; SD-slot side up, buttons/LEDs facing the carrier, a USB-C breakout
  underneath). The user asked for the wiring scheme and the power wiring
  (has a 1N5822 and a 100 uF). Delivered as BUS.md §5b: contact -> Cyclone ->
  47 R -> 20K pad for all 15 signals (values = the host .qsf and the 20K
  bench .cst, so `card1` runs unchanged), GND 41+43, +5 V 45+47 -> PTC ->
  1N5822 -> 5V pad + 100 uF, cut header pins 48/50 (+/-12 V), the multimeter
  method to find contact 1, part heights, and a three-stage order (signals on
  USB power first). New `boards/wirecheck/`: a 20K bitstream that decodes the
  host's expansion_beacon on all 15 pins at once and prints a per-wire verdict
  (`77:144 ok ... | ALL OK`) — the "beacon self-test" of first step 3, built
  and simulated (one wrong + one stuck line caught), not yet on the board.
  **Direction 3: the §4/§5b contact table is now being soldered — sign-off
  is overdue; the self-test is the verification.**
- 2026-10-24 — **THE CARRIER'S WIRING IS PROVEN ON SILICON: beacon self-test
  `| ALL OK` on all 15 pads**, steady line after line (host running
  expansion_beacon_epcs4.pof, the 20K running wirecheck_20k.fs). First run:
  13/15 — RDY# had landed on contact 37 instead of 38 (right column, wrong
  row) and VLD#'s wire was open at the header end (`???` = a floating wire
  picking up its neighbours' traffic); both resoldered. This also proves the
  header position, the row/contact numbering of §5b and the ground. The 47 R
  are deferred (one card). Next: +5 V chain from the slot, then packets.
- 2026-10-24 — **FIRST PACKETS THROUGH THE SLOT: the OneChipBook and the 20K
  exchange packets both ways with zero errors** — bench pair (host
  `bench_ocb_slow` with no Kronos, BCLK 1.07 MHz; the 20K `card1`), ~3,500
  packets/s each way (~450 KB/s each way), B/M/D/E/X zero on both sides.
  Getting there: the first run refused every packet (both sides F climbing,
  no receiver error ever counted). Ruled out in turn with purpose-built
  bitstreams: BCLK double clocking (`boards/bclkcount/`: own 1,073,828 vs
  sampled 1,073,829, CLEAN); the logic (`boards/sniff/` simulated clean at
  the flashed clock). The sniffer on silicon showed `VLD#` arriving ~2.5
  BCLK late and narrowed on contact 39 → pad 75 while data and FRAME# were on
  time; a signal swap (`SWAP=1`: VLD# over BD0's path) proved the signal good
  and the path bad; the walking-zero test (`boards/walk/`) then showed the
  rework had left the wire on pin 39 instead of 37 and RDY# disconnected.
  Fixed: **VLD# now contact 37 / FPGA 175 → pad 48** (BUS.md 5b), RDY#
  restored; all pin files updated. The original 39/75 smearing was never
  isolated (the 39 → pad 48 route was never tested at speed). Side note: the
  20K's USB debugger (BL616) misbehaves since the module runs on slot power —
  came up as "Bouffalo CDC DEMO" once, dropped off USB once, and its UART
  loses characters; the cure so far is OneChipBook off, replug USB, OneChipBook
  on. Next: the 10.7 MHz run, an overnight soak, then the host with Kronos.
- 2026-10-24 — **10.7 MHz: clean.** Host `bench_ocb_fast_vld175` ↔ 20K
  `card1`: the 20K sent 13,493 and received 10,733 packets per second for
  ~80 s (~1.9 M packets) with F/B/M/D/E/X all zero. Both rates are exactly
  the exercisers' own pacing (GAP 2000 clocks: 27 MHz / 2000 and 21.48 MHz /
  2000), so the bus was not the limit: ~3.4 MB/s carried, about a third of
  the 10.7 MB/s wire. Still to check: the host's own report line at this rate,
  and an overnight soak.
- 2026-10-25 — **KRONOS ON THE BUS: the OneChipBook running Excelsior exchanged
  packets with the 20K in both directions, zero errors.** Host bitstream =
  the everyday Kronos + `WITH_KBUS` (11,197 LE, 28.3 MHz, BCLK 12.9 MHz); the
  20K = the bench exerciser at 100 packets/s; on the Kronos `kbtest`
  (`vm/vhdl/kbus/kronos/kbtest.m`, Modula-2, compiled with mx in the
  emulator against the board's world): **sent 1000 ok, 0 given up, 21
  retries; received all of the 20K's packets good, 0 bad / wrong / dup**,
  every word checked against kbus_pattern. Two lessons on the way: (1) the
  unbuffered host transmitter waits only 64 BCLK (~5 us) per payload word, so
  a driver must compute the payload first and move it to the window in one
  block (`lowLevel.move`); computing each word on the fly aborted every packet
  with data (first run: exactly the 16 empty packets of 1000 got through).
  (2) A packaging mistake of mine (mkxd export to a file name makes a
  directory) put an empty kbtest.cod on the board → loader error 80h "no
  memory". Separately, the machine stopped configuring its FPGA one night
  (all LEDs on, nothing helped) and recovered after charging and unplugging
  the USB-Blaster ribbon: probably a drained battery with the 20K on the boost
  converter. Handling rules since: charger on while the 20K is slot-powered,
  ASP ribbon off before power-on, the 20K's USB only while the host is on,
  only a passive image in the 20K's flash.
- 2026-10-25 — **Card safeguard: a card drives nothing unless BCLK runs.**
  `rtl/kbus_alive.vhdl` (BCLK toggled within ~10 us of the card's own clock)
  gates every card output enable and holds the card's bus logic in reset;
  `kbus_bench_top` uses it, BUS.md §5 makes it a rule for every card.
  `tb_kbus_alive`: no BCLK for 3 ms → every line undriven (checked as
  levels every 10 us); BCLK on → the card requests the bus; BCLK off →
  released within 20 us; a mutant without the gate fails. `run_kbus.sh` now
  also runs the slot-pair bench at both rates and the alive bench (44
  checks, all as expected) and fails on an unknown command (a misplaced
  call had been skipped silently). The 20K card bitstreams were rebuilt with
  the gate (ungated ones kept as *_UNGATED.fs).
- 2026-10-25 — **Long run from the Kronos: `kbtest n=100000` → 100,000 sent
  ok, 0 given up, 2,097 retries (2.1 %, the same rate as 21/1000); 4,036
  received good, 0 bad / wrong / dup.** ~2,500 packets/s, ~300 KB/s from
  Kronos software with a computed pattern per word. The retries are steady:
  most likely the 50 Hz timer interrupt stretching a block move past the
  64-BCLK (~5 us) word limit; a driver should keep interrupts off for the
  move. Merged into master the same day (ac75aee); WITH_KBUS on by default.
- 2026-10-25 — **The bus as Excelsior devices: `kbusd` works on the first
  run.** `kbusd &` registers `kbo0` (send) and `kbi0` (receive) and takes
  interrupt line 3; `kbdtest` (BIO only) against the 20K's exerciser: n=1000
  → 1000 sent ok, 226 received good; n=100000 → 100000 sent ok, 9946
  received good; 0 failed / wrong / dup in both. Throughput through the file
  system is ~1000 messages/s (two FS calls per message: write + a READY
  poll) against ~2500/s with direct register access (kbtest) — the per-call
  cost of the device API. Next for the driver: one write carrying many
  packets (bulk, e.g. a frame), and driver counters in `kbusd stat`.
- 2026-10-25 — **Bulk writes and counters work; retries understood in part.**
  Driven over the console UART by Claude (`ps`/`kill` swap the driver
  without a reboot). One write now carries many packets (bulk 200 x 8 full
  packets: 1600 sent, 0 failed); `kbusd stat` shows sent / retries / given up
  / received / duplicates / ring full and the failed tries by reason — all
  of them are ABORTED (none refused / NAKed). Cause #1 found: after a trip
  through BIO the block-move code is out of the caches and the first payload
  word misses the transmitter's 64-BCLK window — warming the move up before
  each header cut aborts from 106 to 2 per 1000. Left: ~7 % aborted tries on
  full 255-word packets (recovered by the retry); stall vs. grant glitch
  cannot be told apart with today's registers. **Next host bitstream:
  T_STALL 64 -> ~1024 BCLK for the unbuffered host transmitter and the abort
  reason in STAT.** Also fixed: `pushcod.sh` refuses directories and empty
  files (an emulator stopped too early had left a 0-byte .cod that "pushed
  OK"); `vm/vhdl/kbus/kronos/build_kronos.sh` compiles in the emulator and
  refuses missing/empty outputs. (The host's ERRCNT counters are 4 bits
  wide, CNT_W => 4: `0F` = saturated.)
- 2026-10-25 — **Step 1 DONE on silicon: T_STALL 64 -> 1024 BCLK and the
  abort reason (register 9 TXABT, ID version 2).** Engine: every ABORT
  records its cause (no word from the producer / receiver held RDY# / grant
  withdrawn / cancelled) and the unsent words; regs latch it (both paths);
  kbusd counts it, `kbusd stat` prints it. Sim: new R12 checks a producer
  stall and a cancel; S11/S12 sized from T_STALL; the "never gives up"
  mutant had silently stopped being one (its 1000 was now under the limit)
  — fixed; `run_kbus.sh` all as expected. Host 11,279 LE (94 %), 28.23 MHz;
  the 20K got the same engine (flash). **Result, host <-> 20K bulk two-way,
  800 full packets each way: host ABORTED tries 386 -> 0** (0 of every
  cause), 800/800 both ways, 0 wrong. **Now visible: 15 CRC errors at the
  20K on packets FROM the host (NAK + retry, all recovered), 0 the other
  way** — ~1 in 50 full packets, ~2e-5 per byte, host -> card only: signal
  integrity on the host's outgoing lines (open question 7). Images:
  `~/dev/kronos-backups/2026-10-25-kbus2-txabt/`.

- 2026-11-24 — **THE CONSOLE TERMINAL OVER THE BUS: from the host's console,
  `kterm` logs into the 20K.** Channel 5 = the console; `kbusd` gained a third
  device `kbi1` (that channel's own receive ring, dropping when full, `CONTROL
  5` = drops); `SIOkbus` serves `SIOqqBUS`'s interface over kbusd's devices and
  `TT2KB` = `TT2ANSI` with that import, registering tty1/key1 on the card for
  the profile's `login`; `kterm [node]` on the host (keys out, ANSI back,
  Ctrl-Q leaves). Proven after a cold reload: Enter, `sys`, `ls`, `kbusd stat`
  on the card, 36 keys / 49 packets, 0 dropped. Three silicon lessons in the
  kbus README: a driver's doio runs in the client's process (no library
  calls there — the bus I/O moved into TT2KB's own sender process), `bio.read`
  calls a short read an error (use `fread`), and the 20K's `/dev/tty1` was a
  plain file, not a node (`mknode /dev/tty1 tty1`). On the way the host's old
  kbusd refused the card for minutes with its ring full of unread console
  packets: flow control as designed, and `tb_kbus_regs` R13 now holds a packet
  unacknowledged, lets senders be refused and checks the release (passes in
  every HOSTBUF variant). The new kbusd runs on both machines (the host after
  a power cycle), the 20K's rc starts TT2KB after gpud.

- 2026-11-24 (later) — **the cards' clock over the bus, and the host's RTC had
  lost its time.** Channel 6 inside kbusd: a card asks node 0 at start (6
  tries, 10 s apart), the host answers with its clock, the card sets its own
  (`kbusd: the clock is set from node 0`). Built and pushed to both machines;
  the host's copy went live with the power cycle and answered the card's first
  request — and the card's `dt` stayed 2017: `XD.doio` re-reads io2 gettime on
  every disk access and plants it as the OS clock, so a card's clock is slaved
  to its disk controller's 2017 fallback. Hence the **soft clock** in the 20K's
  bitstream (`src/soft_clock.vhdl`, I/O 030h-036h, marker 5Ch): six fields
  and a commit pulse the controller's `rtc_valid` once, its counters run on
  from the host's time; kbusd writes it after the reply. Bench on the real
  controller and SD model passes (`tb_soft_clock`, in run_sd_checks.sh).
  **ON SILICON (SRAM load): the card's `dt` reads `Tue Nov 24 14:15.56 2026`,
  6 s behind the PC, its prompt `20K 14:15 c !`; the request answered on the
  first try.** **IN THE MODULE'S FLASH since the same afternoon:** reloaded
  from the flash, the card logs in as `20K 14:22 sys !` and `dt` reads
  `Tue Nov 24 14:22.58 2026`, 7 s behind the PC. Backup
  `~/dev/kronos-backups/2026-11-24-softclock/` (bitstream + the four .cod). While checking `dt`: the host itself showed Jul 19
  2017 + uptime — io2 gettime's fallback — because the DS3231 had lost its
  time (an illegal date keeps i2c_rtc's `valid` low). `rtcset` from the PC's
  clock restored it; the host's `dt` is right again. The chip only keeps time
  while powered, so its backup battery is the suspect. The 20K's prompt is now
  `20K %t %/ ! ` — set in `/sys/profile.@`, the sys user's hidden home profile,
  which overrides whatever the boot profile sets; `bye` logs a shell out.

---

## Direction 3 — Physical layout on the 50-pin internal/external connector

**Goal.** A signed-off assignment of every bus signal (direction 2) to a slot
contact, valid for both slots, and a way to verify it on the mated hardware.

**Where we are (2026-12-05).** **The internal slot carries 28 proven
lines.** The bus contacts of BUS.md §5b (BCLK c42, BD0-7 c26-33, RDY# c38,
VLD# c37 (moved from c39, whose wire smeared the signal), FRAME# c40,
REQ1#/GNT1# c1/c2, RST# c15, GND 41+43, +5 V 45+47; ±12 V on 48/50 cut),
unchanged since 2026-10-24; and the video return path + console wire of
GPU.md 10 (PCLK, HS, VS, VD0-7, CON_TX), hand-wired on 2026-11-22 after the
carrier PCB could not be ordered (CON_TX on contact 7 → pad 25, VD6 → pad 26
as adopted; `GNT3#` moved to contact 21). The walking-zero pair
(`vm/vhdl/kbus/boards/walk/`) passes 28/28; the
`expansion_beacon_epcs4.pof` / `boards/wirecheck/` pair remains the
bus-only self-test for a newly mated carrier. Contacts 9-14 stay reserved for
card JTAG (BUS.md §4; not wired). The external slot (25K) has no table yet.

**Fixed facts.** See direction 2's list (contact 4, 15, 41/43, 45/47, 48/50,
49, clocks on 42 / 8 / 34, 100 Ω everywhere). The external slot is a standard
50-pin MSX card-edge slot (measured 2026-07-22; a KiCad base exists in
`~/dev/msx-cartridge/cartridge-breakout`; **never plug a real MSX cartridge
in — the power pins differ**). The internal slot is a 2-row 25-column
header socket on the motherboard edge (photos 2026-09-14); the user's
carrier mates it (2026-10-24).

**Open questions.**
1. ~~Internal socket: pitch, orientation, mating part~~ — solved by the
   user's carrier (2026-10-24).
2. ~~Where the video return path's 12 contacts go on the internal slot~~ —
   ANSWERED 2026-11-22: GPU.md 10's hand-wiring table, walked 28/28 (direction
   7's log). Was: BUS.md §9a's 20K pin plan predates the
   carrier: pad 48 (planned PCLK) now carries VLD#, and 52/53 turned out to
   be config pins — the plan has to be redone.
3. Whether the 25K's external carrier and the internal carrier use identical
   pin assignments (they must, same wires) and how the two carriers differ
   mechanically only.

**First steps.** (1) ~~Fix the video return path's contacts and extend the
wire-check to them~~ — DONE 2026-11-22 (GPU.md 10, the walk over 28 lines).
(2) The external-slot table
for the 25K (MSX edge; never plug a real MSX cartridge in).

**Files/Memories.** `ONECHIPBOOK_PINOUT.md`; `tang9k-card-design` (§10 pin
plan, §11 physical, connector reuse); `fpga-hardware-inventory`.

**Status log.**
- 2026-09-14 — Direction opened.
- 2026-10-24 — Bus contacts of the internal slot assigned and soldered on
  the 20K's carrier, beacon test ALL OK; VLD# moved c39 → c37 after a walking-
  zero test (details in direction 2's log and BUS.md §5b).

---

## Direction 4 — The components: GPU, audio codec, external CPU on the 25K

**Goal (revised 2026-10-26).** Two cards on the bus: the 20K as the graphics
AND sound card (video returned to the host's panel over the slot, framebuffer,
blitter, an 8-voice mixer into the laptop's own speakers), the Primer 25K as
an external, faster Kronos core with 64 MB RAM. Each also runs a Kronos core
with local RAM (the user's requirement), so each card is a Kronos machine
with a bus interface and a specialised peripheral. **The 9K is off the
carrier** (user, 2026-10-26: two modules do not fit the bay); it stays a
bench board. **The design is `doc/GPU.md`** (written 2026-10-26).

**Where we are (2026-12-05).** **The 20K is the second Excelsior machine AND
the GPU + sound card, all in its flash** (the d4f image, 57.86 MHz, ~51.4K
dhrystones, cold start proven 2026-12-04 — direction 8). Done on silicon:
video returned over the slot to the host's panel (2b/2c, 2026-11-22);
framebuffers, the DMA path, the blitter, the text drawer and the host's
vblank interrupt (2d, 2026-11-23); the IGD480 mode — the 1990 driver
unmodified, BMG in software, ped / bCAD / the 1988 games, driven by the
host's USB mouse (GPU.md 13 steps 1-6, 2026-11-24..26); the card's clock from
the host (soft clock, 2026-11-24); sound in the video's HS pulse onto the
host's 6-bit DACs, the 8-voice mixer and DOOM's effects (step 2e complete,
2026-12-01); the 18-channel FM synthesizer playing DOOM's music
(2026-12-04). The card's logic is ~92-95 % full: the Labtam bell (Excelsior's
own ESC ?41/?42 + BEL sound) did not fit at 57.86 MHz and is archived on
`archive/labtam-bell-20k` (user, 2026-12-05: do it later on the OneChipBook's
FPGA). Open: the 25K bring-up (first step 4), the 2.6 graphics microcode
subset (below; not scheduled).

**Where it stood (2026-11-23) — history, kept for its details.** **Step 2d is COMPLETE: the 20K scans
framebuffers to the panel, the host streams frames into them through the bus
node's DMA path (28 fps, host-bound), the blitter fills / copies / scrolls and
draws the console font (a full-screen fill 11.9 ms, a console scroll 1.4
frames, 6912 glyphs in 9 frames), the host takes the card's vblank as
interrupt line 4, and the 20K keeps 22.8-22.9K dhrystones with the scanout and
the DMA live — all in the two flashes.** Before that, 2c: **the OS console
reaches the panel through the card** (`vid_console` in the 20K's flash, `video_in` in the
host's; cold start proven; 20 M4Ks free on the host). Before that: **the 20K
is a second Excelsior machine on the bus, booting from its own flash with the
host**: the write-back cache
done properly (q. 6, 22.9K dhrystones, flashed 2026-10-26), UART pushes in
one boot (`pushcod.sh`), the k20 volume with the bus tools and the probes
of `vm/uart/m2/`. **Step 1 of this direction is complete; step 2 (GPU v1)
is under way since 2026-10-26: the design is `doc/GPU.md` (the brief at the
end of this section is its origin), the probe pair of 2b is built and
simulated (`vm/vhdl/gpu/probe/`) and waits for the wires of 2a.** The 20K is soldered
onto the internal-slot carrier (HDMI connector removed for height, so its
picture can reach a screen only through the return path of BUS.md §9a),
slot-powered, node 1 of the bus. **It runs Excelsior since 2026-10-25**: `vm/vhdl/tang_nano_20k/` = the 9K PSRAM machine
(split I/D cache, 30.857 MHz) with a new 32-bit controller for the
in-package SDRAM (`src/sdram20k.vhdl`, open rows, CL2, clock out at 180°) and
`kbus_node` + `kbus_alive` beside the CPU at the host's addresses; boots the
December world from its own microSD (image + README in
`~/dev/kronos-backups/2026-10-25-tang20k-card/`) to `username:`, mounts its
k20 volume (`kbusd`, `kbdtest`) at `/usr1`, 22,935 dhrystones (8 runs).
In the 20K's flash since 2026-10-25 (`./build.sh --flash`); `console.py
--flash impl/pnr/kronos20k.fs` loads a test build into SRAM. The 9K runs Excelsior from PSRAM (branch `tang-nano-9k-psram`,
`vm/vhdl/tang_nano_9k/` on that branch only, not on master; restored with the SD fix,
bitstream in `~/dev/kronos-backups/2026-09-20-tang9k-excelsior-sdfix/`). The
20K's 828 Kbit BSRAM holds a whole 320x200x8 frame, which removed the
PSRAM-controller tax from the July design. The 25K is here (GW5A-25, 1008
Kbit BSRAM, 28 DSP, Dock with 3 PMOD + the 64 MB SDRAM module; no HDMI and no
SD on the Dock), not yet brought up. July decisions still standing: DOOM
needs no floating point; audio = 8-voice MAC mixer with SFX uploaded once
(now on the 20K); NOT CPU math offload over the bus. The 200→240 scaler
became the 320x200 → 1024x768 rational scaler of GPU.md 4.

**Rule for every card bitstream:** use `kbus_alive` (`vm/vhdl/kbus/rtl/`) so
the card drives nothing until BCLK runs (BUS.md §5). A bitstream that does
that — every bus output gated by `kbus_alive` (with the 2026-10-25 power-up
fix) — may live in a card's flash (user's decision 2026-10-25); anything
else (probes, wire tests) stays SRAM-only.

**Future: the 2.6 graphics microcode in the FPGA core (noted 2026-11-25, the
user's request; not scheduled).** The original Kronos 2.6 workstation did its
graphics in microcode: `excelsior/src/fw/2.6ws/kr6cmd.mas` decodes `BBU`,
`BBP`, `BBLT` and `BMG`, and `kr6bmd.mas` (~2000 lines, about 1,260
microinstructions) holds the `GRAPHIC` routines behind `bmg` 0..9 (IN_RECT,
DDT, BBLT, DCH, CLP, DLN, CRC, ARC, TRF, CRF); a second copy is in
`users/misc/uprog2.6ws2/`. Our core (`vm/vhdl/5.0/cpu`, "Kronos 5.0 (vhdl)",
2008) never had them: BMG, ped's VG/Menu and the games' videoGames run on the
FPGA through SOFTWARE replacements of those CODE procedures
(`vm/vhdl/gpu/kronos/bmg/mk_bmg.py`, `ped/mk_vg.py`, games), proven against the
VM's C++ models (`vm/int/src/VM.cpp`), which reimplement the same routines.
**Estimate:** the core's microcode ROM is 2,048 x 40 bits with ~680 words
free; the full set does not fit and would need a 4,096-word ROM (12-bit
microaddress through the sequencer, next-address fields and the micro-stack:
a core change on both machines, + M4Ks on the host), a hand translation from
the 2.6 datapath (R1-R6, Time, tmp1, Etop, the looping shifter) to ours, and a
GHDL bench running graphics instructions on the real core against the VM
models (reuse `bmg/bmgtest.m`'s plane comparison) — 3 to 6 weeks of sessions.
**A subset fits today:** BBLT/bmv (bit-blocks), DCH (characters), DDT/DVL
(dots, vertical lines), BBP/BBU, IN_RECT — roughly 400-500 microinstructions
into the free 680 words, no core redesign, 1 to 2 weeks; lines, clipping,
circles, arcs and triangles stay in software. Gains: several times faster
text and block copies, and the original binaries (BMG, VG, videoGames, any
other original graphics program) run unmodified. **Order agreed:** first the
software route for the games (videoGames, xonix, lr, chess) as the baseline
and reference, then measure, then microcode the subset that is actually slow.
The real ARC routine (`kr6bmd.mas` :ARC) also checks the software arc, which
has no VM model.

**Open questions.**
1. ~~What the 9K is for~~ — SETTLED 2026-10-26: not a card in the bay (no
   room beside the 20K); audio is the 20K's (GPU.md 8: MAC mixer + PCM/ADPCM,
   no MP3 — too large in RTL, too slow on a Kronos core). The 9K stays a
   bench board.
2. ~~20K port of the Kronos CPU~~ — DONE 2026-10-25 from the 9K PSRAM port,
   see the log. ~~Left open: no RTC on the 20K~~ — ANSWERED 2026-11-24: the
   card takes the host's time over the bus (kbusd channel 6) into the soft
   clock of its bitstream (direction 2's log, a16154d).
6. **SOLVED 2026-10-26 (log entry "night"): the data cache consulted the
   never-written TLB's cacheable bit with the TLB off — 1 on silicon, 'U'
   in GHDL — and ran an unsimulated write-back mode with a lost-store
   defect. Fixed in `mk_datacache_dm.py` + `mk_datacache_split.py`: first
   write-through with the TLB off (13.9K dhrystones), then, the same day,
   write-back done properly — absorb iff the address is cacheable, the
   lost store fixed, unit-tested (`sim/run_cache_checks.sh`), boot-simmed,
   22.9K dhrystones — FLASHED and proven from flash. `CACHE=wt` = the
   write-through fallback. LEFT: the 9K port's identical generator. The history below
   is kept as it was written.** BUG (2026-10-25 night), RE-DIAGNOSED: the
   20K's CPU faults under a
   burst of console-receive interrupts — NOT the SD card.** First seen as
   "reads hang after a write" (rx3 pushes), but a plain `cp` of 25 KB followed
   by an uncached `cat` works; what breaks the machine is `rx3`, i.e. ~1.7 KB/s
   of console input: on one run rx3 itself died `#TASK 30: TRAP(4Ch) E-stack
   over/underflow` right after `go` (kbusd not even running), on others it
   finished (MATCH) and the next uncached read hung for ever. The same rx3.cod
   runs all day on the host. The CPU core is the host's (Kronos/Decode/ALU
   identical up to renames), so the suspects are what differs: the split I/D
   data cache (DataCacheFM_split, from the 9K port), sdram20k, Gowin RAM
   inference (DistrRam/BlockRam), the 20K top's interrupt wiring. Next: a
   stress test that needs no file transfer (console input flood while a
   program computes and checks), then a GHDL run of the 20K top with rxd
   traffic during a computation. Until fixed: no UART pushes to the 20K.
   **Narrowed 2026-10-25 late:** (1) 120 KB of console input with rx3 NOT
   writing (answer 'r' to every chunk): 30/30 rounds clean, no trap; `cp`
   (write) then the same: clean; `cp` then `cat`: clean. Only a real rx3
   transfer (write + bio.flush per chunk, between console bursts) leaves the
   next disk-using task waiting for ever. (2) **The OS stays alive** — the 20K
   answers pings over the bus all through the "hang". (3) **The disk hardware
   is idle**: new `disk_report` (Ctrl-] on the console prints, from hardware:
   `DSK c=06 r=0D b=0 e=0 w=00 i=00 o=0128 f=0007 ...` = controller D_IDLE,
   reader idle, no error/watchdog/re-init, op count FROZEN) — the OS stops
   issuing disk ops; a software wait, not a stuck controller. (4) The same
   rx3 transfer + uncached `cat` on the HOST: fine. (5) CACHE=unified (the
   9K's unified cache) does not even finish booting on the 20K, so that
   bisection is void. Next: bisect the CPU clock (27 / 25.7 MHz), and look at
   what XD.m / the disk cache wait on (the OS's CASH ASYNC writer).
   **Also 2026-10-25 late: the 20K's serial link died completely** (no boot
   text, no disk_report line; JTAG and the bus node fine; FTDI USB reset did
   not help) — needs a power cycle of the 20K.
   **Later the same night — corrections and the sharper picture:**
   * CORRECTION: the rxstress harness ended with 'r', leaving rx3 running, so
     the next command was eaten as chunk data. Void: "cp & + stress -> hang"
     and "CACHE_TOP=0 (no cache) still hangs". Fixed (it now ends with ^C).
   * The power cycle revived the 20K's UART (the on-board debugger had
     wedged; it is powered from the slot, so only a power cycle resets it).
   * CLK_MHZ=27 (20,080 dhrystones, as predicted): the rx3-transfer + cat hang
     reproduces the same way — **not a clock-margin problem.**
   * Valid: after rx3 (full transfer, 3/3; stress + ^C, 1 of 2) the NEXT
     program can hang right after its code file is read (`DSK ... l=000057F9`
     every time = /bin/cat.cod on xd1, before cat opens its argument) — i.e.
     in the LOADER or the program's start-up, not in its own I/O. `ps`, `ls`,
     `dt`, `cp` ran fine after the stress; a fresh-boot `csum` then `cat` is
     fine. Intermittent.
   * This looks like the HOST's old unsolved bug ([memory]
     a_asm-hardware-scaling-walls: "lnk hangs in BIO open() ... best lead:
     a_asm having run earlier in the same boot") — a program runs, exits, and a
     later program stalls while being loaded. Possibly ONE OS bug with
     different triggers on the two machines.
   * Next, in a fresh session: the valid no-cache run (CACHE_TOP=0, ~10k
     dhrystones) of rx3-transfer + cat; then look at what the loader /
     osFiles wait on after a task that used Keyboard exits (rx3 =
     key.ready/key.wait/key.read).
   * Tools for it (in the repo): `vm/uart/rxstress.py` (no-write console
     stress, ends rx3 with ^C), `vm/uart/rx3send.py` with DEBUG=1 (shows the
     board's replies), Ctrl-] on the 20K console (`sercmd.py "\x1d"`) =
     hardware disk report, `build.sh CLK_MHZ=27 | CACHE_TOP=0`; reproducer =
     a 120 KB rx3 transfer (CONTENT_FILE of random hex, GAP=0.0006) then
     `cat /usr1/kb/kbnet.m`. A wedged 20K UART needs a power cycle.
   **2026-10-26 — re-diagnosed again, now with controls (see the log):**
   the trigger is the file WRITE, not console input (a 100-byte transfer
   does it; 96 KB of console input without a write does not; `cp` does not);
   the "hang" is not a hang: after the trigger a program starts with EMPTY
   ARGUMENTS (`cat` reads the terminal and eats every other keystroke, `cat
   -h` prints no help, `cat > o1` writes the next keystroke) — i.e. MEMORY
   CONTENT is damaged, with the disk and the OS otherwise alive. It survives
   CACHE_TOP=0 (data uncached; the I-cache was still on — the comment in
   build.sh was wrong), so the suspects are the instruction cache's
   coherence (a program loaded where the previous one's code sat must have
   every word snoop-invalidated), the SDRAM path under the CPU's own access
   pattern, and the core on Gowin. The SDRAM alone passes a hardware BIST
   (`MEMTEST=1`, 45 passes × 7.75 MB, 0 errors, loose timing); the tight
   variant and the `CACHE=noi` build (data cached, fetches not) are built and
   wait for a power cycle (the 20K's UART died again). The VM (7.5 MB, same
   volumes) is clean. UART-free reproducer compiled: `/usr1/kb/wtest.cod`
   (vm/uart/m2/wtest.m: rx3's create/write/flush/close loop, no keyboard) —
   to be pushed with `vm/uart/push20k_staged.sh` (three boots: rx3, unhex,
   csum, because each write may damage the next program). `CACHE=off`
   (nothing cached) does not boot past `Loaded OK` on silicon; its GHDL boot
   sim was still running at the end of the session.
   **2026-10-26, later — the write is NOT the trigger either (log entry of
   the same date):** direct `io2` writes do no harm; what breaks the next
   program's `bio.open` is WHICH PROGRAM RAN BEFORE IT (a program after
   itself is always fine), the data cache is involved (off → fine), the SDRAM
   is clean under tight timing, and a read-only sweep of the kernel area can
   overwrite the kernel's trap table. Working hypothesis: dirty lines that
   must not exist in TLB-off mode and a write-back to a wrong address.
   Ready: `CACHE=noabsorb` (no line can ever be dirty). Every uncached-fetch
   build (`noi`, `off`) stalls at the same disk op after `Loaded OK`.
3. ~~Does the GPU expose a framebuffer window on the bus, a command queue, or
   both?~~ — ANSWERED 2026-11-23: both — framebuffers written over the bus
   node's DMA path, plus blitter / text-drawer commands as card registers
   (GPU.md 6/7, step 2d).
7. ~~**IGD480 on the 20K?**~~ — DONE 2026-11-24..26 (GPU.md 13 steps 1-6;
   the log). The question as asked **(2026-10-25)**: The original Kronos bitmap display
   (`excelsior/src/sys/drvvm/IGD480.m`, Leo 1990; a model in
   `vm/int/src/IGD480.h`, disabled): 480x360, 4 bit planes (16 colours from a
   12-bit palette), planes 512x512 at word 1F8000h (128 KB), registers at
   1F0000h (scroll/pan, palette, vertical-blank). Excelsior's whole graphics
   stack sits on it (BMG, Screen, the pmWnd/pmWM/pmPUP window manager, PCX,
   the MOUSEqq mouse). **The 20K's RAM ends exactly at 1F0000h** (7936 KB), so
   the 20K could carry a REAL IGD480 in its own address space (BSRAM planes)
   and run the original graphics software unchanged, its picture going to the
   laptop screen over the return path (480x360 doubled = 960x720 inside the
   required 1024x768). On the host the region is RAM (31.75 MB) — a kernel
   memory hole would be needed. 16 colours do not serve DOOM, so it would be
   a second mode beside the DOOM framebuffer. User asked 2026-10-25.
   **2026-10-26 (GPU.md 5): the planes do NOT fit the BSRAM (128 KB against
   ~540 Kbit free), but their original word range 1F8000h–1FFFFFh is
   physically present in the 20K's SDRAM above the OS's RAM top — except that
   the 20K's I/O page sits at 1FF000h inside plane 3, so the mode needs
   `ADDR_BITS` 22 (I/O page at 3FF000h). Kept as a planned mode, after 2d.**
5. ~~**Video return path**~~ — DONE 2026-11-22 (steps 2b/2c; pins in GPU.md
   10). The question as asked **(from direction 2, 2026-09-19, BUS.md §9a):** move
   `vga_console` to the 20K and return video to the Cyclone's VGA pins over
   11 slot contacts, freeing 25 M4K + ~770 LE on the host. The 20K's pins
   are settled (all 3.3 V, pin plan in BUS.md §9a; no speaker on the 20K —
   the amp pins carry video). **User's requirement 2026-09-19: native
   1024x768 always, as now — no 640x480 mode.** One wire format (1024x768@60,
   today's totals, 8-bit palette index); the 20K scales DOOM up; full-
   resolution graphics needs a 786 KB framebuffer in the 20K's SDRAM with
   line-buffered scanout, and GPU-side fill/copy/scroll. Still needed: a
   probe-bitstream pair proving eight lines at 65 MHz card → host.
   **2026-10-25: the 20K pin plan of §9a is stale** — VLD# took pad 48
   (planned PCLK) and pads 52/53 are config pins (53 was planned CON_TX);
   redo the plan on the carrier as it is, with direction 3, before wiring.
4. 25K: HDMI or not; how many of its 75 IO are left after SDRAM + slot bus.
   (From direction 2, 2026-09-19: **the 25K has arrived.** No HDMI and no SD
   on the Dock; 3 PMOD = 24 signals; the user's PMOD-TF CARD v2 takes one,
   the bus of `doc/BUS.md` takes 15 of the other 16. So nothing is left for a
   TFT or a PMOD HDMI while the 25K is a bus node — its display is the GPU
   card, over the bus. Console = the debugger UART on B3/C3.)

**First steps.** (1) ~~A Kronos core on the 20K~~ — DONE 2026-10-25/26
(the log). (2) ~~**GPU v1 on the 20K**~~ — DONE 2026-11-22/23 (2a-2d, the
log; the brief below is history): (2a) the
pin plan on the carrier as it is; (2b) the probe pair: eight video lines +
PCLK at 65 MHz card → host, proven on the laptop's own screen; (2c)
`vga_console` moved to the 20K, the host keeping a one-wire console tap and
the palette DAC; (2d) a framebuffer in the 20K's SDRAM written over the bus.
(3) ~~Sound v1 on the 20K (GPU.md 8, step 2e)~~ — **step 2e complete
2026-12-01** (the stream in the video's HS pulse onto the host's own DACs,
the 8-voice mixer, DOOM's effects) **and FM music 2026-12-04** (the log); the
contact-49 RC network is not needed. (4) 25K bring-up: the 9K port again, then the bus slave on the
external slot.

**Files/Memories.** `doc/GPU.md` (the design, 2026-10-26), `vm/vhdl/gpu/`
(the GPU's RTL; `probe/` = the 2b probe pair with its GHDL testbench and
builds), `vm/vhdl/tang_nano_20k/` (the machine: `build.sh`
knobs, `load20k.sh`, `console.py`, `sim/run_cache_checks.sh`,
`sim/run_boot_sim.sh`, `src/mem_bist.vhdl`, `src/disk_report.vhdl`),
`vm/uart/` (`trial20k.py`, `push20k_staged.sh`, `pushcod.sh`, `m2/` probes),
`vm/vhdl/tang_nano_9k/` (branch `tang-nano-9k-psram`), `vm/vhdl/5.0/board/TangNano9K`,
`vm/vhdl/kbus/` (node, alive gate, `boards/tangnano20k.cst` = the carrier's
pins), `vm/vhdl/gpu/card/vga_console.vhdl` (the console, on the card since
fb18f4a) + `vm/vhdl/onechipbook_kronos/src/vga_probe.vhdl` (the host's
105-LE VGA probe), `doc/BUS.md` §5b/§9a;
`tang9k-psram-port`, `tang-nano-9k`, `tang9k-card-design`,
`fpga-hardware-inventory`, `vhdl-sim` (Gowin 2-cycle BSRAM latency).

**Status log.**
- 2026-09-14 — Direction opened.
- 2026-10-25 — **First step, first half DONE: Excelsior boots on the 20K.**
  Port = 9K PSRAM machine + `sdram20k` (32-bit, in-package SDRAM) + bus node.
  Proven in order: `sim/run_sdram_checks.sh` (strict SDRAM model, 20000 ops,
  4 negative controls fail as they must); GHDL boot of the whole top level
  (`sim/run_boot_sim.sh`, PART=1): 512 KB → `Loaded OK` then `0080h` forever
  (the known too-little-RAM signature), 4 MB → `Loaded OK` + the tty probes +
  login screen, matching a 4 MB reference VM on the same disks, with a live
  bus host on the slot (all its sends refused, nothing disturbed); Gowin 35%
  logic, 54 MHz Fmax at 30.857; **on silicon**: `7936KB memory`,
  `Loaded OK`, `/dev/xd2 [k20] mounted`, `guest` login, `dry` = 22,935 ×7 and
  23,041 ×1. Found on the way: (a) **`kbus_alive` took the pulled-up idle BCLK
  for an edge at power-up** and let every card drive REQ# for 256 clocks with
  the host off — fixed (warm-up before edge detection), `run_kbus.sh` all as
  expected; (b) **ghdl-mcode leaks ~18 MB/s on every boot sim** (also the
  OneChipBook's) — four parallel runs OOM-killed the session; boot sims now
  run on `GHDL=ghdl-llvm` (-O2, flat 480 MB, 4.5x faster). The `8000010`
  lines on the console are tty1..8 answering not-ready, as on the
  OneChipBook. **Next = second half: `kbusd` on both machines, 20K ↔ host
  messages** (needs the host on its bus build and the 20K loaded after it).
- 2026-10-25 — **First step DONE: two Excelsior machines talk over the bus.**
  `kbusd` on both (host node 0 from `/usr1/c2`, 20K node 1 from its own
  `/usr1/kb`, device nodes made with `mknode`), `kbdtest` on both at once
  (20K: `kbdtest me=1 peer=0 n=1000 /usr1/kb/kbo0 /usr1/kb/kbi0 &`, host:
  `kbdtest n=1000 /usr1/c2/kbo0 /usr1/c2/kbi0`): host → 20K 1000/1000 sent,
  20K → host 732 sent; **every packet that arrived was right: 1009 + 732
  good, 0 wrong, 0 dup.** The 268 failed 20K sends are flow control, not
  errors: the host's ring was full (721 refusals) because each `kbdtest`
  drains only between its own sends and not at all after it exits. Two
  `kbusd` defects found for direction 2 (its open questions 5 and 6).
  **Next = step 2 (GPU v1)**, or first a `kbdtest` drain mode for a 0-failure
  symmetric run.
- 2026-10-25 — **The user chose: fix the `:kbo0` defaults and the rest first.**
  kbusd makes `/dev/kbo0`/`/dev/kbi0` itself; stat/kbdtest default to them;
  kbdtest stops on an open that fails, drains until quiet, has `tx`/`rx`
  modes; kbusd waits out refusals (~1 s, BUSY) before its 8 TRIES. Found:
  the `:` open also makes the driver task unkillable (vm/int repro;
  direction 2 q. 5). New binaries: host `/usr1/c2` (pushed, csum 6716 /
  5801 checked) — but the old kbusd there is stuck in `stop` until a host
  reboot; 20K = new k20 volume `xd2-v2-kbusd-devnodes.dsk` (backups dir) to
  be written over the card's partition 3. Waiting for: card swap + host
  power cycle, then the two-way `rx &`/`tx` run and a kill/restart test.
- 2026-10-25 — **All proven on silicon after the card swap + host reboot.**
  kbusd made `/dev/kbo0`/`/dev/kbi0` by itself on both machines; `kbusd stat`
  with no argument shows real counters. **Two-way, `rx &` + `tx` on each
  machine: 1000 each way sent, 1000 each way received good, 0 failed, 0
  wrong, 0 dup, 0 given up** (refusals waited out: 58 / 166 retries).
  **Kill + restart works on both** (after 2000 messages; no `:` opens).
  **Bulk two-way, 100 x 8 full 255-word packets each way: 800/800 both
  ways, 0 wrong / dup / given up.** The failed tries are telling: host TX
  386 ABORTED + 12 not acked for 800 packets, the 20K's (buffered) TX 0
  aborted (263 refused = host ring full, waited out) — the aborts are the
  host's unbuffered transmitter alone, which is direction 2's T_STALL
  hypothesis (its q. 1). Direction 4 step 1 is complete.
- 2026-10-25 — **The 20K's flash now holds the Kronos machine** (user's
  decision; `./build.sh --flash`, the passive wire-check image saved in
  `~/dev/kronos-backups/2026-10-24-wirecheck-20k/`). Proven: after a
  OneChipBook power cycle with the 20K's USB unplugged, the 20K had booted
  Excelsior from slot power alone (`username:` waiting, `sys` login, `kbusd`
  up as node 1, clean counters) — no reload — and then the two-way run
  against the host (`rx &` + `tx`, 1000 each way) came out 1000/1000 both
  ways, 0 failed / wrong / dup. The card rule now allows a
  kbus_alive-gated bitstream in flash; the handling routine drops the
  reload step.
- 2026-10-26 — **q. 6 narrowed with controls: the file write is the trigger,
  the damage is memory content, the SDRAM alone is clean.** First, the
  harness: `rx3send.py` had been broken by the previous session's DEBUG edit
  (it exited after the first retry, every time) — fixed; new
  `vm/uart/trial20k.py` (one open port for a whole trial: rx3 transfer, shell
  commands, `cat` with hang detection, Ctrl-] report) and
  `tang_nano_20k/load20k.sh` (SRAM load + `sys` login, verified, retried).
  On silicon, fresh boot each: 120 KB transfer on the flash build → rx3
  `TRAP(4Ch)` at the first `go` 4/4; a **100-byte** transfer (one chunk,
  console idle during the write) → the same TRAP 3/3 when the file exists,
  and when it is new: MATCH 3/3 then `cat` "hangs" 2/3; `PAUSE=5` s before
  the chunk changes nothing. Controls: rxstress 3 × 32000 bytes with no
  write — clean; rx3 started and broken at `ready` (create only) — clean;
  `cp` then `cat` — clean; the same 64 KB transfer in vm/int (7.5 MB, the
  20K's own volumes) — clean 2/2. In the "hung" state `ls -l`, `dt`, `ps`,
  `csum` run, `cat` of anything does not — and `echo abcdefghijkl` reached
  the shell as `coacegik`, `cat > o1` wrote 1 byte, `cat -h` printed no
  help: **the program had started with empty arguments and was reading the
  terminal** (and `kill` works once typed with doubled keys). Not a stuck
  device, not a stuck loader: memory content. After the trigger the csums
  of eight files on both volumes still match the card image, so the disk
  path is intact. It reproduces with `CACHE_TOP=0` — which, it turned out,
  leaves the instruction cache ON (build.sh's comment fixed; new knobs
  `CACHE=off` = nothing cached, `CACHE=noi` = data only). `CACHE=off` does
  not boot past `Loaded OK` on silicon (op count frozen), like
  `CACHE=unified`. **Hardware RAM test**: `src/mem_bist.vhdl` + `build.sh
  MEMTEST=1` (CPU and disk held in reset, the tester owns the SDRAM port,
  one console line per pass, checked in GHDL by `sim/run_mem_bist.sh` with
  two negative controls): 45 passes over all 2M words, four phases each
  (sequential and scrambled, address-in-data, keys rotating), **0 errors**
  — with ≥2 idle cycles per access. The tight variant (next request in the
  ack cycle, stb held, as the cache drives it) is sim-clean and built; its
  silicon run printed `MT .` and then the 20K's UART died (USBDEVFS_RESET
  did not revive it) — **needs the power cycle**. Ready for after it:
  `fs/memtest_tight.fs`, `fs/noi.fs`, and `wtest.cod` (vm/uart/m2/wtest.m,
  compiled with mx in the VM where it runs clean) pushed by
  `vm/uart/push20k_staged.sh`. Next: (1) tight BIST on silicon; (2)
  `CACHE=noi`: if it boots and `rx3 → cat` is clean, the I-cache coherence
  is the bug; (3) `wtest n=20` then `cat`: the trigger without the UART;
  (4) the `CACHE=off` GHDL boot sim (if it reaches the login screen, the
  uncached non-boot is a hardware-only fault with no OS write needed).
- 2026-10-26, after the power cycle — **q. 6: not the UART, not the card,
  not the write, not the SDRAM: the data cache, and which program ran
  before.** Every step on silicon, fresh boot each, with the one-port harness
  (`vm/uart/trial20k.py`), programs pushed in three boots
  (`vm/uart/push20k_staged.sh`), sources in `vm/uart/m2/`. (1) Tight BIST
  (next request in the ack cycle, as the cache drives it): 102 passes, 0
  errors — the SDRAM path is clean. (2) `CACHE=noi` (fetches uncached, data
  cached) stops after `Loaded OK` exactly like `CACHE=off`: op count 0x4E,
  one failed op, last LBA 0x7037 — any uncached-fetch build stalls at the
  same disk op; the 1500 ms GHDL run reached `Loaded OK` at 737 ms and
  nothing more (inconclusive, a 3200 ms run is in progress). (3) `wtest`
  (rx3's create/write/flush/close, NO keyboard) → `cat` hangs 3/3, even
  `n=1`, even `flush=0`; the OneChipBook does the same sequence fine 2/2.
  (4) `rtest` (a line after each BIO call): after a write the next
  program's `bio.open(...,'r')` dies with **`TRAP(40h) P-stack overflow`**
  (2/2); `csum` there dies `TRAP(4Ch)`; `cat` sticks (it is not reading
  the terminal — that reading was the old rx3-trap state). (5) `WRITE_FAKE`
  (new generic of `sd_disk_controller`, build.sh `WRFAKE=1`: op 5 consumes
  the words, touches no card): identical — the card is out. (6) `iotest`
  (io2 issued directly from a user task): op 5 of 4 KB (fake) → `cat` fine,
  op 4 → `cat` fine — **the disk microcode is innocent**. (7) The matrix:
  `cat→cat`, `rtest→rtest`, `wtest→wtest` all fine (**a program after
  itself always is**); `rtest→cat` hang, `cat→rtest` eof FAILED 135,
  `wtest→rtest` TRAP 40h, `wtest→csum` / `rtest→csum` / `stale→rtest`
  TRAP 4Ch, `cat -h → cat` hang; `iotest→cat`, `memsnap→cat` (even 16
  words), `dt→cat`, `cp→cat` fine. (8) **`CACHE_TOP=0` (data cache off):
  `rtest→cat` fine** — the data cache is in it. (9) `stale.m` (every OS
  word read through the cache, its line evicted, read again): no stale line
  (one kernel word toggles legitimately), but `stale lo=1024 hi=65536` then
  `rtest` → `Scheduler: processor fix interrupt error` for ever = the
  kernel's trap/process table overwritten after a READ-ONLY program. The
  only way a read can make the cache write memory is a write-back of a
  dirty line — and in TLB-off mode (this OS never writes `rg_tlb`/`rg_base`,
  so stores are write-through + invalidate) no line may be dirty. Working
  hypothesis: dirty lines exist (the TLB's cacheable bit is not the 0 it is
  assumed to be?) and/or the FLUSH address is wrong. Built, untested:
  `CACHE=noabsorb` (stores never absorbed → no dirty line, no FLUSH, ever).
  The 20K's UART died twice more, each time after a sustained console
  flood (BIST lines; the scheduler error storm); a USB device reset never
  helps — power cycle. All bitstreams and `.cod`s of the day in
  `~/dev/kronos-backups/2026-10-26-k20-wtest/`. **Next:** `noabsorb.fs`:
  `rtest → cat`, `stale lo=1024 hi=65536 → rtest`; if clean, dirty lines
  were the cause and the TLB RAM's content / the absorb condition is the
  bug to fix (then the shipped build may simply go write-through); if not,
  instrument the cache→memory writes (a hardware watch on low addresses,
  FLUSH vs WRITE) and read the 3200 ms sim of the uncached-fetch stall.
- 2026-10-26, night — **q. 6 SOLVED: the data cache consulted the TLB's
  cacheable bit with the TLB off, and on silicon that bit reads 1.** The
  chain of proof: `CACHE=noabsorb` (stores never absorbed) does not boot at
  all — op count 0, the booter's own stores vanish — and with absorption
  disabled the only way a store can vanish is the FSM branch that ends a
  store in `IDLE` without a memory write when `tlb_data0(ce) = '1'`. This OS
  never writes `rg_tlb`/`rg_base` (no such reference in Kronos.mkas), both
  TLB arrays are read-only in the design (`we0 => a0_wtlb`, never asserted),
  so their content is whatever the Gowin RAM powers up with — and bit 2 reads
  1. In GHDL the same bit is `'U'`, every explicit `= '1'` test fails and
  the simulated cache runs write-through — so every boot sim validated a
  mode the hardware never ran, while the hardware ran a write-back mode no
  simulation ever did (and the 9K's 22,831 / the 20K's 22,935 dhrystones
  were measured in it). Reading that mode's FSM shows a real defect: a
  store that snoop-hits an instruction line while its victim is dirty takes
  the FLUSH branch, its key is written valid=0 by the snoop, and after the
  flush it is absorbed into the invalid line — the store is lost. **The
  fix** (generator `mk_datacache_dm.py`, now the default): the cacheable bit
  is gated by `tlb_off = '0'` in `store_ok0`, in the two FSM store branches
  and in the valid bit a store writes — with the TLB off every store is
  written through and invalidates its line, as the design comment always
  claimed. **Proven on silicon** (`tlbsafe.fs`, = the new default): `rtest →
  cat → cat`, `stale → rtest → csum → cat`, `wtest → rtest → csum → cat →
  cat`, `cat -h → cat` all clean; **`pushcod.sh` works on the 20K in ONE
  boot** (rx3 + unhex + csum: OK) — q. 6's practical goal. Cost: 22,935 →
  13.9K dhrystones (every store goes to the SDRAM). The old behaviour is
  kept as `CACHE=wb` for the follow-up: fix the write-back mode (at least
  the snoop-hit/dirty-victim lost store: after FLUSH go to WRITE when
  `snoop_pend`, never absorb) and SIMULATE it with the TLB bit forced to 1
  — then the performance comes back. Separate and still open: every
  uncached-fetch build (`noi`, `off`) stalls after `Loaded OK` **in GHDL as
  well** (3200 ms run: `Loaded OK` at 737 ms, console silent to the end) —
  a simulatable defect in the fetch-miss path, to be chased in the sim.
  The 9K port (`tang-nano-9k-psram`) carries the same generator and the
  same bug. (The 20K's flash held the old build until the end of the day —
  see the last entry.)
  **Confirmed on the rebuilt default** (generator output, `default3.fs`):
  `rtest → cat`, `wtest → csum → cat`, the original 120 KB `rx3send`
  transfer → MATCH, `cat`, `csum` = the host's (121875 54517); and **`noi`
  (fetches uncached) boots to the login screen with the fix** — the
  uncached-fetch stall on silicon was the same bug (the GHDL stall of that
  build is a sim artefact of the same origin: GHDL's `base` was `'U'`, so
  the sim never ran TLB-off mode; the generator now initialises `base` to
  zero, which is what silicon always did, so sim and hardware run the same
  mode — boot sims of the final generator, default and I-cache-off, were
  relaunched at the end of the session). The committed build
  (`kronos20k-fixed.fs` in the backups dir = `./build.sh` of 303e73e+)
  differs from `default3.fs` only by that init; its silicon run was cut by
  the third UART wedge of the day (this one with no console flood — an SRAM
  load whose first attempt failed, then silence). **For the control
  session / the user:** power-cycle, run `load20k.sh` + `trial20k.py`
  once on the committed build, then decide on `./build.sh --flash` so the
  slot-powered 20K boots the fixed machine; the write-back follow-up and
  the 9K's generator are the next engineering. **Done after the fourth
  power cycle: the committed build (`kronos20k-fixed.fs`) on silicon —
  `rtest → cat`, `wtest → csum → cat`, `cat -h → cat` clean, 13.8K
  dhrystones; and the GHDL boot sims of the final generator, default AND
  fetch-uncached, both reach the login screen (txd_edges 1061, as the
  reference) — sim and silicon run the same mode at last. **FLASHED
  2026-10-26 (`./build.sh --flash`, verified; the image =
  `kronos20k-fixed-flashed.fs` in the backups dir): booted from flash,
  `rtest → cat`, `wtest → csum → cat`, `cat -h → cat` clean, 13.8K
  dhrystones — the slot-powered 20K now boots the fixed machine.** Lesson:
  reconfigure from flash (`openFPGALoader -r`) with NO program holding the
  UART — done under an open capture, the port came back 2x-oversampled and
  spewed CR LF pairs, which looked like a dead OS; that is also the
  debugger-wedge trigger.**
- 2026-10-26, late — **WRITE-BACK ENABLED PROPERLY: 22.9K dhrystones back,
  deterministic and tested.** Design (generator `mk_datacache_dm.py` +
  `mk_datacache_split.py`): a store is absorbed exactly when its address is
  cacheable — `cache_en0`, the condition loads already use (TLB off: RAM
  below the top with bit 31 clear; TLB on: the page's bit plus the RAM-top
  gate) — never the TLB RAM's bit; and the split cache's lost-store defect
  is fixed: a store that snoop-hits an instruction line over a dirty victim
  leaves FLUSH into WRITE (through, instruction line invalidated on the
  ack) and is never absorbed. Write-through stays as `CACHE=wt`; the
  garbage-driven `wb` knob is gone. **Unit test** `sim/tb_datacache_split.vhdl`
  (the 9K's `tb_datacache_dm` + TLB-off cases: absorb/write-back on the
  address alone, an I/O store written through exactly once, the
  snoop-hit/dirty-victim store) run by `sim/run_cache_checks.sh`: write-back
  28/28; write-through fails exactly its four absorb checks; the cache
  WITHOUT the FLUSH fix fails exactly the two lost-store checks (the test is
  load-bearing). The 9K driver was re-issuing every access once completed
  (a cacheable store's re-issue merely hits), fixed to one request per
  access. **Silicon** (`kronos20k-writeback.fs` in the backups dir):
  `rtest → cat`, `wtest → csum → cat`, `cat -h → cat`, `stale → rtest →
  cat` clean; 120 KB `rx3send` MATCH + `cat` + `csum` = the host's;
  **dry 22,936 / 22,936 / 22,831**. Boot sim of the write-back generator:
  reaches the login screen (1061 console edges, as the reference, no
  failures). **FLASHED (`./build.sh --flash`, verified; image =
  `kronos20k-writeback-flashed.fs` in the backups dir) and proven from
  flash: login, every pair test clean, dry 22.9K.** The slot-powered 20K
  boots the write-back machine with the host.
- 2026-10-26, end — the 9K branch (`tang-nano-9k-psram`, commit a952db3)
  got the same generator fix (its unit test 28/28; not rebuilt or run: the
  9K is on the bench — rebuild and run the pair tests when it is connected).
  Direction 4 moves to step 2.
- 2026-10-26, step 2 opened — **the design is written (`doc/GPU.md`), the 9K
  leaves the plan (audio on the 20K, user: no room in the bay), the 65 MHz
  probe pair is built and simulated.** Decisions with the user: one card =
  Kronos core + video + audio; one scanout engine with modes (text console,
  1024x768x8 framebuffer, DOOM 320x200 scaled by exact rational steps,
  IGD480 compatibility later); the palette stays in the host; bus = one
  message format — channel 2 memory writes (the node does them in hardware
  later), channel 3 commands (software on the 20K first); pixel byte order
  = pcc's. Corrections to the brief: the IGD480 planes do not fit the BSRAM
  (SDRAM top, and the 20K's I/O page at 1FF000h collides → `ADDR_BITS` 22);
  the frame buffers come out of the 20K's RAM top (`RAM_TOP_BLK` 31 → 27,
  6912 KB); the full-resolution scanout's 47 MB/s on the 30.857 MHz 32-bit
  SDRAM is the risk to measure first. Host numbers from the current fit:
  51/52 M4Ks, console 21 (text RAM 13 + font 8), cache 10, microcode 18 —
  the console's move frees 20 net. **The probe pair** (`vm/vhdl/gpu/probe/`,
  GPU.md 12 step 2b): `vid_probe_20k` = rPLL 27 x 12/5 = 64.8 MHz, PCLK out
  on CLKOUTP at 180 degrees so the host samples mid-bit, 1344x806 totals,
  four self-predicting worst-case bands (00/FF, 55/AA, walking one, LFSR);
  `vid_probe_ocb` = samples on PCLK (contact 8 = DPCLK5), grey picture on
  the DAC, per-band mismatch counters, one console line a second
  (`VP l=0540 f=0326 n=.. e=.. .. .. ..`). GHDL (`run_probe_sim.sh`, 130 ms
  in 90 s, ghdl-llvm -O2): clean link 0 mismatches with 1344/806 measured;
  one flipped bit = exactly 2 in band 1 and 0 elsewhere; VD5 stuck a frame =
  194820 / 195842 / 48960 / 146688. Builds (`build_probe.sh`): 20K 168 LUTs,
  vclk Fmax 234 MHz, needs `-use_sspi_as_gpio` for pads 54/55 (SSPI pins);
  host 874 LEs, pclk Fmax 83 MHz. Found on the way: VHDL-2008 external
  names crash this GHDL (`NULL access dereferenced`) — the tb checks through
  the pads and the parsed UART report instead; the rPLL model's clock never
  stops, so a tb must `std.env.stop` and the script passes `--stop-time`.
  **Next: direction 3 confirms the pin plan of GPU.md 10 (PCLK c8, VD0-7 on
  c9-14/16/17, HS c18, VS c19, CON_TX c7; 20K pads 49, 33-40, 54, 55, 26),
  the 12 digital wires go in, the walking-zero check, then the pair on silicon:
  20K via `openFPGALoader -b tangnano20k`, host via JTAG `.sof` or the EPCS
  `.pof` and the workstation flashed back after.** Nothing committed yet.
- 2026-10-26, evening — **Step 2b's pin plan is now a PCB** (direction 7,
  `hw/carrier20k/`): VD0-7 move from the HDMI pads to the module's header
  pins 15 16 17 18 19 20 25 79 (GPU.md 10 updated), the probe's pin file and
  RTL follow (`led` port dropped; GHDL ALL PASS; 20K bitstream rebuilt).
  Nothing on silicon yet: the PCB must be checked on paper, ordered and
  assembled first; the perfboard route (13 more wires) is abandoned.
- 2026-11-22 (night) — **Step 2b DONE ON SILICON: the video return path works
  across the hand-wired carrier.** The walk had passed 28/28 (direction 7);
  then the probe pair (host `vid_probe_ocb` from the EPCS, module
  `vid_probe_20k` over USB): `VP l=0540 f=0326`, 47.3 M pixels/s compared.
  At the planned 180-degree PCLK phase ~3 bit errors/s remained, only in the
  `55/AA` and random bands (crosstalk between the loose wires); a phase sweep
  (GPU.md 3, table) found the eye at 165-245 degrees and its centre at
  **202.5 degrees: 7 mismatches in 177 s (4 G pixels)** — now the probe's default. Kronos
  (`kronos_onechip_kbus2_epcs4.pof`) was flashed back into the host's EPCS
  right after.
- 2026-11-22 (late) — **Step 2c DONE ON SILICON: the console lives on the
  card.** `vga_console` + `font_rom` moved to `vm/vhdl/gpu/card/` (`con_rx`
  on CON_TX, `vid_console` packs indexes; in the 20K's Kronos build under
  `WITH_VIDEO`, second PLL at 202.5 degrees; in the module's FLASH since
  tonight). Host: `vm/vhdl/gpu/host/video_in.vhdl` — input registers on
  PCLK, palette M4K (RGB332 at power-on), registers 0x040-0x043, presence
  detector, fallback bars; **10,391 LEs / 32 M4Ks** (from 11,279 / 51), timing
  closed; in the host's EPCS (`output_files/kronos_onechip.pof`, backup
  `~/dev/kronos-backups/2026-11-22-video-2c/`). `GNT3#` moved from contact 7
  to 21 (pin 156). Proof: cold start with the module's USB unplugged ->
  fallback bars for a second -> boot messages and the login screen on the
  panel through the card; UART console unchanged. GHDL: three new benches
  pass; the host boot sim's silence is pre-existing (baseline identical).
  **Next: step 2d, the framebuffer** (scanout engine, FB registers, vblank
  interrupt, `gpud`, bus channels 2/3), and the first claims on the freed
  M4Ks (direction 2 q. 1, then the cache).
- 2026-11-23 — **Step 2d, first half, DONE ON SILICON: the framebuffer.**
  `sdram20k` line port (128-word streams, 1 word/clock, ahead of the CPU;
  strict-model checked), `vid_scan` (double line buffer, 5/16 x 25/96 and
  1:1 scaling, flip at vblank, IRQ, underrun flag, `GPU_WIN`), registers at
  I/O 100h-108h, `RAM_TOP_BLK` 27 (the 20K's OS sees 6912 KB). GHDL: every
  pixel of a frame right in all modes on the real controller. On the panel
  through the card: the DOOM test picture and the 1024x768 gradient,
  pixel-sharp; byte 0 = leftmost pixel (decision 5 closed); 300 flips in 300
  frames; CPU word fill 363 k words/s (0.54 s a screen — the blitter's case).
  **In the module's flash since 2026-11-23**
  (`~/dev/kronos-backups/2026-11-23-gpu-2d/`). Test
  tool: `vm/vhdl/gpu/kronos/gputest.m` (built with kbus/kronos/build_kronos.sh,
  pushed with pushcod.sh to the 20K's /usr1/c2). **Next: the second half —
  `gpud` + channels 2/3, the node's DMA, the blitter and text drawer, the
  host's VIRQ; then dhrystone with the scanout live.**
- 2026-11-23 (later) — **2d second half, software stage DONE: the host fills
  the 20K's screen over the bus.** `gpud` (20K, channels 2 memory-write and 3
  commands through kbusd's devices) + `gpush` (host): STATUS round trip, MODE,
  FLIP, FILL, COPY, and pictures pushed as 254-word packets. 10 DOOM frames =
  630 packets in 50 GPU frames: **83 ms a frame, 12 fps, 0 failed writes**;
  gpud's software fill 1.07 M words/s. Both stacks cost ~1.3 ms a packet
  against 80 us of bus time: the node's DMA path is next (GPU.md 7). The
  20K's /usr1/rc.@ did not start kbusd on this card (started by hand).
- 2026-11-23 (night) — **the node's DMA path built and proven in GHDL**:
  `kbus_regs` HW_CHANS (hardware-served channels surface on hw_pkt, never on
  RX_PKT), `sdram20k` write port (128-word runs, by turns with the CPU, silence
  guard), `gpu_dma` (channel 2 addressed, channel 4 stream at DMA_ADR, SEQ
  duplicate filter, range check, prefetch FIFO), registers 10Ch-10Eh; benches
  `gpu/card/run_dma_sim.sh` and `kbus/sim/tb_kbus_hw` (in run_kbus.sh), the
  scan bench, the SDRAM checks and the boot sim all pass. **ON SILICON the same
  night (SRAM load): 100 streamed DOOM frames = 6400 packets, 1.6 M words, 0
  dropped, 36 ms a frame = 28 fps, 1.7 MB/s, the 20K's CPU out of the loop**;
  a SETADR-through-gpud race showed up (12 dropped, 9 misplaced) and was
  closed by the hardware SETADR (an address-only channel-2 packet). The
  remaining time is the host's: ~0.5 ms per packet in kbusd + ~1.3 ms per BIO
  call, against 80 us of bus time (111 refusals in 9491 packets: not the
  receiver); `gpush doom chunk=` gives the host's model: 0.2 ms a packet +
  4.4 us a WORD — the host moves words slowly, so the next step for the bus
  rate is on the host (kbusd single copy, then the buffered transmitter of
  GPU.md decision 7). **In the module's flash since 2026-11-23 (late)**:
  written and verified, then reloaded from the flash (`openFPGALoader -r`,
  console port closed — `-f` alone leaves the running SRAM image in place),
  boots to login, `gpush status` and `stream` work on the flashed image (36 ms
  a frame, 0 dropped); backup `~/dev/kronos-backups/2026-11-23-gpu-dma/`.
  The 20K's rc still has to be started by hand on this card (`kbusd`, `gpud`).
- 2026-11-23 (evening) — **the blitter built and proven in GHDL** (GPU.md 6
  as built, `gpu/card/gpu_blt.vhdl`): registers 10h-17h, fill / copy / copy
  with a transparent colour of pixel rectangles at any byte alignment (pixel
  addresses and strides), rows bottom-up when the destination is above the
  source so an overlapping copy scrolls either way, the rectangle's edges
  and the transparent pixels masked by the SDRAM's DQM lanes (`sdram20k`
  gained `wr_msk`), a 512-word BSRAM row buffer; `gpu_arb.vhdl` = two
  arbiters (the scanout first on the line port with a two-clock grace between
  the bursts of a row, the DMA first on the write port). Bench
  `gpu/card/run_blt_sim.sh` (25 checks, a scanout stand-in and a DMA
  stand-in running throughout, ALL PASS): a 320x200 copy 1.16 ms, a
  1024x768 fill 6.7 ms, a 1024x754 scroll 13.4 ms with the SDRAM to itself;
  the stand-in's longest wait 124 clocks. DMA/scan/SDRAM benches still pass,
  the boot sim reaches Loaded OK as before; the 20K build Fmax 53 MHz on the
  CPU clock, BSRAM 66 %. Software: `gputest
  blt | bfill | bscroll` (20K), `gpud` does FILL/COPY through the blitter
  (`-s` = software) and reports `BLT_OP` in STATUS, `gpush` prints it.
  **ON SILICON the same evening, from the module's SRAM:** `gputest blt` 0
  of 16000 words wrong on the frame copy, 0 bytes wrong on the shifted and
  the transparent copies; `bfill` 11.9 ms a full-screen fill WITH the
  scanout live (16.9 M words/s, 46x the CPU); `bscroll` 23 ms = 1.4 frames a
  console scroll (software: 12); over the bus `gpush fill` 1 frame (was 11),
  `gpush scroll n=10` 14 frames (was 12 each). Backup
  `~/dev/kronos-backups/2026-11-23-gpu-blt/`. **In the module's flash since
  the same evening**: written, verified, reloaded from the flash, boots to
  login, `gputest blt` clean on the flashed image; kbusd + gpud started by
  hand as before.
- 2026-11-23 (late evening) — **the text drawer built and proven in GHDL**:
  the blitter's fourth operation, register 18h `TXT_CHAR` (GPU.md 6 as
  built) — one glyph of the console's 8x14 font (a second `font_rom` inside
  `gpu_blt`) at `BLT_DST` / `BLT_DSTRIDE` with fg/bg indexes and an optional
  transparent background, `BLT_DST` advancing by 8 pixels per glyph so a
  string is one register write per character; the planned `TXT_X`/`TXT_Y`
  are not needed. Bench: 6 more checks in `run_blt_sim.sh` (31, ALL PASS)
  against the bench's own font copy; ~440 clocks a glyph with the scanout
  stand-in running. Build Fmax 48.5 MHz on the CPU clock, logic 59 %, BSRAM
  70 %. Software: `gputest glyph` (title, the character set, transparent
  text over colour bands, 'A' checked pixel by pixel against the ROM's glyph
  aligned and shifted, a screen of 6912 glyphs timed), gpud command 6 `TEXT`
  (dst stride attr n chars), `gpush print words...` and `gpush type [n=54]`.
  **ON SILICON the same night, from the module's SRAM:** `gputest glyph`
  'A' 0 of 14 rows wrong against the ROM, the shifted 'A' identical pixel
  for pixel, a screen of 6912 glyphs in 9 frames (~22 us a glyph from the
  Modula loop with the scanout live); over the bus `gpush print` 55
  characters in 0 frames, `gpush type` 54 lines of 128 characters in 7
  frames = 59 k characters/s, 0 rejected. Backup
  `~/dev/kronos-backups/2026-11-23-gpu-txt/`. **In the module's flash since
  the same night**: written, verified, reloaded from the flash, boots to
  login, `gputest glyph` clean on the flashed image; kbusd + gpud started by
  hand as before. The user's photos of `gpush type` and the glyph screen
  matched the expected rendering (backgrounds 0..7 cycling, the one-character
  shift per line, the pseudographic staircases, the Cyrillic range).
- 2026-11-23 (night) — **the host's vblank interrupt DONE ON SILICON, in
  the host's EPCS.** `video_in` gained 0x043 `VIRQ`
  (enable / acknowledge / clear, pending, a count; the line = enabled and
  pending); the Kronos core gained a generic `NINT` for its interrupt lines
  (default 4; the OneChipBook passes 5 — line 4 = microcode `int4` = trap
  14h, enabled by M bit 0 like the device lines; `5.0/cpu/Decode.vhdl`,
  `Kronos.vhdl`, the OCB `DataStorage.vhdl`, the 20K forks and the GHDL
  copies all carry it); `cpu_ireq(4) <= vid_irq`. Quartus 11.0: 10,431 LEs
  (86 %), worst setup slack 2.74 ns. GHDL: `gpu/host/run_host_sim.sh` 19
  checks ALL PASS, the OCB model boots its loader with the five-line core,
  the 20K boot sim with the re-synced forks. `vsync.m` (host, in
  `gpu/kronos/`): an interrupt coroutine on vector 14h counting the
  interrupts over n frames. The JTAG load failed (error 87): the Blaster
  is on the AS header, so the host has no volatile test path; the EPCS was
  programmed with `quartus_pgm -m AS` (silicon ID 0x12, checksum
  0x04345FA0) — two attempts failed at the ID read because the ASP ribbon
  was off the header (the handling rule leaves it off) — and the user
  power-cycled. **Fresh boot: `vsync` 300 interrupts for 300 frames, 600
  for 600, all inside the ~125 us sync pulse, the hardware count equal,
  nothing pending; the bus and the card's commands work from the new
  image.** The previous image is in `~/dev/kronos-backups/2026-11-22-video-2c/`,
  this one in `2026-11-23-host-virq/`.
- 2026-11-23 (late night) — **STEP 2d COMPLETE: the 20K's dhrystone with the
  scanout live.** `dry` on the 20K: text mode 22,935 / 23,041 / 22,935; the
  1024x768 framebuffer scanning 22,831 / 22,831 / 22,727 (-0.5 to -0.9 %:
  the line port's 42 % of the SDRAM costs the cached CPU under 1 %); DOOM
  mode 22,935 x3; DOOM mode while the host streamed 600 DOOM frames into
  the same SDRAM over the DMA path (36 ms a frame, 0 dropped) 22,935 /
  22,831. Tooling note: capturing both consoles with two `cat`s at once
  dropped bytes from the 20K's; one capture at a time is clean. Next in
  direction 4: **step 2e (audio) is PARKED — the audio network is not
  soldered on the carrier (user, 2026-11-23)**; so the host's send path
  (kbusd single copy, the buffered transmitter) and the column/span drawer
  for DOOM (direction 6) are what remains workable without the iron.
- 2026-11-23 (night, later) — **the host's send path, step 1: kbusd sends
  straight from the caller's buffer — a DOOM frame over the bus 36 → 19 ms
  (820 k words/s), `doom` per-packet 83 → 60 ms, 0 retries / aborts in
  13,838 packets** (GPU.md 7). `packet(hdr, n, src)` replaces the copy into
  `tbuf`; built kbusd.cod csum 23843, pushed to the host's `/usr1/c2`, in
  service after a power cycle (the rc-started kbusd is invisible to the
  login shell's `ps`, so `kill N` cannot reach it — see the memory note).
  The power cycle also dropped the USB hub with all three adapters off the
  PC until it was re-plugged twice. **Step 2 is built, not flashed:** the
  host's 256-word transmit buffer (`KBUS_TX_AW` 8: 10,617 LEs, 34/52 M4Ks,
  slack 2.72 ns, backup `~/dev/kronos-backups/2026-11-23-host-txbuf/`),
  expected ~15 ms a frame and the end of the "no word from the CPU"
  aborts; step 3 = a node that fetches the host's memory itself (wire-bound
  5 ms a frame).
- 2026-11-23 (late) — **the buffered transmitter flashed (commit dbf28aa,
  EPCS checksum 0x04478115, id 0270) and measured: 23 ms a frame, SLOWER
  than the unbuffered 19.** The lesson (GPU.md 7): the CPU's move is ~1.1 us
  a word into any window, held or not — the host's send rate is its own
  memory-to-I/O copy rate — and a buffered node sends only after the last
  word is in, so the wire's 80 us per packet now follow the fill. The buffer
  stays as the vessel for step 3: a host DMA engine that fills it from the
  SDRAM (sharing the memory bus with the disk's DMA master), ~13 ms a frame
  with single-word reads, ~8 with a double buffer, ~5.5 with a burst read
  port on the host's SDRAM controller. Until then the stream path is 23 ms.
- 2026-11-23 (night, later) — **step 3 of the send path built: the host's
  DMA fill of the transmit buffer** (`kbus/rtl/kbus_txfill.vhdl`, GPU.md 7
  as built): registers 0x0EA `TXDMA` and 0x0EB `STGWIN` in the node's page;
  the engine reads the words from the SDRAM (a third master; the grant held
  from word to word while the CPU is quiet) and writes them into the node's
  window; the **staging window** above RAM_TOP (uncached, hence coherent
  with the flush-less write-back cache; closed at reset) is where the
  sources must lie — `kbusd` opens it and uses the fill for payloads at or
  above 7F0000h, `gpush` puts its pictures there. Bench `tb_kbus_txfill`
  PASS in the suite; Quartus 10,890 LEs (90 %), 34/52 M4Ks, timing closed;
  the OCB model boots its loader. Image, EPCS .pof, kbusd.cod and gpush.cod
  in `~/dev/kronos-backups/2026-11-23-host-txfill/`; the new kbusd/gpush are
  on the host already (they fall back to the CPU path on the current
  flash). **Awaiting the EPCS flash + power cycle for the measurement.**
- 2026-11-23 (night, later still) — **the first silicon boot of the DMA-fill
  image HUNG at kbusd's start** (the rc's "auto-sleep disabled", then a
  blinking cursor, no keyboard, no serial echo = the CPU stuck on a bus
  cycle). Cause, found by making the bench present the strobe the way the
  OneChipBook does: the top masks its strobe to the bus page with its own
  acknowledge (`kbus_stb <= ... and not kbus_ack`), so in the acknowledge's
  cycle the strobe is already low; `kbus_txfill` derived "this access is
  mine" from the strobe and so routed its acknowledge for TXDMA / STGWIN
  away in that very cycle — kbusd's first `inp(TXDMA)` never completed.
  Fix: the block's own acknowledge and readback come from its registered
  pulse (`c_ack <= my_ack or (k_ack and own_cpu)`, data latched with it);
  the bench now masks the strobe like the top and the committed block fails
  it at the first read, the fixed one passes. **Lesson for every register
  block on the host's bus page: never gate the acknowledge on the strobe.**
  Rebuilt (10,901 LEs, slack 2.9 ns) and reflashed (EPCS checksum
  0x0431A2C4); AS programming worked with the host hung.
- 2026-11-23 (night, the end) — **STEP 3 ON SILICON: the host's DMA fill
  works.** `kbusd stat`: "transmit DMA fill present; staging window open".
  `gpush stream n=100` **17 ms a frame, 923 k words/s** (19 unbuffered CPU
  move, 23 buffered); `gpush doom n=10` 51 ms (60 / 65); `chunk=64` 91 ms;
  16,602 packets, 0 retries / aborts; **`gputest check` on the card: both
  DOOM buffers bit-exact against the pictures' formula after the stream (0
  of 16,000 words differ in each)** — the staging window → fill → bus →
  the card's DMA path → SDRAM chain verified end to end, the host CPU out of
  the loop. The fill paces at ~19 cycles a word = the host SDRAM
  controller's single-read cost from this master; next for the rate: a
  burst read port on `sdram_controller` (the 20K's line port pattern; ~6 ms
  a frame, wire-bound) and/or a second transmit buffer. The send-path
  campaign so far: 36 → 19 (single copy) → 23 (buffered) → 17 ms (DMA fill).
- 2026-11-24 — **step 4 built: the line port of the host's SDRAM controller
  and the fill fed by bursts** (GPU.md 7 as built). `sdram_controller`: a
  burst of up to 64 words out of one row, a READ every second clock, the
  last with auto-precharge, the same read_lat capture pipelined, served
  ahead of the CPU with a waiting CPU request first between bursts; the SDRAM
  model's read pipeline became a queue (it could not stream back-to-back
  READs); `kbus_txfill` asks for bursts into a 256-word FIFO. Benches:
  `tb_sdram_line` (in `run_sdram_checks.sh`, the mutations still fail as
  intended) and `tb_kbus_txfill` on the real controller: a 255-word packet
  111 us TXDMA → TX_DONE (was 210 in the single-read model, 266 measured on
  silicon), every word right, a row-crossing packet split correctly; the OCB
  model boots its loader with the new controller and model. Quartus 11.0:
  11,178 LEs (93 %), 36/52 M4Ks, worst setup slack 2.51 ns (system clock),
  2.79 ns (pixel clock), TNS 0. Image + EPCS .pof in
  `~/dev/kronos-backups/2026-11-24-host-lineport/`; kbusd and gpush are
  unchanged (the TXDMA protocol is the same). **ON SILICON (EPCS checksum
  0x0434CC75, commit ee247ca): `gpush stream` 9 ms a DOOM frame, 1.68 M
  words/s (17 → 9); doom 51 ms and chunk=64 91 ms unchanged (the per-packet
  BIO path); 16,602 packets, 0 retries / aborts; `gputest check` bit-exact
  in both buffers.** The 9 ms = 64 x (~30 us fill + 80 us wire + ~30 us
  driver turnaround); the wire alone is 5 ms. Left for the rate: a second
  transmit buffer (overlap fill and wire) and a leaner per-packet path in
  kbusd. The day's send-path campaign: 36 → 19 (single copy) → 23
  (buffered, slower) → 17 (DMA fill) → 9 ms (burst reads). The host is at
  93 % of its logic (882 LEs left).
- 2026-11-24 (later) — **the 20K starts kbusd and gpud itself.** The card in
  the module was not the v5 image: its /profile.@ had no `/usr1/rc` line and
  /usr1 no rc.@, hence the by-hand start after every power cycle since the
  22nd. Installed over the UART (pushcod to /usr1, `cp` on the card's console,
  old profile = /profile.bak; `vm/vhdl/kbus/kronos/boot/README.md`): rc.@ =
  `kbusd &; delay 2; gpud &` (gpud HALTs without /dev/kbi0). Proven by a cold
  reload from the flash: the boot console prints both start lines before
  `username:`, and the host's `gpush status` answers at once. kbnet/pingd stay
  manual on the 20K (kbnet beside gpud untried).

- 2026-11-24 (later) — **the IGD480 mode STARTED: the design is GPU.md 13,**
  taken from the original driver (the only description there is): registers
  at 1F0000h (SHIFT `(row*512+col)<<10`, LOCK, 16 PALET words in the
  complemented bit-reversed nibble encoding, pause = vblank), four 512x512
  planes at 1F8000h, 480x360 shown doubled and centred as VMODE 2, the
  palette to the host over channel 7, `ADDR_BITS` 22 for the real plane
  addresses. Six steps; step 1 = the scanout mode proven with the planes in
  the spare region 1B0000h, before any address change. Open: the vertical
  convention (SHIFT row 151 at ldcy 0) — settled by the first picture.
  **Step 1 BUILT the same afternoon:** vid_scan VMODE 2 with PLANE_BASE /
  IGD_SHIFT / IGD_PAUSE (09h-0Bh), four plane RAMs, four 16-word bursts a
  row; `tb_vid_scan` pixel-exact on three panned frames (wrapping both
  ways); the bitstream meets timing; **on silicon from an SRAM load `gputest
  igd` runs the mode with no underrun**; the eye confirmed the geometry
  (centred 960x720 window, blocks, index-15 frame); the colours are the host
  palette's RGB332 indices 0-15 (no red: black to dark greens and blues) as
  expected until step 4. **IN THE MODULE'S FLASH since 16:38 the same day,
  cold start proven** (the write restarted the module: login, clock right,
  rc daemons up, `gpush status` answers; backup
  `~/dev/kronos-backups/2026-11-24-igd480-step1/`).

- 2026-11-24 (17:04) — **IGD480 step 2 DONE: the 20K decodes 22 address
  bits** (GPU.md 5 and 14): the I/O page at 3FF000h and the bus window at
  3F4000h (where the microcode's truncation of the OS's and kbusd's 32-bit
  addresses puts them — nothing in software changed), `GPU_TOP` 200000h so
  the whole SDRAM is the OS's or the GPU's, the planes at their original
  1F8000h. The one hidden dependency was the data cache's non-cacheable
  gate, which compared address bits 20..16 and now spans `address_size-1
  downto 16` (mk_datacache_dm.py). Proof: cache bench, boot sim identical to
  the 21-bit reference, clean build (Fmax 50.0 MHz), and on silicon from an
  SRAM load: boot, clock over the bus, `gputest igd` at 1F8000h, blitter,
  `gpush stream` 10/10. **Not in the flash yet** (the flash holds step 1).
  Lesson: never edit a script while bash runs it (build.sh's post-build
  report broke when its header grew under the running shell; the bitstream
  itself was fine). Next: step 3, `igd_regs` at 1F0000h.

- 2026-11-24 (17:40) — **IGD480 step 3 DONE: the driver's registers at
  1F0000h** (`gpu/card/igd_regs.vhdl`, GPU.md 13): SHIFT, LOCK, the 16 PALET
  words and pause as the 1990 driver reads and writes them, decoded by the
  top ahead of the SDRAM and independent of GPU_WIN; a SHIFT write lands in
  vid_scan's own IGD_SHIFT through a second write port; "in vertical
  blanking" is the whole 38-line blanking (the driver's window for its
  palette writes), which vid_scan now exports; our own PALSTAT (1F0021h) =
  "a palette word was written", for step 4's daemon. Proof: `tb_vid_scan`
  31/31, boot sim, clean build (Fmax 53.3 MHz), silicon from an SRAM load
  (`gputest igd/pal/vbl`: SHIFT through memory = the I/O register, palette
  round trip, PALSTAT, the driver's own init wait returns, blanking measured
  37 lines of 806; `gpush stream` 10/10 meanwhile). **In the flash since
  ~17:45** (backup `~/dev/kronos-backups/2026-11-24-igd480-step3/`).

- 2026-11-24 (18:22) — **IGD480 step 4 DONE: the palette reaches the host
  over channel 7** (kbusd on both ends, BUS.md, kbus README, GPU.md 13): a
  card's kbusd polls its igd_regs' PALSTAT once a tick and sends the 16
  PALET words; the host's kbusd decodes them through the driver's `ptrans`
  and loads its palette RAM entries 0..15. Proven after the host's power
  cycle: `gputest pal` (the driver's default palette) → PALSTAT taken within
  four frames, card sent 1, host received 1. The IGD test picture now shows
  the driver's sixteen colours. Found on the way: the 20K's USB-serial
  bridge (the "20K's FRIEND", interface 1) can die mid-session in both
  directions while the card runs on — a USB device reset does not revive
  it, a power cycle does; the bus terminal (`kterm`) is the way in
  meanwhile. Next: step 5, the original software (`/ipr/IGD480`, BMG)
  for the first picture and the vertical convention.

- 2026-11-24 (18:35) — **IGD480 step 5 STARTED: the 1990 driver runs
  unmodified on the card, BMG needs the graphics microcode.** `igdfirst`
  (Screen + BMG) attached to `/dev/scr0`: the driver's init ran, the screen
  and bitmap it describes are the originals (480x360, 4 planes at
  1F8000h..1FE000h), its palette writes reached the host (6/6). `BMG.rect`
  then trapped (TRAP 7, unimplemented instruction): BMG's inner loops are the
  Kronos 2.6 graphics opcodes (`bmg` F9h and its ten sub-ops, `bblt`, `bmv`,
  `bbu`, `bbp`), absent from the FPGA core's microcode, present in the VM
  (VM.cpp) as a golden model. DECISION PENDING: microcode (weeks) / a
  software BMG behind the unchanged BMG.sym (days, recommended) / trap-7
  emulation. Reading BMG also settled the vertical convention on paper: y = 0
  is plane row 511 (`H-1-y`), so the original hardware showed rows
  SHIFT+1..SHIFT+360 — a `+1` in vid_scan once the first picture confirms.

- 2026-11-24 (19:22) — **the SOFTWARE BMG: the first IGD480 picture drawn by
  the original stack.** Decision: option (b). `vm/vhdl/gpu/kronos/bmg/`
  (README): `mk_bmg.py` derives `BMG.m` from the original source with only
  the microcode wrappers replaced by Modula-2 (gbblt/bmv/dch/in_rect/_vline/
  _line/_clip/_circ/_circf/_trif as the VM does them; `arc` dot by dot);
  compiled against the unchanged BMG.sym = a drop-in BMG.cod. `bmgtest` in
  the VM compares it with the microcoded original plane for plane: 125
  checks, ALL identical (19:50) once two reference quirks were understood —
  the VM's clip() double `-1` (deliberately not copied; `--vmclip` for the
  exact comparison) and C's truncating halves against the Kronos floor DIV
  in the bisection. Kronos facts: BITSET `<<`/`>>` rotate; DIV floors;
  anonymous array types differ. On the card `igdfirst` ran through from /usr1/c2 — bands, frame,
  diagonal, disc through the 1990 driver + Screen + BMG. 19:45: INSTALLED as
  the card's `/bin/BMG.cod` (original kept at /usr1/kb/BMG.hw.cod), proven
  by `igdfirst` from `/`. Next: the eye on the panel (vertical convention,
  the +1), then the original drawing programs (fed, wnd, PCX) and step 6.

- 2026-11-24 (21:30) — **`ped`, the 1989 PCB editor, built for the card**
  (`vm/vhdl/gpu/kronos/ped/`, README): 28 modules compiled in the VM in 90 s
  (pedMouse patched for `fs.root()`, cdsHash dropped), the stub mouse driver
  `busmouse` (`mou0`, MOUSEqq's protocol, no events yet — step 6 feeds it
  over the bus) installed on the card with `/dev/mou0`, the .cod set and
  `mbus.mdl` pushed to /usr1/ped. To run: picocom on the card's console,
  `cd /usr1/ped; ped`, the panel is the screen. Not yet started.

- 2026-11-25 — **the original software on the card.** The 1988 games
  (`vm/vhdl/gpu/kronos/games/`: tetris, xonix, chess, lr, udav on rebuilt
  1987-88 libraries) on a software `videoGames` + the LabtamVDU framebuffer;
  ped's VG/Menu without the graphics microcode (`ped/mk_vg.py`); **a
  microcode bug fixed in the core** (QUOT SHRQ/ANDQ: x DIV 2^k by a constant
  gave x DIV k, 5e5ce32), in the 20K's flash and the host's EPCS; launchers in
  /etc; **bCAD (1991)** built and running (d6fa068, 1ae7b18); the plan for the
  2.6 graphics microcode noted (above).
- 2026-11-26 — **GPU.md 13 step 6 DONE: a USB mouse on the host drives ped
  and bCAD on the card.** The host decodes a low-speed USB mouse on its
  Type-A socket (usb_hid_host in VHDL, SET_PROTOCOL(boot) added to its
  firmware; 518 LE + 1 M4K, the host is at 97 %; in the EPCS, backup
  `~/dev/kronos-backups/2026-11-26-usb-mouse-setproto/`); `kterm` carries
  the mouse in its key packets, the card's SIOkbus feeds busmouse (through
  READY: a CONTROL inject deadlocked against CPD); Ctrl-Q in kterm shows
  the card's text console. Same day: **the IGD480 +1 row** in vid_scan
  (GPU.md 13 step 5, GHDL).
- 2026-11-30 / 12-01 — **SOUND: step 2e (0) and (1) DONE on silicon, in both
  flashes — with no soldering.** The parked contact-49 network is replaced by
  the laptop's own stereo 6-bit DACs (TR p.7) fed from the video stream: the
  card puts a stereo sample in every HS pulse (six bytes on VD, marker +
  check), the host's `audio_in` (I/O 046h-047h) plays it through a
  first-order modulator; 48,363 Hz, the line clock at both ends. The card's
  `gpu_aud` (I/O 120h-125h): a test sine and a 512-sample stream FIFO at a
  16.16 step. `snd beep` / `snd sine` / `snd play DSPISTOL` heard; `snd
  watch` 48,360 of 48,360 a second; soak 3 rejected of 14.5 M. Costs, all
  paid: PCLK 202.5 → 315° (the payload's framing, swept), the host's unused
  TLB removed (98 % LEs, timing), the card's I/O reads registered (Fmax
  52.3 → 58.8 MHz; Gowin's P&R options give the same placement bit for bit,
  so only the source can fix timing). DOOM demo1 unchanged (9,165 realtics
  from the flash). Card flash = `kronos20k_aud_iorw.fs`
  (`~/dev/kronos-backups/2026-11-30-pre-audio-20k/`, the old flash beside it;
  the verify failed on USB again, the cold start proved it). GPU.md 8. Next:
  (2) 8 voices from the SDRAM, (3) DOOM's I_StartSound.
- 2026-12-01 — **SOUND step 2e (2): THE 8-VOICE MIXER, on silicon and in the
  card's flash** (`kronos20k_mix.fs`, verify passed). `gpu_aud` source 3: eight
  voices of 8-bit PCM read straight from the SDRAM (DOOM's lumps where they
  lie) through the line port behind the scanout, ahead of the blitter, each
  at its own 16.16 step and L/R volume, + the stream FIFO; I/O 126h-12Dh. The
  voice state lives in one block RAM: in flip-flops it cost 7 % of the logic
  and the CPU's placement (Fmax 54.0); in the RAM Fmax is 63.3 MHz. `snd mix
  NAME...` plays up to eight lumps at once; DOOM demo1 under four looping
  voices 9,114 realtics (9,156 idle), 0 late mixes. Bench
  `gpu/card/run_mix_sim.sh` (line-by-line model, mutations caught). Next:
  (3) DOOM's I_StartSound / I_UpdateSoundParams on the voices.
- 2026-12-01 (night) — **SOUND step 2e (3): DOOM'S SOUND EFFECTS** play on
  the laptop's speakers (`vm/doom/src/i_sound.c` on the mixer; direction 6's
  log has the details): demo1 traced identical to the host, ~1 % of the frame
  rate. **Step 2e is complete.** Music needs a synthesizer — open.
- 2026-12-04 — **MUSIC: the card's FM SYNTHESIZER** (`gpu/card/gpu_fm.vhdl`,
  GPU.md 8): 18 OPL-style 2-operator channels (two OPL2 banks, OPL3 pan),
  one sample a line computed serially from one block RAM, plus a 512-entry
  TIMED write queue (FMQ) so the notes keep time whatever DOOM's frame rate.
  Spec `fm_model.py`, benches `run_fm_sim.sh` (every sample compared).
  Cost ~1,070 LUT + 236 ALU, logic 94 %; at 57.86 MHz the best of eight draws
  reported 61.35 (0.5 under the margin rule) and passed on silicon: the
  13-run soak 13 x 50/50 with music, **FLASHED**, cold start heard and
  checked (demo1 -fsum 100 50/50, 7,945 realtics)
  (`~/dev/kronos-backups/2026-12-04-fm/`). DOOM's side is in direction 6.

**Brief for the GPU session (step 2, written 2026-10-26 for a fresh
`/direction 4`) — history: steps 2a-2d were done 2026-11-22/23.** Read BUS.md §9a (the design: all video made in the 20K,
returned as 1024x768@60 8-bit palette indexes over the slot into the
Cyclone's own VGA pins, which feed both the laptop panel and the VGA
connector; one format always, user's requirement) and §5b (the carrier's
wiring). What is fixed: the bus occupies 20K pads 77 76 48(VLD#) 74 73 72 71
27 28 29 30 31 41 42 86 and slot contacts 1 2 15 26-33 37 38 40 41-47
(§5b); the §9a plan of 2026-09-19 is STALE on three points — pad 48 (its
PCLK) now carries `VLD#`, pads 52/53 are config pins (53 was `CON_TX`), and
the HDMI connector is gone, so its TMDS pads 33-40 are free plain IO (bank
3.3 V). Free slot contacts: 3-14, 16-25, 34-36, 39, 44, 46, 49 — contact 8 is
the Cyclone's DPCLK5 and stays the PCLK candidate. Host side: `vga_console`
(M4K text RAM, escapes interpreted inside) on the 18-bit resistor DAC, pins
74/75 = VS/HS, 77-104 = RGB (the `.qsf`); `vga_probe.vhdl` = the 105-LE
pattern generator that once proved the VGA path alone. 20K budget after the
Kronos: logic 38 %, BSRAM 46 % (16 of 46 blocks: the cache's 4, the TLB, the
bus node's buffers, microcode), DSP 7 %, Fmax 49-58 MHz at 30.857 — the
video side is its own clock domain (27 MHz x 12/5 = 64.8 MHz from the rPLL,
or 65 MHz from the on-board MS5351; totals must match, the rate need not).
Steps, in order, each proven before the next: **(2a)** the pin plan: pick
PCLK on a clean pad (49 is the last clean one; 33-40 for `VD0..7`; HS/VS on
54/55 or two of 33-40; `CON_TX` on 51 or 25/26 — decide with direction 3,
then wire; the walking-zero check of `boards/walk/` after any rework).
**(2b)** the probe pair, SRAM-only on both ends (a probe is not a
`kbus_alive`-gated bus node): the 20K drives PCLK + HS + VS + VD[7:0] with a
worst-case pattern at the real 65 MHz; the host runs a `vga_probe`-class
bitstream that samples the bundle on PCLK and shows it on the panel (the
real path) and counts mismatches against the expected pattern on the UART —
sparkle on fine detail is the failure mode, not a dead machine. **(2c)**
`vga_console` moves to the 20K (BSRAM text RAM), the host keeps a ~30 LE
serial tap of the console bytes on `CON_TX` (works with no bus driver and
no OS), the palette RAM 256x18 (one M4K) + ~12 registers and a "no video
card" fallback pattern when PCLK is absent; the host gains ~25 M4K and ~770
LE. **(2d)** a 786 KB 1024x768x8 framebuffer in the 20K's SDRAM with a
line-buffered scanout (47 MB/s — a second master on `sdram20k`'s Wishbone;
the arbiter that served the boot DMA is the place), written over the bus;
fill/copy/scroll/text commands in the 20K because a full redraw from the
host is ~76 ms at 10 MB/s; DOOM keeps a 64 KB BSRAM frame + a 320x200 →
1024x768 scaler (the 20K's free BSRAM after the Kronos is ~30 blocks = 540
Kbit: the frame fits, barely — or it lives in SDRAM too). Rules that apply:
GHDL before silicon (`sim/run_boot_sim.sh`, and a testbench for every new
block); SRAM loads with `load20k.sh`; reconfigure from flash only with the
UART port closed; never flood the 20K's console (the debugger wedges, only
a host power cycle revives it); the OS on the board is the December world
with the net kernel — nothing OS-side changes until (2c). Open questions
this step must answer: q. 3 (framebuffer window on the bus vs a command
queue — direction 2 owns the transport) and q. 7 (whether the original
IGD480 bitmap display, 480x360x4 planes at word 1F8000h, is worth a second
mode once a framebuffer exists).

---

## Direction 5 — The components seen from the OS: drivers and applications

**Goal.** Excelsior on the host sees the cards as devices and the other cores
as peers: a GPU device (framebuffer/blit/palette/flip), a sound device
(play/mix), a bus channel driver, remote boot and a remote disk for cores
that have none, and the tools to flash a card's bitstream from the Kronos
itself.

**Where we are (2026-12-05).** **All the drivers are user-space programs, on
both machines, with no kernel change.** `kbusd` (`vm/vhdl/kbus/kronos/kbusd.m`,
started with `kbusd &` by the rc.@ scripts) is the bus driver: `/dev/kbo0`
(write = send to the node/channel in word 0; one write is split into
255-word packets), `/dev/kbi0` (read = next message, header + payload;
READY / WAIT work), `kbi1` (channel 5), interrupt line 3 (vector 13h), the
netdrv link `kb0` (IP on channel 1), the card's clock on channel 6, DOOM's
palette on channel 7; `kbusd stat` prints counters. Message format: the
header comment of `kbusd.m`. `kbnet` + `pingd` = IP over the bus (ping 10/10
both ways, 2026-10-25). On the card (`vm/vhdl/gpu/kronos/`,
`vm/vhdl/kbus/kronos/`): `gpud` (the framebuffer / blitter / text service),
the 1990 IGD480 driver unmodified with BMG in software (ped, bCAD, the 1988
games), `busmouse` (`/dev/mou0`, fed by the host's USB mouse through
`kterm`), TT2KB + SIOkbus (the host's console logs into the card), `snd`
(the stream and the 8-voice mixer), DOOM's i_video / i_sound (direction 6).
On the host: `kterm`, `gpush`, `kmou`, `gputest`. Through the file system
~1000 messages/s against ~2500/s from direct register access; the send path
is DMA-filled (direction 2). Also reusable: the driver model (SYS.DOC part
10; the handbook §2), the pluggable network kernel (`netKernel`/`netdrv`/
`ip`, direction 1), the I/O-page convention for new registers, and the UART
deploy loop. Open: the host as a gateway (ip.m does not forward) and
UDP/TCP between the machines, `kbusd` in the kernel, remote boot/disk,
flashing the cards from the Kronos (JTAG contacts reserved, not wired), the
disk layout (q. 5). How to drive the board from a session: direction 2,
"How to pick it up".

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
4. Applications: ~~DOOM~~ (playable, direction 6), ~~a framebuffer console
   on HDMI~~ (HDMI is gone; the console reaches the panel through the card,
   2026-11-22), a music player (open; the card's FM synthesizer exists).
5. **Kronos disk layout (recorded 2026-12-05, not started).** The card
   volumes grew opaque directories: `/usr1/c` (the July K&R toolchain),
   `/usr1/c2` (the optimized K&R toolchain + many tools: kbusd, sleeptime,
   csum, unhex, unpack, kterm, ...), `/usr1/c3` (the ANSI toolchain),
   `/usr1/mm` and `/usr1/mmx` (Metamath), `/usr1/kb` (bus drivers + test
   leftovers on the 20K), `/usr1/doom`, `/usr1/bcad`, `/usr1/ped`,
   `/usr1/games`, `/usr1/labtam`. Goal: a transparent layout (e.g.
   `/usr1/c/{knr,opt,ansi}` or named toolchain dirs, `/usr1/bin` for tools,
   `/usr1/apps/<name>`, the drivers in one place, test leftovers removed),
   with the PATH/profiles, the rc.@ scripts and the push tools (`vm/uart`)
   updated. Decoupled from the repository restructure.

**First steps.** (1) ~~Host bus driver~~ — `kbusd` done (devices first,
the user's choice 2026-10-25). (2) ~~**IP over the bus**~~ — DONE
2026-10-25 (`kb0` inside `kbusd`, the log).
(3) `kbusd` into the kernel (`IMPORT` in system.m like osNet) once its
interface settles. (4) ~~A user program that writes a test pattern into the
GPU window~~ — DONE 2026-11-23 (`gputest`, `gpush`). (5) Remote disk.
(6) The disk layout of q. 5.

**Files/Memories.** `vm/vhdl/kbus/kronos/` (kbusd, kbdtest, kbtest,
README, build_kronos.sh), `excelsior/src/sys/{os,net}/`, `doc/sys1..sys4.doc`,
`doc/KRONOS-EXCELSIOR-HANDBOOK.md` §2; `excelsior-handbook-and-worlds`,
`modula-def-time-version-keys` (rebuild rules), `world-rebuild-closure`.

**Status log.**
- 2026-09-14 — Direction opened.
- 2026-10-25 — `kbusd` + `kbdtest` written and proven on the board (in
  direction 2's work; details in its log): devices kbo0/kbi0, bulk writes,
  interrupt-driven receive, counters; 0 failed messages.
- 2026-10-25 (night) — **Step 2 DONE on silicon: IP over the bus between two
  Excelsior machines.** `kbusd` is also the netdrv link `kb0` (NETslip's
  structure; one IP frame <= 576 bytes = one packet on channel 1; its own
  ring, dropped not refused when full; node from the IP destination,
  10.0.0.(N+1)); `kbnet` binds ip (a card = 10.0.0.(N+1), every other net via
  the host; a host that already has an address gets kb0 as its gateway to
  net 10); `pingd` answers ICMP echo (ip has no ICMP). After a reboot:
  host `kbusd & ; kbnet ; pingd &`, 20K `kbusd & ; kbnet` -> **`ipping
  10.0.0.1 n=10` on the 20K: 10/10; `ipping 10.0.0.2 n=10` on the host
  (pingd on the 20K): 10/10.** Lessons: an ICMP owner that dies without
  ip.remove makes ip call freed code and kills kbusd's input process (pingd
  now removes itself; `pingd -f` takes over a stale owner); ip cannot
  unbind a link, so IP needs a reboot after a kbusd restart. Not yet: the
  host as a GATEWAY (net + kbnet with WiFi up) and forwarding the 20K's
  traffic to the internet (ip.m does not forward), UDP/TCP between the two.

---

## Direction 6 — DOOM, playable

**Goal.** DOOM (linuxdoom-1.10, `~/dev/DOOM`; chocolate-doom also on disk for
reference) runs on the Kronos with the GPU card at a playable frame rate —
the user's bar is "not 1-3 FPS", i.e. 15+ fps at 320x200.

**Where we are (2026-12-05).** **DOOM is PLAYABLE and the goal is met.** On
the 20K (the d4f image, 57.86 MHz, in its flash; direction 8) demo1 runs at
**24.55 fps headless and 18.84 fps on the panel with the 8-voice sound
effects and the FM music**. It is played at the OneChipBook through `kterm`
(the `doom` launcher in the card's /etc; the host's keyboard and USB mouse);
every build is traced identical to the host model (`-trace 35`, `-fsum`;
benchmark with `-config nocfg`). What carried it (status log): the
microcode drawers SYS 10h-17h, FixedMul/FixedDiv in microcode, word
memset/memcpy, a diffed status bar, lean wall/plane/sprite loops, the memory
path (closed rows, the 2-way data cache, one-cycle and byte stores), the
clock 46 → 51 → 57.86 MHz, the hardware frame copy, and direction 8's core
work. Next: the games after DOOM (below). More DOOM speed is now this
direction's own code (direction 8 is closed). Known hazards that remain for
the next ports: the byte/word pointer split (`kronos-pointer-punning`),
the data layout (short = 4 bytes, word-aligned members), negative division
semantics (pcc `-q`), pcc eliding all-zero static initialisers, the 64 KB
code limit per module.

**The arithmetic to face (the estimate of 2026-09-14 / 11-23 — history; decided by building: the drawers went into the 20K's microcode and DOOM runs on the 20K).** The host Kronos does ~15,000 dhrystones ≈ 8.5
DMIPS; a 386DX-33 (≈11 DMIPS) ran DOOM at roughly 10 fps in low detail, a
486DX2-66 (≈54 DMIPS) at the 35 fps cap. So the host alone lands near 5-8 fps
even with a perfect compiler. **Refined 2026-11-23 from the 20K's measured
store rate** (~1 M words/s in a tight Modula loop, gpud's fill): DOOM's
column loop is ~3x a fill step per pixel (shift, mask, two byte table loads,
a byte store, two adds) → 250-350 k pixels/s on the 20K, two thirds of that
on the host; 64000 pixels = 190-320 ms of drawing, which is ~60 % of a
frame, and FixedMul is a software 64-bit multiply → 300-450 ms a frame:
**2.5-3.5 fps on the host, 3.5-5 on the 20K at full detail; low detail plus
a smaller view ≈ 2x.** The transport is not the limit (36 ms a frame today,
~5 ms at the wire). The 15 fps bar needs the column/span drawers in the 20K
(the blitter of 2026-11-23 is their first piece: a read-shift-mask-write
engine over the SDRAM; a 16.16 step and a colormap make it a column drawer)
AND a faster core for the BSP/visplane 40 %. Playable needs one of: (a) DOOM on the 25K core
(the 9K already reaches 736 dhrystones/MHz; a GW5A at 60-80 MHz should give
4-6x the host), (b) the column/span drawers and the frame copy moved into
the 20K (the renderer is ~60% of DOOM's time), (c) both. This decision
belongs to direction 2/4 and must be taken before the port, because it fixes
where the framebuffer lives.

**Open questions.**
1. ~~Uniform byte pointers in pcc versus per-program rewrites~~ — ANSWERED
   2026-11-26: neither was needed; the obstacle was the data layout (WAD
   records read field by field), pointers needed one fix in z_zone (the log).
2. ~~Which core runs DOOM~~ — ANSWERED 2026-11-27: the 20K, with the
   drawers in its microcode.
3. ~~Input~~ — ANSWERED 2026-11-28/30: the host's keyboard and USB mouse
   over `kterm` / the bus to the card's TT2KB and busmouse.
4. ~~WAD storage~~ — ANSWERED 2026-11-27: the card's FAT partition.

**First steps.** ~~(1) Compile linuxdoom-1.10 with pcc in the VM~~ — DONE
2026-11-26. ~~(2) Timedemo in the VM~~ — DONE 2026-11-26. ~~(3) I_video for
the GPU, I_sound~~ — DONE 2026-11-27 (video), 2026-12-01 (sound),
2026-12-04 (music). Next: the games after DOOM (below).

**After DOOM — the next 80s-90s games (candidates, 2026-12-04; not
started).** What decides the ranking: pcc is C only (Wolf4SDL, ScummVM,
DXX-Rebirth, eduke32, Aleph One are C++ → start from the ORIGINAL C
sources); the byte/word pointer split punishes pointer punning and
pointer-through-varargs; short = 4 bytes and word-aligned struct members
(binary file records read field by field); 64 KB of code per module; 4 MB
per Excelsior file. What the machine offers: a ~486-class CPU (DOOM 24.55 fps
headless), the 256-colour framebuffer + blitter, the 8-voice sample mixer,
the 18-channel OPL-style FM synthesizer, mouse, TCP over SLIP, a second
Kronos on the bus. All candidates have released source; shareware data
(heretic1.wad, Wolf3D episode 1) is redistributable, full games need data
files the user owns.

*Tier 1 — almost free after DOOM:*
- **Heretic** (1994) / **Hexen** (1995), GPL — the same engine; sources on
  disk in `~/dev/chocolate-doom/src/{heretic,hexen}`; the i_video/i_sound
  layer, the microcode drawers and the MUS→OPL sequencer carry over. Cost:
  Chocolate Doom's lib layer (C99, SDL) instead of linuxdoom's; Hexen's hub
  saves need file writes (DOOM's `-dump` runs died in the OS's writes).
  Strife (Chocolate Strife, reconstructed source) the same way.
- **Wolfenstein 3D** (1992) / **Catacomb 3-D** (1991), GPL — far lighter
  than DOOM; the music is AdLib IMF = raw OPL register writes with delays →
  straight into the card's timed FMQ queue (the simplest music path of any
  game). Cost: the original is Borland C + x86 asm — the wall scaler and
  the raycaster in C or as a microcode drawer (like SYS 10h).
- **Rise of the Triad** (1994), GPL — a heavily extended Wolf engine in C;
  bigger, more asm to replace.

*Tier 2 — text games on the native console (VGA console, kterm):*
- **Rogue** (BSD), **Hack / NetHack 3.4.3** — NetHack supported K&R
  compilers and small machines for decades, many modules.
- **A Z-machine interpreter** (Frotz's portable core) — Infocom-era stories
  (own data files) and hundreds of free ones; byte-oriented, suits `char *`.
- **Colossal Cave** (public domain).

*Tier 3 — showcase ports, more work:*
- **Micropolis** (SimCity 1989, GPL) — integer C simulation core; tiles via
  the blitter, the mouse works; a new UI needed (the original is Tcl/Tk).
- **The Ur-Quan Masters** (Star Control II 1992, GPL) — MOD music is 4
  channels → fits the 8-voice mixer; big; content packages > 4 MB → split.
- **Descent** (1995, non-commercial source licence) — fixed-point 3D suits
  an integer CPU; asm parts to replace.
- **Quake** (1996, GPL) — C fallbacks for all its asm (`id386=0`), the
  32-bit `double` suffices; a few fps expected → a benchmark, not a game.
- **Duke3D / Build engine** — AVOID: pointer↔int casts everywhere, head-on
  into the byte/word split.

*Suggested order:* (1) Heretic — the most reuse, proves the port layer is
not DOOM-specific; (2) Wolf3D — a new engine, a trivial music path;
(3) NetHack as a light parallel track; (4) Star Control II or Quake as the
next flagship. Bonus demo: DOOM/Heretic netplay between the OneChipBook and
the 20K over the interprocessor bus (if the host renders fast enough).

**Files/Memories.** `vm/doom/` (the port: `build.sh`, `hostbuild.sh` = the
host model, `README.md` incl. "Playing", `fmtest/`),
`vm/pcc-host/{ANSI-FRONTEND,OPTIMIZATION,MX-STUDY}.md`,
`~/dev/DOOM/linuxdoom-1.10`; `doom-port`, `microcode-doom-drawers`,
`ansi-c-frontend-plan`, `ansi-next-steps`,
`kronos-pointer-punning`, `pcc-codegen-optimization`, `tang9k-card-design`,
`metamath-on-board`.

**Status log.**
- 2026-09-14 — Direction opened.
- 2026-11-26 — **DOOM RUNS ON THE KRONOS (in the VM): the shareware demo1
  plays and renders.** `vm/doom/` (README in the commit messages, memory
  `doom-port`): linuxdoom-1.10 imported pristine (80b2a73), then ported --
  build.sh = cpp -> pcc **-q** -> aopt -> asm -> clink, 64 modules, 369 KB.
  Open question 1 answered differently than expected: the obstacle was not
  pointer punning but the DATA LAYOUT (short = 4 bytes, every struct member
  word-aligned), so the WAD's packed records are read field by field and
  patches are converted on load; pointers needed only z_zone's marker fixed.
  The compiler gained what DOOM needs (627493f, 36f12de, c9d935f, 5391fec):
  char-matrix string rows, exact-fit strings, enum `^=`, and `-q` = ANSI
  truncating signed division (QUOT) + real unsigned compares. Platform rule
  found: **a module's code must stay below 64 KB** (16-bit saved return PC).
  `hostbuild.sh` = the same sources on Linux = the golden model (demo1 in 3 s,
  5026 gametics like woof-doom), `-trace N` to diff the two, `-dump N` frames.
  **In sync: the Kronos `-trace 35` equals the host model on all 143 samples**
  (after one fix: pcc ignores `signed`, so `(signed char)*p` stayed unsigned).
  The VM plays about 13 frames/s headless. Inner column loop = ~27
  instructions/pixel (pcc), the first optimisation target. Next: diff the
  traces, the board (real fps), I_GetTime from the OS timer, the 20K as the
  display, keyboard input.
- 2026-11-27 — **DOOM RUNS ON SILICON: demo1 on the Tang Nano 20K's Kronos,
  4.26 fps headless at full detail (5026 gametics in 1179 s), and its
  `-trace 35` equals the host model on all 143 samples** — compiler, port and
  the core's microcode agree end to end. The 20K (22.9K dhrystones, 6.75 MB
  below the GPU area) runs it with a 3.9 MB heap and a 3 MB zone; files came
  through its FAT partition. Matches the pre-port estimate (3.5-5 fps on the
  20K). The OneChipBook host has not run it yet (its own card needs the files).
- 2026-11-27 (later) — **THE PICTURE ON THE PANEL, IN DOOM'S COLOURS** (the
  user's eye): `i_main -timedemo demo1 -mb 3 -gpu` on the 20K copies each
  frame into the GPU's DOOM buffers (1B8000h/1BC000h, uncached above
  RAM_TOP; memcpy = one block move) and flips at vblank through the
  memory-mapped I/O page; the palette goes to the host through a new kbusd
  mailbox (word 1B7F00h: magic, sequence, 768 RGB bytes; one 192-word
  channel-7 packet; the host loads all 256 entries) — 20 palettes received
  in the first minutes of demo1, 153 over the whole demo, the flashes
  included. The display costs ~3 %: 4.12 fps (5026 gametics in 42735
  realtics) against 4.25 headless, ~8 ms a frame for the uncached copy. Trap: a
  function added at the top of i_video.c renumbered its procedures, and the
  unchanged modules on the card, which call by number, hit the wrong ones
  (a false "Z_Malloc failed") — new functions go LAST. Next: the column/span
  drawers (speed), a 35 Hz I_GetTime from the OS timer, keyboard input over
  the bus (kterm already feeds the card).
- 2026-11-27 (evening) — **THE PROFILE** (`KRONOS_PROF` in vm/int: every
  instruction counted by module and PC; `vm/doom/prof.py` maps them to the
  functions through the .cod procedure tables and the .a order). demo1, the
  20K's binaries: **2.235 M instructions a frame** (the 20K's 7.25 M cycles a
  frame = 3.24 cycles an instruction). **The two pixel loops are 62 %**:
  R_DrawColumn 38.6 % (27 instructions x 30,660 pixels a frame), R_DrawSpan
  25.3 % (37 x 15,152); then R_RenderSegLoop 5.6 %, FixedMul + FixedDiv2 +
  FixedRecip32 5.9 %, R_DrawPlanes/MakeSpans/MapPlane 5 %, clib memset 2.7 %
  + memcpy 1.5 %, V_DrawPatch 2.1 %, sprites 3.4 %; the game logic (p_*) only
  ~2.7 % (~60 k instructions a tic: ~15 % of the CPU in real play at 35 tics
  a second and 46 MHz). Plan (agreed with the user): 1. the 20K's CPU clock
  30.86 -> 46.29 MHz (the build met 53.3 MHz; the 46 MHz build meets 55.0);
  2. microcode column/span instructions; then the fixed-point math and the
  setup code.
- 2026-11-27 (night) — **THE 20K AT 46.29 MHz ON SILICON: dry 34,722 (x1.51),
  DOOM demo1 6.40 fps (5026 gametics in 27475 realtics, x1.51), -trace 35
  identical to the host model** (142 samples captured, one lost at a capture
  seam). The design follows CLK_HZ, so the clock is the PLL (27 x 12 / 7,
  build.sh `CLK_MHZ=46`; Fmax 55.0 at 21.6 ns) — but the SDRAM needed its read
  captured ONE CYCLE LATER (`CAPADJ=1`, the top's SDRAM_CAP_ADJ): with the old
  capture every 46 MHz boot died at random. `build.sh SDRAM_IO=1` (the SDRAM's
  clock and the -6 grade's tAC/tOH/tIS/tIH as SDC delays) shows why: the round
  trip (DQM out 9.1 ns behind a gate, reads 5.3 ns, all fabric routing — the
  SiP SDRAM's pins have no I/O registers) left 0.25 ns at 46 MHz, whatever the
  phase. GHDL cannot judge it (its model has no routing delay; the 4 MB boot at
  46 MHz matches 30.86 to the last transmitted bit edge), so the board swept
  the SDRAM clock phase (`PSDA=`, the top's SDRAM_PSDA): 180..337.5 degrees all
  boot with CAPADJ=1; 270 ("1100") passed the full validation above. The
  20K's serial bridge died once more after the reloads (the known gotcha; the
  card fine over kterm, which carried the tests).
  **FLASHED the same night** (the 270-degree image, `openFPGALoader -f
  --verify`, read back 100 %; the module restarted from it: dry 34,722); the
  second half of the sweep booted too (0..157.5 degrees: all 16 phases boot
  with CAPADJ=1, so the login is no discriminating test). The tree's default
  build is now that configuration (46.29 MHz, SDRAM_PSDA "1100", CAP_ADJ 1,
  cpu_clk 21.605 ns; `CLK_MHZ=30` = the old clock): logic-identical to the
  flashed image, not bit-identical (Gowin placed it differently), checked on
  silicon (dry 34,722) and in GHDL (the bench pins the ideal model's pair,
  180 degrees / CAP_ADJ 0).
- 2026-11-27 (late night) — **DOOM'S PIXEL LOOPS IN MICROCODE: demo1 at
  10.60 fps on the 20K** (5026 gametics in 16590 realtics; x1.66 over the
  46 MHz 6.40, x2.49 over the morning's 4.26), and **9.97 fps on the panel
  with `-gpu`** (17640 realtics: the display costs about 6 ms a frame; the
  picture right, by the user's eye). Every
  captured `-trace 35` sample (140) and `-fsum 50` frame sum (98) is identical
  to the host model; the few missing fell in a logger swap at the start. Two
  new instructions (commit 0d3332d): SYS 10h = R_DrawColumn's loop, SYS 11h =
  R_DrawSpan's, in the shared `Kronos.mkas` (16 + 21 microcode lines, about
  24 and 27 cycles a pixel against ~87 and ~120 for the pcc loops). They pop
  the address of a parameter block (`asm(" lw k_dcblk"); asm(" sys 16")`;
  the blocks live in a new module, k_draw.c, so r_draw's exported variables
  keep their offsets). The VM has the same sub-ops (FC 10h/11h,
  bounds-checked) and pcc's assembler knows `sys n`. Order of proof: GHDL
  (`onechipbook_kronos/sim/dcol`, 11 cases against the VM's semantics, ALL
  PASS; the old ROM fails), then the VM (demo1: 100/100 frame sums and
  143/143 trace samples identical, and with `-cdraw` = the C loops), then the
  20K boot sim, then the board. The bitstream (`kronos20k_dcol.fs`, the
  46 MHz default + the new ROM) is in the 20K's SRAM only, NOT flashed: the
  flash still holds the plain 46 MHz image, which traps on SYS 10h, so DOOM
  from this build needs `-cdraw` there. New option `-fsum N`: an FNV-1a sum
  of every N-th frame (replaces `-dump`, whose file writes kill the run in
  the VM and on the card).
- 2026-11-27 (late night) — **WHERE THE 94 ms FRAME GOES NOW.** The VM
  profile with the drawers in: 873 K instructions a frame (2,235 K before):
  R_RenderSegLoop 126 K, FixedMul 68 K, R_DrawPlanes 62 K, memset 61 K (clib's
  is a byte loop), R_DrawColumn's block setup 57 K, FixedDiv2 50 K,
  V_DrawPatch 47 K, memcpy 33 K (byte loop unless both pointers are word
  aligned), R_DrawMaskedColumn 32 K. By the GHDL cycle counts the drawers'
  pixels are ~25 ms of the frame, so GPU drawers would buy at most ~14.5 fps;
  the rest is the C code and the cache. The cache, modelled
  (`vm/int/tools/cachemodel20k.c` on a 67 M-access KRONOS_MEMTRACE trace of
  demo1; the trace's fetch tap is now absolute and SYS 10h/11h record their
  accesses): the 20K's 2048 + 2048-word direct-mapped split cache misses 9.3 %
  of data reads and 3.5 % of fetches, ~87 K SDRAM transactions per 1 M
  accesses — at an assumed ~8 cycles each, 20-25 ms of the frame; 2 ways
  (4096 data words) ~54 K, 4 ways ~41 K.
- 2026-11-27 (night) — **FixedMul AND FixedDiv IN MICROCODE: demo1 at 11.27
  fps on the 20K** (15610 realtics, from 16590: 5.6 ms less a frame), **all
  143 trace samples and all 100 frame sums identical to the host model**;
  10.83 fps on the panel with `-gpu` (16240 realtics, was 9.97).
  SYS 12h = FixedMul: the low 32 bits of floor(a * b / 2^16) from four
  alu_mul0 16 x 16 products of |a| and |b|, floored for a negative product.
  SYS 13h = FixedDiv whole: C's saturation test (C's abs: b = MININT always
  saturates, a = MININT never), the integer part from the microcode's `div`,
  16 fraction bits by shift-subtract. 81 ROM words (511 left); the SYS
  dispatch now tests 12h, 13h, 10h, 11h first. m_fixed.c's two functions
  start with `llw 5; llw 6; sys 18 (19); rtn` unless `-cdraw`, which main
  now decides once for all four instructions. Proof order as before: GHDL
  `sim/dcol/run_fixed.sh` (811 FixedMul + 600 FixedDiv cases against a
  transcription of m_fixed.c's C, ALL PASS; the previous ROM fails), the VM
  (FC 12h/13h; demo1 100/100 + 143/143 identical, with and without
  `-cdraw`), the 20K boot sim (the same console output; the timestamps
  after "Loaded OK" move by < 1 us, because the booter prints with SYS 1,
  now four tests further down), then the board. Bitstream
  `kronos20k_fixed.fs`; **FLASHED the same night** (the user's order): erase
  and write 100 % twice, but both verify read-backs died on USB (the hub
  port dropped the 20K's BL616, "disabled by hub (EMI?)", and it did not
  enumerate again until a host power cycle and a hub re-plug); the module
  then booted from its flash (Gowin's CRC-checked load) and ran SYS 10h-13h
  (DOOM without `-cdraw`), so the flash holds the new image.
- 2026-11-27 (night) — **WORD-AT-A-TIME memset AND memcpy: demo1 at 11.80
  fps on the 20K** (14910 realtics, from 15610), all 143 trace samples and
  100 frame sums identical to the host. clib's memset is a byte loop (~4,700
  bytes a frame: visplane tops, cachedheight) and its memcpy moves words only
  when both pointers are aligned (the status bar's V_CopyRect rows are not).
  k_memset/k_memcpy (k_draw.c, renamed in by k_mem.h in r_plane, r_segs,
  r_data, v_video; clib untouched): a fill = one pattern word carried by a
  MOVE from w to w + 1 (MOVE copies upwards a word at a time, each read after
  the previous write, in the microcode and the VM); a copy = head bytes, MOVE,
  tail. VM: memset 61 K -> 3 K, memcpy 33 K -> 10 K instructions a frame; a
  frame is ~687 K instructions. prof.py `-p MODULE.PROC` lists one
  procedure's counts by PC (its entry count = its calls).
- 2026-11-28 — **THE STATUS BAR REDRAWS ONLY WHAT CHANGED: demo1 at 12.29
  fps on the 20K** (14315 realtics, from 14910), all 143 trace samples and
  100 frame sums identical to the host model (which still redraws it all).
  linuxdoom's STlib_updateNum erased and redrew every number every frame
  (its icons were already drawn only on change); now a number is drawn when
  its value changed or on refresh, and one that is off forgets its value.
  ~48 K instructions a frame less (a frame is now ~638 K). Today's line:
  4.26 -> 6.40 (46 MHz) -> 10.60 (pixel loops) -> 11.27 (FixedMul/FixedDiv)
  -> 11.80 (memset/memcpy) -> 12.29 fps.
- 2026-11-28 — **THE COLUMN'S ARGUMENTS ON THE E-STACK: demo1 at 12.44 fps**
  (14140 realtics, from 14315), all 143 trace samples and 100 frame sums
  identical to the host. SYS 14h = SYS 10h's loop with {dest, n, frac, step,
  source, colormap, stride} popped from the E-stack (stride on top) instead
  of read from a block that R_DrawColumn filled field by field; its fast path
  is 20 asm lines pushing them straight from DOOM's globals (pcc's own
  sequences for dest and frac): 50 instructions a call instead of 76, 765
  calls a frame. Same proof order (sim/dcol 15 cases incl. 4 through 14h,
  ALL PASS, previous ROM fails; VM 100/100 + 143/143; boot sim output
  identical). Bitstream `kronos20k_c14.fs`; **flashed 2026-11-28** (verified
  read-back), and demo1 from the flash ran at 12.50 fps, identical.
- 2026-11-28 — **THE WALL LOOP: demo1 at 13.81 fps** (12740 realtics, from
  14070), all 143 trace samples and 100 frame sums identical to the host.
  R_RenderSegLoop (r_segs.c) did its column's work through five calls:
  FixedMul, FixedRecip32 (two divisions), R_GetColumn, W_CachePatchNum (with
  Z_ChangeTag) and R_DrawColumn -- ~340 instructions a column, 717 columns a
  frame. Now: ceilingclip[x] / floorclip[x] read once a column, the planes'
  and the tiers' tables fetched once a call, the reciprocal inline with one
  division (r = MAXINT - q * b), R_GetColumn inline for patches and for
  composites that exist, the patch remembered per tier (W_CachePatchNum
  again only for another lump or when lumpcache lost the block: the skipped
  calls would have re-set PU_CACHE and returned the same block), and on the
  Kronos FixedMul = SYS 12h in place and the column straight to SYS 14h (the
  clip arrays keep yl..yh in the view, so R_DrawColumn's range check has
  nothing to catch here). W_CachePatchNum 269 -> 47 calls a frame,
  R_GetColumn 529 -> 16, a frame 639 K -> 582 K instructions. Proof: the
  host model built from the same C (frame sums + trace identical), the VM
  with and without `-cdraw` (both identical), the card. On the way: the
  cross assembler's pass 2 and clink walked code by opcode-length tables
  that lacked SYS (and QUOT, LPA/LPW/SPW, PCOP): `sys 18` read as LIW and
  the next external reference was decoded from the wrong bytes (segfaults);
  fixed in 4613738, every other module rebuilt byte-identical. And the host
  model had not built since the memset change (k_draw's asm; now Kronos
  only). Line: 4.26 -> 6.40 -> 10.60 -> 11.27 -> 11.80 -> 12.29 -> 12.44 ->
  13.81 fps.
- 2026-11-28 — **THE PLANE SETUP: demo1 at 15.09 fps** (11655 realtics, from
  12740), all 143 trace samples and 100 frame sums identical to the host.
  R_DrawPlanes called R_MakeSpans for every column of every visplane (1178
  calls a frame) with top/bottom of this column and the one before; only
  ~250 columns differ from their neighbour, and for an equal one R_MakeSpans
  does nothing. Now the previous column's values are carried in locals and
  R_MakeSpans is called only on a change (about 30 instructions a column,
  was ~76). R_MapPlane (142 spans a frame) on the Kronos: FixedMul as SYS
  12h in place and SYS 11h's block filled there instead of calling R_DrawSpan
  (whose range check R_MapPlane's own, stricter one implies). A frame 582 K
  -> 528 K instructions. Proof as for the wall loop: the host model from the
  same C, the VM with and without `-cdraw`, the card.
- 2026-11-28 — **DOOM PLAYS: the game clock and the input.** I_GetTime is the
  OS's millisecond clock (Time.sys_time, the 50 Hz tick) and I_StartTic reads
  the task's keyboard (Keyboard) and pointing device (CPD = busmouse, fed by
  kterm with the host's USB mouse) -- the three system modules called
  straight from C through link stubs (vm/doom/kstub/: the procedures in the
  .d's order, pcc's `modula` protocol, clink's -1 import key; the stubs go
  in as a library, so none becomes a .cod). A terminal gives characters:
  each is a key press, the release is made up when they stop (570 ms before
  a first repeat, 170 ms after the last); the mouse's moves are summed per
  tic and a short click lasts a tic. Proven on the card from its serial
  console with keys sent from the PC: 35 tics a second, "up" held walks,
  "right" held turns, `x` fires, F10 `y` quits and saves `doomrc`. Found on
  the way: every menu prompt with a response called garbage --
  M_StartMessage took its routine as a `void *`, and a procedure value made a
  byte pointer goes x4 and back /4, losing its top bits (the quit's `y` gave
  an E-stack trap on the card, a hang in the VM); and clink crashed on a
  second library (dbbc46b). demo1 by the new clock: 15.03 fps (the timedemo's
  wipe keeps the whole-second clock's steps, so every frame still equals the
  host model's). Next: play it at the OneChipBook through kterm with `-gpu`.
- 2026-11-28 — **THE SPRITES: demo1 at 15.33 fps** (11474 realtics, from
  11704), all 143 trace samples and 100 frame sums identical to the host.
  R_DrawMaskedColumn's Kronos path (no `-cdraw`, colfunc = R_DrawColumn)
  reads the column's two clip values once and sends each post straight to
  SYS 14h (R_DrawColumn's calls 252 -> 16 a frame); R_DrawSprite fills its
  clip arrays with two MOVEs instead of a loop and resolves them by
  pointer; R_DrawVisSprite and the fuzz loop keep their invariants in
  locals (the fuzz loop also lost a dead step). A frame 524 K -> 513 K
  instructions. The card stopped once on the way (11:53, inside demo1's
  start, before any sprite code ran): both its terminals silent, bus
  packets refused, an SRAM reload no cure -- the USB-serial bridge's known
  death; a OneChipBook power cycle revived it, and the same binaries then
  ran clean.
- 2026-11-28 — **THE SHADOW IN MICROCODE: SYS 15h** (R_DrawFuzzColumn's
  loop: dest, n, colormap 6, fuzzoffset, fuzzpos, the table size and the
  stride on the E-stack, the new fuzzpos pushed back). sim/dcol: 20 cases,
  ALL PASS (5 fuzz: n = 0/1, the wrap, DOOM's stride), the previous ROM
  FAILS; boot sim output = c14's; VM 100/100 + 143/143 with and without
  `-cdraw`; a frame 513 K -> 495 K instructions. Bitstream `kronos20k_fz.fs`,
  **flashed 2026-11-28 14:05** (verified read-back; demo1 from the flash
  15.41 fps, identical). On the card: 143/143 + 100/100 identical,
  **15.35 fps** -- no gain beyond noise (15.33): the loop is bound by its
  memory accesses (three framebuffer rows 320 bytes apart and the colormap
  a pixel, mostly misses with one-word lines), which the microcode makes
  too. Found on the way: load20k.sh killed the card's USB-serial console
  twice (the card ran on); the push and the run then went over the bus --
  the host console into kterm into the card's tty1 (pushcod's steps
  without its ^C reset).
- 2026-11-28 — **THE WALL COLUMN'S SETUP IN MICROCODE: SYS 16h, demo1 at 15.74
  fps** (11175 realtics, from 11412), all 143 trace samples and 100 frame
  sums identical to the host. R_RenderSegLoop's texture column, light and
  reciprocal (66 instructions and a division for each of ~540 textured
  columns a frame) are one instruction: it pops rw_distance, the angle sum,
  finetangent, rw_scale, walllights and rw_offset, calls fmul and div, and
  pushes texturecolumn, the colormap and iscale -- the C's arithmetic exactly
  (the logical >> 19, the arithmetic >> 16 and >> 12, the unsigned clamp at
  47, the signed compare of the reciprocal's correction; 41h on 0 as QUOT).
  sim/dcol/run_wcol.sh: 124 cases (DOOM's ranges, the clamp's edges,
  negatives, anything), 372 results, ALL PASS; the previous ROM 0 of 372;
  the column/span/fuzz and FixedMul/FixedDiv benches still pass; boot sim
  output = the fz run's. VM identical with and without `-cdraw`; a frame
  495 K -> 468 K instructions (the wall loop 146 K -> 119 K). Bitstream
  `kronos20k_wc.fs`, **flashed 2026-11-28 14:54** (verified read-back; demo1
  from the flash 15.65 fps, identical).
- 2026-11-28 — **THE PLANE SCAN IN MICROCODE: SYS 17h, demo1 at 15.84 fps**
  (11105 realtics), all 143 trace samples and 100 frame sums identical to
  the host. R_DrawPlanes' column loop (~30 instructions for each of ~1180
  columns a frame, to find the ~250 where a visplane's top or bottom
  changes) is one instruction that returns the next differing column (~22
  cycles a column); R_MakeSpans is called where it was. sim/dcol/
  run_pscan.sh: 263 cases (DOOM's walk over run-built arrays at unaligned
  addresses, a top-only/bottom-only change, x > stop, the end), ALL PASS;
  the previous ROM 0 of 263; the other three benches pass; boot sim = the
  wc run's. VM identical with and without `-cdraw`; a frame 468 K -> 441 K
  instructions (R_DrawPlanes 40.6 K -> 13.5 K) -- but only ~1 % faster on
  the card: a frame is now ~2.9 M cycles, of which the instructions are
  ~1.3 M and the drawers' pixels (each column pixel a cache miss: one-word
  lines, a byte a word, 320 bytes apart) most of the rest. (A GUESS, and
  wrong about the misses: measured in the next entry, the SDRAM is 16 %.) Bitstream
  `kronos20k_ps.fs`, **flashed 2026-11-28 20:12** (verified read-back;
  demo1 from the flash 15.65 fps = 11239 realtics, identical; the SYS 16h
  image from the flash gave 11240, so the gain is inside the run-to-run
  spread, which is itself the direct-mapped cache's layout lottery).
- 2026-11-28 — **THE MEMORY PATH MEASURED ON SILICON: the SDRAM is 16 % of a
  DOOM frame, not most of it.** New: the 20K's memory-path counters
  (`src/perf_ctr.vhdl`, I/O words 050h-057h: cycles, CPU SDRAM reads, writes,
  busy clocks, row misses, idle, accesses; `sim/run_perf_checks.sh` with a
  negative control; boot sim = the ps run's) and DOOM's `-perf N` (the counters
  every N frames, the printing not counted). demo1 on the card (SRAM image
  `kronos20k_pf.fs`, 15.83 fps, trace and frames identical), 5000 frames: a
  frame is **2.91 M cycles**; the CPU waits for the SDRAM **478 K (16.4 %,
  steady 15.6-17.2 % over the demo)**; 55.9 K reads + 24.4 K writes a frame at
  **5.95 cycles** each; **74 % of them find their row closed** (a dirty victim
  and its refill share the low 11 address bits, so the bank -- bits 9..8 --
  and never the row); idle 0. The cache model on a fresh VM trace
  (`vm/int/tools/cachemodel20k_v2.c`: lines, ways, round-robin, the open-row
  SDRAM; 109.5 frames ~1990-2100) predicts 77 % and 5.86 -- calibrated. The
  rest of the frame: 43.7 K pixels (75 % column pixels, the stride-80-word
  walk) at ~17 cycles in the microcode loops (16 lines, 7 of them byte
  handling; a store stalls one cycle) = ~0.74 M; 424 K instructions (VM
  opcode histogram, frames 1000-2000) at ~3.8 cycles = ~1.6 M. What the
  model gives the memory side, of the frame: close every row after its
  access (auto-precharge) -2.3 %, or XOR the bank with row bits -1.5 %; data
  cache 2 ways x 2048 (round-robin, as the OneChipBook's) -3.3 %; 2 ways x
  1024 two-word lines with a burst fill -7 % (no burst: -4 %); 2-way
  instruction cache -1 %. One-cycle stores ~-3.6 %. Byte reads/writes as
  memory micro-ops (the drawers' loop 17 -> ~10 cycles) ~-10 % -- the largest
  single lever found, a CPU datapath change.
- 2026-11-28 — **THE SDRAM CONTROLLER CLOSES ITS ROWS: demo1 16.17 fps**
  (10876 realtics, was 15.83), trace and frames identical. `sdram20k`'s
  CPU/disk port now auto-precharges every access (READ/WRITE with A10), and
  the bank is word bits 9..8 ^ 11..10 ^ 13..12 in all three ports (a
  bijection per row: no word moves for any user), so a dirty victim and its
  refill -- which share bits 10..0 -- land in different banks three times in
  four. Per-bank guards hold every ACTIVE and REFRESH until an
  auto-precharge has started (READ + 1 clock, WRITE + 1 clock + 8 ns -- the
  write recovery many SDR parts specify for it; never before tRAS) and tRP
  has passed. The line and write ports keep open rows. The strict model now
  understands auto-precharge (in nanoseconds, no reliance on tRAS lockout);
  the testbench drives the write port (byte masks, pauses, runs across
  blocks, read back through wb) and runs at both clocks;
  `sim/run_sdram_checks.sh` 11/11 with two new negative controls (the guard
  a cycle short, no write recovery). Found on the way: the "capture one cycle
  early" control of both SDRAM scripts had not elaborated since the line
  port (rp(-1)) -- it "failed" for the wrong reason; fixed. Counters: SDRAM
  busy 478 K -> 417 K a frame (14.6 %), 5.95 -> 5.22 cycles a transaction
  (the model said 5.14); dhrystone unchanged (34.7 K). SRAM image
  `kronos20k_ap.fs`, not flashed. Next: the data cache's second way.
- 2026-11-28 — **THE DATA CACHE HAS TWO WAYS: demo1 16.56 fps** (10621
  realtics, was 16.17), trace and frames identical; per frame 47.2 K SDRAM
  reads + 19.8 K writes (was 55.6 + 24.2), the SDRAM 12.6 % of the frame (was
  14.6), dhrystone unchanged. `src/mk_datacache_split.py` DWAYS=2 (now the
  default of build.sh and the boot sim; DWAYS=1 = the old direct-mapped data
  side, its output byte-identical to before): a second 2048-word data way,
  one tag and one data RAM per way, an invalid way first else one global
  round-robin bit (the OneChipBook's choices); the state machine is the
  direct-mapped one -- in CACHE the "selected way" is the hit way or the
  victim, latched for FLUSH and READ; the instruction refill's look into the
  data cache checks both ways. **WAY PREDICTION was needed for timing**: the
  first 2-way build failed at 39.2 MHz, because the CPU uses a loaded word in
  the same cycle (a jump target into the PC and fetch adders) and the way
  select put the tag compare in front of it (+8 ns). Now an MRU bit a set
  (its own block RAM) picks the read data's way; "ready" = a hit in the
  predicted way; a load that hit the other way gets one more CACHE cycle with
  the way that hit taken from a register (ovr) and its tag write suppressed.
  46.81 MHz (1 % margin), BSRAM 41/46. Tests: the directed test with its 9
  eviction checks gated on WAYS; NEW sim/tb_datacache_rand.vhdl (random
  loads/stores/I-O on port 0 while port 1 fetches, 6 tags x 4 sets, random
  memory latency, every load and fetch against a shadow, the final memory
  compared word by word) on both geometries and on BOTH RAM models --
  Cyclone-faithful and sim/BlockRam_gowin_sim.vhdl, where a same-port read
  during a write HOLDS the old output, as the board's BSRAM does: there and
  only there the prediction without ovr mispredicts for ever (caught); 9
  negative controls (wrong way written, flush/dirty from way 0, the refill
  looking in way 0, hit data from way 0, way-1 hits unseen, the mispredicted
  cycle's tag write, no correction, ovr ignored); a run that dies on an
  assertion now counts as failed. Boot sims on both RAM models: console text
  identical. Image `kronos20k_2wp.fs`, **flashed 2026-11-28 23:20**
  (verified read-back; demo1 from the flash 16.58 fps, identical). The day's
  memory path: 15.83 -> 16.17 -> 16.56 fps (+4.6 %).
- 2026-11-28 — **byte micro-ops assessed, not built.** A byte READ op is
  impossible at 46 MHz: the critical path is now the way-predicted read data
  -> z_bus (bits 6 and 7) -> the next access's address, at 0.24 ns slack, and
  a byte select sits on exactly those bits. A byte WRITE op is feasible but
  saves 2 of a pixel's 17 cycles (~3 %; C code's LXB/SXB are 5.6 K/2.3 K a
  frame) and crosses machines (the microcode ROM, DataStorage and the dcol
  benches are the OneChipBook's too). The cache-local alternative: one-cycle
  stores through the data arrays' idle second port (~108 K stores a frame,
  ~-3.9 %).
- 2026-11-29 — **ONE-CYCLE STORES: demo1 17.05 fps** (10316 realtics, was
  16.56), trace and frames identical; **dhrystone 34.7 K -> 39.2 K (+13 %)**.
  `mk_datacache_split.py` FASTST=1 (now the default with DWAYS=2): a store that
  hits the PREDICTED way, cacheable and not snooped (the snoop compare beside
  the hit compare) is ready in CACHE like a load; every other store keeps the
  stalled path. The data arrays' PORT 0 NOW ONLY READS and PORT 1 TAKES EVERY
  DATA-SIDE WRITE (all are at a0_bus1): port 1 follows a0_bus1 whenever the
  data side is not IDLE, and the instruction refill's look into the data
  cache (dsnoop, also on port 1) counts only when port 1 read a1_bus1 last
  cycle and it has not moved (ds_ok) -- an instruction miss waits a cycle or
  two. A same-cycle load of a just-stored word gets it through the RAM
  wrapper's mixed-port forwarding. **The first build wrote the fast stores
  through port 1 and the rest through port 0 -- two writers a RAM: it passed
  every simulation (both RAM models) and DID NOT BOOT on the board**; the
  same build without the fast completion booted, so the port-1 address and
  the dsnoop gating were fine and the true-dual-port write template was the
  suspect (it also took 3 more BSRAMs); one writer a RAM boots, BSRAM back to
  41. Tests: the random test now issues BURSTS of back-to-back ops as the CPU
  does (the next request in the cycle the previous completes -- the one-at-a-
  time procedure never did); 26 cache checks with 7 new negative controls.
  Timing 46.300 MHz -- 0.007 ns of slack on the way-prediction path (place
  and route moved it): no headroom left at this clock. Image
  `kronos20k_f1w.fs`, **flashed 2026-11-29 00:35** (verified; demo1 from the
  flash 17.23 fps, identical). The long boot sims of the two-writer build
  that did not boot (1.5 s, both RAM models) print what the reference prints
  -- its failure is not a logic error the simulation can show.
- 2026-11-29 — **TIMING HEADROOM: Fmax 46.3 -> 52.1 MHz (2.4 ns of slack at
  46.29)**, demo1 unchanged on silicon (17.20 fps, identical). Three steps:
  (1) the read data takes the MRU bit alone -- the cycle after a misprediction
  reads do0_rg_data, latched in the mispredicted cycle from the way that hit
  (the ovr mux was a LUT level in front of every read-data path); (2) **NOTLB:
  the cache without its TLB**, which this OS never turns on (rg_base stays 0):
  the TLB RAM's address was the fetch-address adder's bits 20..12, and
  synthesis had broken the adder's carry chain there into ~10 ns of LUTs on the
  jump-target path (a loaded word -> PC -> f + pc/4 -> a1_bus1), with the TLB
  outputs in front of the tag compares; (3) place_option 1, route_option 2 in
  kronos20k.tcl (alone: 46.3 -> 47.6). NOTLB=1 is the default of build.sh and
  the boot sim (NOTLB=0 = the TLB back). 31 cache checks (3 for NOTLB, 2 new
  controls for the read data); boot sims on both RAM models = the reference.
  Image `kronos20k_nt.fs`, **flashed 2026-11-29 02:00** (verified; demo1
  from the flash 17.23 fps, identical).
- 2026-11-29 — **THE CLOCK: 46.29 -> 50.14 MHz (27 x 13 / 7): demo1 18.33
  fps** (9599 realtics, was 17.23 from the flash), trace and frames
  identical; **dhrystone 39.3 K -> 42.6 K**. The SDRAM read capture as at 46
  (CAP_ADJ 1); the device clock's phase SWEPT ON SILICON at 50 MHz in 45-degree
  steps (boot, dhrystone, ~100 s of demo1 against the host): 0, 45, 90 do not
  boot, 135-315 all pass -> **225 degrees ("1010"), the middle of the
  window** (at 46 MHz every phase had booted). The first 50 MHz image gained
  only 5.5 %: sdram20k's auto-precharge rule ("no reliance on tRAS lockout")
  made every access wait a second clock after ACTIVE at 50 MHz, while only a
  READ needs it (its precharge starts one clock after it; a WRITE's one clock
  + 8 ns after it): C_COLW gives writes back the one clock -- 6.23 -> 5.93
  cycles a transaction (the strict model checks it in ns; a new negative
  control, the controller told tRAS 30 ns at 50 MHz, is caught). Timing 52.14
  MHz at the 50.14 constraint (4 %). build.sh CLK_MHZ=46 / 30 / 27 build the
  older clocks; the boot sim CLK=46 / 30. SRAM image `kronos20k_c50.fs`,
  **flashed 2026-11-29 09:37** (verified; demo1 from the flash 18.35 fps,
  identical).
- 2026-11-29 — **THE BYTE STORE: demo1 18.35 -> 19.07 fps** (9223 realtics),
  trace and frames identical; 2.72 -> 2.62 M cycles a frame (-104 K: the
  drawers' read-merge-write of every pixel's word is gone). A new memory
  micro-op on the 20K's core: **mem_wbyte** (z register code 30, free in the 5.0
  core) writes y's low byte into byte <the ALU's latched add_xb index> of the
  word at x + offset. The 20K forks of KronosALU (its byte index out), Kronos
  (code 30 a memory op: the ALU field is the offset, not an operation) and a new
  **20K fork of DataStorage** (the decode); the cache (BYTEST=1 in
  mk_datacache_split.py, the build default) keeps each way's data in FOUR BYTE
  LANES (2048 x 8, one BSRAM each, the same count): a hit writes its lane alone
  -- fast or slow as a word store; a miss reads its word first (FLUSH a dirty
  victim, READ) and the fill merges the byte in, dirty; not cacheable or
  snooped = read, merge, write memory (a snooped hit writes its line's word,
  merged). The cache says so (**bw_ok**), and the 20K's core turns it into
  **flag code 7** (flag_nobw in Kronos.mkas: NOT bw_ok there, '1' -- "others" --
  in the 5.0 core). The ROM stays SHARED with the OneChipBook: SYS 10h / 14h
  (column) and 11h (span) test flag_nobw once a call and run new loops on the
  20K (column 16 -> 14 lines a pixel, span 21 -> 18), the old read-merge-write
  loops on every other core. Checks: run_cache_checks.sh +13 (the random test
  with half its stores byte stores, both RAM models, a cache without byte stores
  under it, 8 mutations caught; a 9th, the snooped read-merge-write's READ
  allocating, is EQUIVALENT -- its fill merges too -- and is recorded as not a
  control); **onechipbook_kronos/sim/dcol/run_dcol.sh CORE=20k** runs the drawer
  bench on the 20K core (the 20K forks, its cache, the Gowin RAM model): ALL
  PASS, column 20.5 -> 18.5 and span 25.2 -> 22.2 cycles a pixel against
  BYTEST=0 (which takes the old loops and passes too), the whole-word mutation
  FAILS; the OneChipBook core passes through the new dispatch; the timing marks
  go to an uncached alias (the 20K's write-back cache kept them). The 20K boot
  sim now builds the 20K's own core (sed-made sim copies of the forks): every
  console line at the same picosecond as before, both RAM models. Timing
  50.239 MHz at 50.143 (0.2 %: the path is the old one -- MRU RAM -> z_bus ->
  the S check -> stall -> PC -- placed 2.7 ns longer). build.sh CACHE=unified
  now refuses (its cache has no byte ports). SRAM image `kronos20k_bs.fs`, not
  flashed.
- 2026-11-29 — **THE S CHECK FROM REGISTERS: Fmax 50.24 -> 60.59 MHz (3.44 ns
  of slack at 50.14, was 0.04)**. Every build since the 2-way cache had the same
  critical path: the cache's read data (MRU RAM -> way mux -> d0_out -> z_bus)
  into the S > H compare (trap 40h), then ready -> stall -> PC and decoder. The
  20K's DataStorage now compares z_alu (the ALU's registered result; z_bus is it
  whenever mem_dat = '0') or, for an S LOADED from memory, d0_hold (the cache's
  do0_rg_data, a new port) a cycle later: the first cycle of an S load always
  stalls (s_hold), the second checks the latched word -- the same stall then
  trap, one cycle later. The microcode loads S from memory in one line only
  (restore_regs: every process switch), so it costs a cycle a TRANSFER /
  interrupt. New bench **onechipbook_kronos/sim/dcol/run_strap.sh**: four
  processes -- an S loaded AT its limit, one loaded over it (from a cache HIT),
  an ALU-sourced S over it (ENTR) -- through trap vector 3Fh, on the
  OneChipBook's core, the 20K's core as committed and the new one: marks in
  order, both traps recorded, the low 4096 words identical on all three (a
  snapshot copied through the cache to an uncached alias: a flush by eviction
  left the OneChipBook's dirty lines behind -- its one global round-robin bit);
  NEG=1: three mutations caught. Drawer bench, cache checks (44), boot sims on
  both RAM models pass. The worst paths are now ~3.5 ns: the cache's adr_o into
  the SDRAM controller's write data, a loaded word through the bypass into the
  ALU, the tag compare into dat_o. On silicon (50.14 MHz, as before): demo1
  19.07 fps (9224 realtics; 667 cycles a frame more = its process switches),
  trace and frames identical, dhrystone 42.7-43.1 K. SRAM image
  `kronos20k_sc.fs`, **flashed 2026-11-29 11:33** (verified; demo1 from the
  flash 19.09 fps, identical). The headroom is for a clock step (54.0 or
  57.9 MHz from 27 MHz), which needs the SDRAM phase swept again.
- 2026-11-29 — **THE CLOCK, SECOND STEP: 50.14 -> 51.0 MHz (27 x 17 / 9):
  demo1 19.42 fps** (9060 realtics, was 19.09 from the flash), trace and frames
  identical, dhrystone 43.1 K; Fmax 57.0 at the 51.0 constraint (12 %). **A
  95-minute soak passed**: 13 cycles of demo1 + 2 minutes idle, 19.22-19.49
  fps, 143/143 + 100/100 identical every time, the card answering after every
  idle gap. **Nothing faster works**: 57.86 MHz (27 x 15 / 7; every SDRAM phase
  0-315 degrees; the SD card's init divider now max(64, ceil(CLK_HZ/800 kHz)),
  a build with 74 failed the same way) and 54.0 MHz (27 x 14 / 7; timing 3.1 %
  -- the working 50.14 had 4 %) boot, then **the whole card stops at a random
  moment, 5 s to 6.5 min after boot, busy or idle** -- not the bus: a boot hook
  (`kbsnap`: the node's registers and kbusd's counters every 5 s, appended to
  the card's disk and read back from a working boot) shows a healthy node in
  its last snapshot and then nothing; a 4 MB pattern + MOVE memory test
  (`memtest`, proven by an injected bit) ran 62 passes / 130 M words at 54
  without an error before a death, another died in its first pass -> a hang in
  the control path, not data errors. GHDL boots 54 and 57.86 like 50.14 and the
  strict SDRAM model passes at both: whatever fails is not in the
  simulation's reach (an unconstrained path? the SiP SDRAM's real timing?).
  Nothing between 51.0 and 54.0 can be made from 27 MHz (the rPLL's phase
  detector, 27 / (IDIV+1), must stay >= 3 MHz). **Found on the way: the host's
  kbi0 ring has no reader** -- messages on a channel kbusd does not serve
  itself pile up there and, at 8, the host's node refuses EVERYTHING, the
  console included (every card looked dead, even at 50.14, until
  `/usr1/c2/kbdtest rx` drained it); `kbpeek` (host) logs and drains kbi0, and
  caught the sender: **all-zero headers (source 0, channel 0, length 0), ~1 a
  second, while DOOM's W_Init failed** with its C library's `free: pointer
  outside the arena` -- a raw 0 written to the card node's TXHDR, i.e. DOOM
  writing through a wild pointer into the I/O page. That W_Init failure hit the
  FIRST demo1 after a fresh boot twice at 51 MHz today (the soak's 13 on one
  boot all passed); cause open. Tools in vm/vhdl/kbus/kronos: kbsnap, pcat (a
  paced cat: a plain cat over kterm loses most of a long file), memtest
  (`once=FLAG`: a boot hook armed for one boot), kbpeek. build.sh's clock
  variants are a table (27/30/46/50/506/51/54/58, patterns matching any value);
  the boot sim takes CLK=50/54/58 (51: console text identical, Loaded OK 1.6 %
  sooner, both RAM models); run_sdram_checks 17/17 (+51, 54, 57.86 and a tRCD
  NEG). Image `kronos20k_c51.fs` = the soaked SRAM image bit for bit (only the
  header's time differs). **Flash: written twice (erase + write 100 %), the
  read-back verify failed both times on USB errors of the module's bridge**
  (its UART had already died); **proven by a cold start** (host power cycle,
  the module's USB replugged -- which also revived its serial console):
  dhrystone 43.1-43.9 K, demo1 from the flash 19.41 fps (9064 realtics),
  143/143 + 100/100 identical, and that first demo1 after the boot passed.

- 2026-12-01 — **DOOM HAS SOUND** (`i_sound.c` on the 20K's 8-voice mixer,
  GPU.md 8 step 2e (3); vm/doom/README.md): a voice points at the DMX lump in
  memory, DOOM's pitch and stereo separation map to its step and volumes,
  lumps stay resident only while playing. demo1 with sound: `-trace 35`
  identical to the host on all 143 samples, 9,245 / 9,266 realtics against
  9,161 with `-nosound` (~1 %). `I_GetSfxLumpNum` follows `sfx->link` (the
  chaingun's first shot would have been an I_Error). The first build trapped:
  helpers placed before the I_ entry points renumbered them for the card's
  old modules (the README's closing note). Music: open.
- 2026-12-04 — **DOOM HAS MUSIC** (`i_sound.c` on the card's FM synthesizer,
  direction 4 / GPU.md 8): the MUS sequencer and Chocolate Doom's DMX OPL
  voice logic, the GENMIDI patches loaded as they are, register writes queued
  ~0.2 s ahead in the card's timed queue (`I_MusicPoll` from `I_GetTime`);
  music x4 louder than the first cut (the user: too quiet beside the effects;
  `-fmvol N`), `-nomusic`. demo1 with music 7,922-7,974 realtics against
  7,672 without (~3.5 %), 13 x 50/50 frame sums = the host; in the flash.
  `vm/doom/fmtest/run.sh SONG` renders a song to WAV on the PC.
- 2026-12-04 — **The games after DOOM listed** (the block "After DOOM — the
  next 80s-90s games" above): Heretic/Hexen first, then Wolf3D, NetHack in
  parallel, Star Control II or Quake as the next flagship. Not started.

---

## Direction 7 — Physical layout of the Nanos on the breadboard; the case windows

**Goal.** A carrier that holds the 20K in the internal expansion bay (the 9K
no longer: two modules do not fit, user 2026-10-26), mates with the internal
50-pin socket, is powered from the slot, and
puts the right connectors in the case openings.

**Where we are (2026-12-05).** **The 20K sits in the bay on the hand-wired
perfboard carrier**: soldered onto a carrier in the internal slot, HDMI
connector removed (~9 mm height), slot +5 V through PTC → 1N5822 → the 20K's
5 V pad with 100 µF, the 15 bus wires (BUS.md §5b) plus the video return
path and the console wire (GPU.md 10, CARRIER-WIRING.md), walked 28/28 on
2026-11-22. The KiCad PCB `hw/carrier20k/` could not be ordered (user,
2026-11-22) and stays the reference design. The carrier's audio RC network
(contact 49) is no longer needed: the sound travels in the video's HS pulse
to the host's DACs (2026-12-01). The 20K's USB-C stays the only way to load
it (the BL616 debugger misbehaves on slot power — replug it with the host
on; see the handling rules at the top). The 9K is not mounted; the 47 Ω
series resistors are deferred until a second card shares the bus. Open: a
case window for the USB-C, the 25K's external-slot carrier, the +5 V budget
for two cards.

**Open questions.**
1. ~~Internal socket~~ — mated by the carrier (2026-10-24).
2. ~~Where the 9K goes beside the 20K's carrier~~ — nowhere: no room for two
   modules (user 2026-10-26), audio moved onto the 20K. Still open: whether
   the 20K's USB-C needs a case window (it is the only way to load it until
   the host can reconfigure cards — direction 5 q. 3).
3. ~~Second perfboard versus a proper carrier PCB~~ — a PCB, designed
   2026-10-26 (`hw/carrier20k/`); the user cannot fit 13 more wires on the
   perfboard. Still open for the external slot: an MSX-edge base for the 25K.
4. ~~Power jumper~~ — the 1N5822 on the slot side isolates slot 5 V from
   USB VBUS (built 2026-10-24); the host's +5 V budget for two cards is
   still unmeasured.

**First steps.** (1) ~~The paper check of the carrier PCB and the order~~ —
obsolete: the PCB cannot be ordered (2026-11-22). (2) ~~Assemble~~ — DONE by
hand on the perfboard 2026-11-22 (the walk 28/28, the video probe pair); the
audio network is not needed. (3) The 25K's external-slot carrier (MSX
edge).

**Files/Memories.** `ONECHIPBOOK_PINOUT.md`; `tang9k-card-design` (§11
physical interconnect, connector reuse), `fpga-hardware-inventory`.

**Status log.**
- 2026-09-14 — Direction opened. Photos reviewed.
- 2026-10-24 — The 20K soldered onto the internal-slot carrier (user), HDMI
  removed; power chain and 15 wires per BUS.md §5b, proven (direction 2).
- 2026-10-26 — The 9K leaves the bay (user: no room). What the carrier still
  needs is the video bundle + CON_TX (12 wires, GPU.md 10) and the audio RC
  network to contact 49 — 13 wires to the slot in all.
- 2026-10-26 (later) — **The carrier becomes a PCB** (user: 13 more wires will
  not fit beside the 15). `hw/carrier20k/`: outline from the Technical
  Reference p.12 (`~/Documents/OneChipBOOK-12_Technical_Reference_Rev1.01_EN.pdf`),
  header rows 1.92/4.46 mm from the edge (even row outer, pin 1 inner, as the
  perfboard), 2.7 mm holes, the 20K (Sipeed drawing v3921) with its USB-C
  into the notch/window, VD0-7 moved to the module's header pins 15-20, 25,
  79 (the HDMI pads are unreachable from a PCB). Generated by scripts
  (schematic + board from `design.py`, own grid router with rip-up), ERC 0,
  DRC 0 errors, nets identical; Gerbers, 1:1 PDFs, BOM in `out/`. The probe
  bitstream rebuilt on the new pins (GHDL ALL PASS). Next: the paper check,
  then order.
- 2026-11-22 — **The PCB cannot be ordered (user)**; the wires go in by hand
  after all, on the perfboard, with the PCB's pin plan: the hand-wiring table
  in GPU.md 10 (12 digital lines + the audio network, 20K pads 26 49 15-20 25
  79 54 55 56). The KiCad project stays as the reference design.
- 2026-11-22 (later) — **The 12 video wires are soldered (user).** The
  walking-zero pair (`kbus/boards/walk/`) now covers all 28 lines (GHDL: the
  modelled swap shows as `19 18`); both bitstreams built. To run it the host
  needs the Blaster (EPCS flash of `walk_ocb.pof`, then Kronos back) and the
  module its USB-C (`walk_20k.fs` into SRAM, report at 115200); only the
  console UART was attached, so the wires are not yet verified.
- 2026-11-22 (night) — **First walk over the video wires, on silicon**: the
  15 bus lines exact; 9 of 12 video lines exact; contacts 7 and 16 landed on
  pads 25/26 swapped — adopted into the plan (CON_TX 25, VD6 26; probe pin
  file, GPU.md 10, CARRIER-WIRING.md, the KiCad model follow); **contact 17
  (VD7 -> pad 79) reaches no IO pad** (34 pads watched): open or on a power
  pad — the user resolders, then the walk again. The host still runs the
  walk bitstream from its EPCS; Kronos goes back in afterwards
  (`kronos_onechip_kbus2_epcs4.pof`).
- 2026-11-22 (later) — **VD7 reworked (user); the walk passes 28/28**: bus
  15/15, video 12/12 (CON_TX 25, VD6 26 as adopted), one report per step,
  cycle after cycle. **The carrier's digital wiring is complete and verified
  on silicon.** Still to do on the carrier: the audio chain (CARRIER-WIRING.md
  2). Next on the host: the probe pair (direction 4 step 2b) can run before
  Kronos is flashed back, since the host must be reflashed anyway.
- 2026-11-22 (night) — The probe pair ran over this carrier: the raster is
  whole, the eye is ~3.5 ns wide at 64.8 MHz (crosstalk between the loose
  wires), clean at a 202.5-degree pixel-clock phase (direction 4's log). If
  the bundle is ever reworked: a ground wire twisted in, and re-sweep.
- 2026-11-22 (late) — The console is on the panel through this carrier after
  a cold start (direction 4, step 2c). Pin-plan correction: slot contact 21
  (pin 156) is now the bus's `GNT3#` (it had sat on contact 7, which is
  CON_TX); contact 21 is therefore no longer a spare.

---

## Direction 8 — Pipeline the 20K core (and fold instructions) — CLOSED 2026-12-05

**Goal.** The Kronos core on the Tang Nano 20K executes M-code in a 5-stage
pipeline (fetch, decode/address, D-cache, ALU, write-back) with
squash-and-refetch recovery instead of the global stall: 2.5 → 1.4–1.7
cycles per instruction at 62–75 MHz = **1.8–2.6x on dhrystone, 2.2–3.2x
with instruction folding** (≈95–140 K dhrystones), DOOM re-projected with
30 fps as the floor. The OneChipBook keeps the multi-cycle core.

**CLOSED 2026-12-05 — what it delivered, what it could not, why it stops.**
The full record is `doc/PIPELINE.md` (§1–§16); this is the verdict.
- **Delivered, in the 20K's flash** (d4f, 57.86 MHz, written 2026-12-04,
  cold start proven): **dhrystone 43.4 K → 51.4 K (+18 %)**, **DOOM
  19.68 → 24.55 fps headless (+25 %)**, 18.84 fps on the panel with the
  8-voice effects and the FM music. What carried it: the decoupled fetch
  unit (step 1), the imm8 fuse (step 2), branch commits + the side slot
  (step 3), the SDRAM burst refill, the clock 51 → 54 → 57.86 (the
  stall-cone cuts), four-word data lines + the write buffer (−6.3 %
  cycles/frame).
- **Measured empty, not built:** the CL/RTN crack (calls and returns already
  sit at the dataflow floor — half of the original budget's savings), a
  2-way I-cache (a wash), the registered hit + replay alone (no MHz),
  NOBYP (reports fast, real-limited to 54–57).
- **The clock is closed at 57.86** (PIPELINE.md §14–§16). The real Fmax of
  the flash image is 58.5–59.4. False-pathing the D-cache RAMs shows the
  ceiling: 60.42 → 64.19 reported — the RAM outputs are the wall, but the
  +4 MHz appears only with EVERY family out, and the biggest is the load
  word used in its own cycle (a bubble on every load). Gowin's draw noise
  is ±1.2 MHz per build (five-draw means differ ~1.6 MHz on an identical
  netlist), larger than any one-family cut: MRUX, the BlockRam forward
  split and the delayed miss issue (DLYISS, sim-clean) all lost.
- **Not started:** stage D (direct issue), the E-stack commit, folding
  (phase 5). The chip is 92 % full since the FM synthesizer and the
  microcode is shared with the OneChipBook and never edited, so the
  remaining levers are worth a few per cent each against real risk.
- **Reopen only on a bigger part** (the Primer 25K is on hand): there the
  load-use stage, a registered D-hit and folding fit, and the 2–3x of the
  original assessment can be tried again from PIPELINE.md's design.

**Where it stood (2026-12-01) — history; the CLOSED block above is current.** The assessment is done (the claude.ai doc
"Kronos CPU on Tang Nano 20K: pipeline and folding assessment"; its numbers
are repeated here so this section stands alone). Measured baseline: 468
M-instructions per dhrystone loop (VM opcode histogram), 2.48–2.53
cycles/instruction on silicon (dry 42.4–43.9 K at 50.14/51.0 MHz), Fmax
58.77 MHz. The two timing walls are (1) the D-cache hit/stall decision
through the 198-fan-out `stall` net into every clock enable (2.59 ns slack)
and (2) the load-use path RAM → way mux → `z_bus` (2.74 ns) — both become
stage boundaries in a pipeline, and fixing them *without* one is worth only
~1.0–1.1x, because every load (226 data reads/loop measured) pays +1 cycle
in a multi-cycle core. **Phase 0 is DONE (2026-12-01) and its gate PASSED.**
The VM class mix: word loads 150.4/loop, stores 76.4+2 string, calls 15 +
15 RTN + 12 ENTR, jumps 28.3 conditional + 4 unconditional, COPT 19.2, push
66.6, ALU/compare 65.7. On silicon (the bank-1 counters below; 8 tight
`pperf run\rdry\rpperf` brackets + demo1's 4500 frames, logs + bitstream in
`~/dev/kronos-backups/2026-12-01-dir8-phase0/`): dry stalls only **7.4% of
its cycles** (D 5.3%, I 2.2%, SDRAM busy 1.2%) → **execute = 2.42
cycles/instruction: the 2.5 CPI is microcode execute time, and the
pipeline's prize is real**; way mispredicts 0.45/loop. DOOM: 2.59 M
cycles/frame at 19.68 fps headless; **422.8 K instructions/frame on silicon
against the VM's 424 K — the counter's ground truth**; **drawers 41%** of
the frame (23% of that stalled), ordinary code 59% at **3.60
cycles/instruction**; stalls 21.6% of the frame, **86% of stall time on the
I-side (≈19% of the frame)**, D 14%, mispredicts 6.4 K/frame — the
instruction fetch path is the biggest non-pipeline lever the counters
expose. **(Corrected 2026-12-03, 54dc78d: bank 1's "I" counter was D-cache
misses + fetch waits together; split, DOOM's stall pool is 15.6 % D-cache
waits, 2.3 % fetch — the lever was the data cache. Phase 2's log below.)**

**The plan: six phases, a gate each** (as planned 2026-12-01; phases 0-2 worked as logged below, phases 3-5 were not reached — see CLOSED). (Detail per phase in the assessment
doc's Roadmap section.)

1. **Phase 0 — measure (days). DONE 2026-12-01, the gate PASSED** (the
   numbers in Where-we-are). `perf_ctr` grew the second read bank (CTL bit
   2): retired instructions, stall cycles D / I, way mispredicts,
   SYS-drawer cycles (microcode 416h–53Dh = dcol..fdvz) and stalled drawer
   cycles; the mispredict leaves the cache on `dbg_st` bit 6 (the generator
   mk_datacache_split.py). Tools: `pperf.cod` in the card's /usr1/c2
   (`pperf run` / `pperf`; bracket tightly by TYPE-AHEAD in one sercmd
   line, or the shell's busy poll pollutes the window — idle counts 0
   because the 20K's shell never executes the idle instruction), DOOM's
   `-perf N` now prints a `Q` line (bank 1), `vm/doom/perfsum2.py` splits
   the frame. The bitstream (Fmax 61.6 MHz, logic 78%) is SRAM-only, NOT
   in the flash; reload it after a power cycle before trusting `pperf`.
2. **Phase 1 — paper design. DONE 2026-12-01, same day as phase 0: the
   design is `doc/PIPELINE.md` (draft 2), gate-check PASS, the 5 open
   questions CLOSED in its §3.1** — packets = today's `u_cmd` fields
   unwidened (cracks are sequences, not wider packets); mispredict = a
   front-end FSM, `fall_back` untouched (the slow lane keeps it); the
   branch resolve point is issue+2, exactly the µcode relay's timing, no
   new flag path; the direct table measured by a DOOM VM opcode histogram
   (417 K instr/frame, 1.3 % off the silicon counter) covers 95.8 %
   DOOM / 96.3 % dry, with LEW (5.35 % of DOOM) cracked in and the slow
   lane keeping ≤ 4.2 %, nothing above 0.75 %; and ZERO shared-file
   edits, audited against both project files (`InstructionFetch` is
   replaced on the 20K, not edited). The dispatch table reframed it: the core is ALREADY a
   4-stage µword pipeline and a cache-hit load or store is ALREADY one
   clock (`mem_read=n` in the 0x700+opcode dispatch word) — the 2.42
   execute CPI is fetch skids (+1 per imm8 op), the taken-jump/call/
   return `return-jump` restarts (~38% of execute together), and the
   multi-step tail. So the plan is NOT a big-bang 5-stage rewrite: a new
   FETCH (32-bit, length decode, static BTFN prediction, return-address
   stack) + DIRECT-ISSUE DECODE (hot ~48 opcodes one packet, LUT-ROM;
   CL/RTN cracked; everything else falls back to the EXISTING microcode
   engine as the slow lane, byte-identical, OCB-shared) drops into the
   verified Read/Exec/Write back end behind `PIPE=1`. Budget from
   measured counts: dry CPI 2.59 → ~1.79 at 51 MHz (~61 K, 1.4×),
   1.7–2.1× with Phase 4's clock, folding on top → 2.0–2.5×.
   **Gate:** stages fit the level budget on paper, CLS ≤ ~90%.
3. **Phase 2 — the core in simulation (the long pole). STARTED
   2026-12-01: step 1 = the decoupled fetch unit (PIPELINE.md §4.1,
   build.sh FETCH=1) — LANDED ON SILICON 2026-12-02: 4-word FIFO +
   combinational redirect, dry 42.4–43.1 K (lockstep 43.1–43.5 K),
   DOOM 19.72–19.78 fps vs 19.68, demo1 -fsum 50/50 = host, Fmax 56.2;
   the cache's we0key tag smash made atomic (rd1_owns) — the lockstep
   protocol relied on CACHE never waiting. Parity, not a win: DOOM's
   I-misses sit at jump targets, which only step 3's prediction hides;
   what step 1 buys is the decoupled front end the next steps need.
   STEP 2 LANDED ON SILICON 2026-12-02: the IMM8 FUSE (build.sh FUSE=1,
   PIPELINE.md §4.1 step 2) — `[.. y_imm8 .. goto=ret]` words dispatch
   in their own cycle on the fetch unit's second lane, killing the skid
   of LIB/LLA/LGA/LSA/ENTR and the not-taken JSFC/JSBC: dry 44,247
   center (+2.2 %), DOOM 19.94/20.00 fps (+1.3 %), fsum 50/50 = host;
   the fuse sets are microcode-derived, locked by sim/check_fuse.py;
   Fmax 51.47 TNS 0 (margin notes in PIPELINE.md).
   STEP 3 LANDED ON SILICON 2026-12-02: the BRANCH COMMITS + the SIDE
   SLOT (build.sh TAKE=1, PIPELINE.md §4 step 3) — a short conditional
   resolving not-taken dispatches the fall-through IN the resolve cycle
   (the fuse lane), taken dispatches the hinted target word prefetched
   into the fetch unit's side slot; RTN hints its 4-entry RAS top and
   redirects adopt a matching side word. Dry 45,458 center (+2.7 % over
   the fuse, +5.0 % over lockstep), DOOM 2.53 M cyc/frame = 20.18/20.24
   fps (+1.2 %), fsum 50/50 = host; Fmax 56.61 TNS 0. Two kernel-only
   bugs found by the PART boot and fixed by construction: stale RAS
   entries across write_f fetched uncacheable addresses through port 1
   (RAS now empties on write_f), and ORJMP/ANDJMP share the short
   jumps' relay but their eat word POPS — the commits now require the
   fall_back target to be one of the two pure eat words
   (sim/check_take.py locks it all). The taken/NT mix that sized the
   step came from new VM branch counters: DOOM's JSFC is 53 % taken at
   7.2 % of all instructions, JSBC 81 %, RAS 92.7 % predictable.
   STEP 4 CLOSED 2026-12-02 WITH TWO MEASURED VERDICTS AND NO DEFAULT
   CHANGE (PIPELINE.md §4 step 4): the CL/RTN crack is EMPTY — those
   µwords sit at the one-memory-port dataflow floor — and the measured
   replacement, the two-way way-predicted I-cache (IWAYS=2, built and
   silicon-correct at 50.14 MHz, fsum 50/50), is a WASH: the DOOM-trace
   model's halved miss count is real (SDRAM reads −13 %/frame) but the
   frame moved only 2.53 → 2.49 M cycles while the fatter tag cone
   cannot reach 51.0's REAL margin bar. That bar is step 4's second
   find: Gowin's timing model is ~2–3 MHz optimistic on this fabric —
   tool-clean 51.0 builds reporting ≤ ~52.3 Fmax (a plain TAKE reseed
   included) hang at the kernel handoff, 55+ builds run — so images
   are now built OVERCONSTRAINED (build.sh OC_PER=17.857: the SDC at
   56 MHz, the PLL at 51.0; TAKE reports 55.0 and is the proven
   shipping build). THE FINDING THAT MATTERS: the I-stall pool
   (19 % of DOOM's frame) is LATENCY-bound — per-word auto-precharge
   SDRAM service plus redirect waits — so the next I-side lever is the
   refill path (burst/open-row, critical word first), controller work.
   The IWAYS=2 variant stays in the generator, off by default, with
   run_cache_checks.sh rows + 4 mutation controls; the collision-term
   lesson (refill gate and hit suppression must share one term, or a
   2-way cache allocates duplicates) is written into the generator.**
   **THE REFILL PATH LANDED 2026-12-03 (build.sh BURST=1, SRAM-only):
   4-word CAS-pipelined fetch refills, one row opening instead of four
   — demo1 2.48 M cycles/frame = 20.56 fps (from 2.53 M / 20.2), dry at
   parity, `-fsum 100` 50/50, the 13-run soak clean. Four silicon-only
   bugs (ack-less serves missing the new delivery strobe; burst tails
   bypassing the per-word dsnoop coherence → the tail-coherence scan;
   d1_last-vs-port-idle; the frozen squash decision) were reproduced
   and fixed in the NEW FULLIMG boot sim (gen_full_sim.py: the real
   xd1 behind the MBR, so the kernel loads drivers in GHDL — the PART
   sim dead-ends at "Loaded OK" by design and had hidden the handoff).
   Details: doc/PIPELINE.md §4.4b.**
   **PHASE 4 — 54.0 MHz LANDED 2026-12-03 (build `CLK_MHZ=54 TAKE=1
   BURST=1 OC_PER=17.5`; FLASHED 2026-12-03 11:09 on the user's request,
   dry 47.6–48.5 K from the flash, cold start proven: login, bus, DOOM
   `-fsum` 50/50): DOOM 2.49 M
   cycles/frame = 21.69 fps (from 20.56), dry 47.6–48.5 K (+5.9 %),
   `-fsum 100` 50/50 in all 13 soak runs.** Three non-behavioural cuts
   in Fetch.vhdl took the D-cache's late `stall` off the fetch unit's
   address pins and slot muxes (stall now picks between two precomputed
   outcomes last); the image reports 59.00 TNS 0, +5 over its clock,
   which meets the margin rule. 57.86 would need ~62 reported; the remaining
   paths are spread over load-use, the landing bypass and the I-hit →
   stall loop, so the next step up is a registered D-cache hit stage,
   not more cuts. Details: doc/PIPELINE.md §4.4c.
   **57.86 MHz FLASHED 2026-12-03 13:39 — THE SAME SOURCES, built
   `CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.1` (reported 61.82, +3.96):
   DOOM demo1 22.96 fps wall (from 21.6), dry 51.5 K, the 13-run
   `-fsum` soak 50/50 every run, the FULLIMG oracle healthy; cold start
   proven the same day: login, dry 51.0–51.5 K, the bus up, DOOM `-fsum`
   50/50.** The
   breadth report (build.sh RPT_PATHS) and three tried cuts are in
   PIPELINE.md §4.4d; the next clock (60–61.7 MHz) needs the D-hit off
   the stall path — a registered hit with µop replay, not a bubble.
   **PROBED 2026-12-03 (PIPELINE.md §4.4e): with both hits (D AND the
   I-side landing) registered off `stall` the image reports 57.76, not
   more — the miss start, the load→ALU bypass and the fetch's next
   request are just as long, so the replay design alone buys nothing; not
   built. 57.86 stays the clock.**
   **CYCLE CUTS (PIPELINE.md §6), 2026-12-03: THE STALL SPLIT.** perf_ctr
   bank 1's "ISTALL" was D-misses + fetch waits together (ready_s is
   DataStorage's ready); new banks 2/3 (build.sh PERF_SPLIT=1) split them:
   DOOM's frame = **15.6 % D-cache waits** (9.7 % in the drawers), fetch
   waits 2.3 % (long jumps 0.02 % — JLBC is not a lever), fall_backs 2.4 %.
   Next: the data side's misses and their latency.
   **DATA CACHE STAGE A (PIPELINE.md §7), 2026-12-03: 4-WORD LINES
   (build.sh DLINE=1, SRAM only)** — 512 sets x 2 ways x 4 words, burst
   fills, word-by-word write-back. Correct on silicon (DOOM 50/50 at 46.29
   and twice at 51.0); **-2.4 % cycles a frame at 51 (8621 -> 8440
   realtics)**, but 57.86 builds report only 53-56 MHz, so it is NOT
   shippable alone. Next: stage B, a one-line write buffer (model: -6.8 %
   total), and recovering the clock.
   **STAGE B, THE WRITE BUFFER (PIPELINE.md §8, build.sh DLINE=1 WBUF=1,
   SRAM only), 2026-12-03:** DOOM 50/50, **-6.3 % cycles a frame at 51
   (8621 -> 8087 realtics)** = the model; at 54.0 MHz 23.03 fps = the flashed
   57.86 image (22.96) on less clock. 57.86 builds reach only 59.3-60.6 (needs
   ~61.8). Two images with >= +6 MHz reported failed on silicon: the SDRAM pin
   paths are UNCONSTRAINED in kronos20k.sdc — constrain them (or self-test
   each build) before trusting any new netlist; then the clock (≈24.6 fps).
   **MEASURED (PIPELINE.md §9, build.sh SDRAM_RPT=1): the SDRAM pin routes
   move ~1 ns between placements and do NOT separate the good images from
   the bad — not the cause; no constraints added.** Next diagnostic: the
   card's own console on the image that never booted (OS or bus node?).
   **ANSWERED: the CPU dies (`osScheduler: illegal process`, trap 4Ch) on a
   placement that is clean on setup (+6.25) AND hold — the report cannot
   certify a new netlist; every image is gated on silicon.**
   **57.86 PLACEMENT SEARCH (§10): 18 DLINE+WBUF builds report 58.0-61.52,
   none >= ~61.8; the best hung on the board. WBUF needs logic taken off the
   critical families before it can ship at 57.86.**
   **ds_ok FOLD (§11, 2026-12-04): wb_hold out of the fetch start, into the
   registered ds_ok — benches all pass, but the like-for-like control (no
   FM) reports 59.03-60.66 vs 59.44-61.52 before: no gain. The breadth
   report shows the SAME critical cone as the shipped core (I-tag compare →
   fetch cnt → stall → stk_w → sdat), no deeper, and less logic than the
   flashed FM image. With the FM synthesizer in (92 % logic) the draws fall
   to 53.05-60.42. WBUF at 57.86 is not a logic-depth problem: open.**
   **NOBYP (§12): i_ready without the landing bypass takes the I-tag off
   stall (≈ +1 % cycles) and lifts the WBUF+FM draws to 57.8-61.14 — but
   the 61.14 image HUNG on the board where the FM flash image booted:
   the WBUF failure at speed is silicon-only, not the cone. Capture it
   next. NOBYP does not help the base core (55.6-57.5, the D head leads).**
   **HANG CAPTURED (§13, 2026-12-04): IT IS TIMING. The hung placement
   rebuilt with only the PLL changed (same bitstream but the PLL bits)
   hangs 3/3 at 57.86, passes `Loaded OK` at 57.0, and runs demo1 fsum
   50/50 at 54.0 — the real Fmax is ~56-57 against a reported 61.14.
   Gowin's model is off by > 4 MHz on DLINE/WBUF netlists (> 6 for
   wb_54_166), not 2-3: the margin rule is netlist-dependent. WBUF at
   57.86 needs a netlist that is really faster, or the mis-modelled path
   class found (calibrate real Fmax per image with build_pll.sh).**
   **REAL Fmax MEASURED (§14): flash A 60.0-60.75 (rep 61.35); d4f
   (DLINE+WBUF, rep 60.42) 58.5-59.4 — A WBUF IMAGE THAT RUNS AT 57.86,
   demo1 50/50, ~10 % fewer realtics (one run); every NOBYP image 54-57
   whatever it reports (57.5-61.1). Next: soak d4f at 57.86 (candidate
   flash), drop NOBYP, test the rg1_vld fit by prediction.**
   **d4f SOAKED (§15): 13/13 x 50/50 at 57.86; DOOM 24.55 vs 22.94 fps
   headless (+7.0 %), 18.84 vs 17.50 with the GPU + music (+7.7 %), dry
   unchanged. md5 4934e04f — real margin +0.6..1.5 MHz vs the old flash
   image's +2.1..2.9. FLASHED 2026-12-04 evening, COLD START PROVEN (login,
   dry, demo1 fsum 50/50 headless + -gpu, host kbusd 0 given up).**
   `PIPE=1` beside
   the old core, ghdl-llvm -O2 only; gates in order: boot to shell →
   run_cache_checks.sh 16/16 → run_strap.sh → sim/quot 209 → dhrystone vs
   the ~680-cycle budget. Smoke bitstreams on the board DURING the phase —
   sim has lied twice (the two-writer RAM, the BSRAM output hold).
   **Gate:** sim CPI ≤ 1.7, every bench identical to the old core.
4. **Phase 3 — silicon at 51 MHz** (not reached). SRAM images; dry ×8, demo1 checksums
   143/143 + 100/100, DOOM `-config nocfg`, kbusd/gpud/kterm alive; soak
   ≥ 95 min / 13 DOOM cycles (the 54 MHz failure hid from memtest for up
   to 6.5 min); flash only after adoption, proven by a cold start.
   **Gate:** dhrystone ≥ ~63 K (CPI ≤ 1.7 at 51) and the soak passes —
   else `PIPE=0` is one rebuild away and the branch keeps the work.
5. **Phase 4 — raise the clock** (not reached as planned; the old core's clock went 51 → 57.86, CLOSED block). Enumerate the legal 27×N/M grid in
   58–75 MHz first (nothing exists in 51.0–54); per candidate an SDRAM
   phase sweep on silicon in 45° steps, then the full soak; adopt the
   highest that soaks, flash + cold start. **Gate:** ~2–2.6x total; if
   nothing above 58.8 soaks, keep the pipeline at 51 (still ~1.5–1.8x).
6. **Phase 5 — the call path, then folding** (not started). Return stack + tight
   ENTR/RTN first (calls ≈ 16% of pipelined cycles, no clock risk); then
   fold the histogram's top adjacent pairs (load+op, op+store,
   compare+jump) one flag at a time, each kept only if trace-identical and
   Fmax stays above the adopted clock. **Gate:** 2.2–3.2x dhrystone, DOOM
   re-projected from the measured split.

**Open questions.**
1. ~~The DOOM frame split: 40% ordinary instructions (dhrystone-CPI model)
   or ~55% (the 2026-11-28 back-solved decomposition)?~~ — ANSWERED
   2026-12-01 by the counters: both half right. Drawers 41% of the frame
   (the 40% model's share was right); ordinary code fills the other 59%
   because it runs at 3.60 cycles/instruction, not dhrystone's 2.53 (the
   back-solve's ~3.8 was close). The pipeline therefore helps DOOM *more*
   than the 30 fps floor, and the I-side stalls (≈19% of the frame, 86% of
   stall time) are a lever of their own. **(Corrected 2026-12-03, 54dc78d:
   that "I-side" counter was D-misses + fetch; DOOM's stalls are 15.6 %
   D-cache waits and 2.3 % fetch — the lever was the data cache.)**

Questions 2-4 are moot while the direction is closed; they stand for a
reopening on the 25K.

2. Does way prediction survive the pipeline? With a full stage for the
   D-cache both tag compares fit in-cycle and the mispredict replay may be
   deleted outright.
3. How the E-stack commits at write-back (shadow copy vs rename) — the one
   genuinely new design problem; folding depends on the same answer.
4. Takenness of dry's 28 conditional jumps/loop: the VM histogram counts
   executions, not outcomes; the budget's 30×1 bubble is still assumed.

**Standing rules.** No perf claim from < 8 runs; nothing adopted from
simulation alone; this direction never touches the host's EPCS; capture,
don't infer.

**How to pick it up.** The full record is `doc/PIPELINE.md`. The flash image
(d4f) is rebuilt with `CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1
./build.sh` in `vm/vhdl/tang_nano_20k/` (reports 60.42 MHz; Gowin is
deterministic; md5 4934e04f, image + soak logs in
`~/dev/kronos-backups/2026-12-04-d4f-soak/`). Core: `vm/vhdl/tang_nano_20k/src/` (Kronos.vhdl,
Decode.vhdl + the OCB's shared Microcode.vhdl/Kronos.mkas,
DataCacheFM_split.vhdl, perf_ctr.vhdl); build `build.sh`, load `load20k.sh`
(SRAM), console = card serial or `kterm` from the host. Timing:
`impl/pnr/kronos20k.timing_paths` (the top-8 paths = the stall net; the
runner-up = load-use). Measurement recipes: OPTIMIZATION.md "VM opcode
histogram" (`KRONOS_OPHIST`, `vm/int/tools/ophist_run.py`, `histrep.py`;
the dry dump of 2026-12-01 is reproducible in ~5 s), DOOM's `-perf N` in
i_video.c, `perfsum.py` in `~/dev/kronos-backups/2026-11-27-clk46/`.

---

## Dependencies

```
1 (net)  ────────────────────────────────┐
                                         ├─► 5 (OS drivers, apps) ─► 6 (DOOM)
2 (bus) ─► 3 (pin table) ─► 7 (carrier) ─┤
   │                                     │
   └──────► 4 (GPU / audio / 25K core) ──┘
```

Directions 2 → 4 → 5 → 6 delivered the working two-machine system (the
bus, the 20K as Kronos + GPU + sound card, the drivers, DOOM); 1, 3 and 7
are quiet, their open items listed in each section. Direction 8 (the
pipelined 20K core) was independent of 1–7 and fed 6; CLOSED 2026-12-05
with DOOM at 24.55 fps headless / 18.84 on the panel (the 20K's flash,
57.86 MHz) — further DOOM speed is direction 6's code. The next hardware
step that unblocks several directions at once is the Primer 25K: 2 (a
second card on the bus), 3 (the external-slot table), 4 (its bring-up),
7 (its carrier) and a reopening of 8.

## Open work (2026-12-05)

Done since 2026-10-25: the 20K's CPU fault (a data-cache bug, solved
2026-10-26); the video return path and the console on the card (2026-11-22);
GPU steps 2a-2d — framebuffers, DMA path, blitter, text drawer, the host's
VIRQ (2026-11-23); the host's DMA-filled send path (2026-11-23/24); kterm,
the card's clock from the host, the IGD480 mode with the original graphics
software, the USB mouse (2026-11-24..26); DOOM from the VM to playable on the
card (2026-11-26..30); sound in the video stream, the 8-voice mixer, DOOM's
effects and FM music (2026-12-01..04); direction 8 — the 20K at 57.86 MHz,
dhrystone 43.4K → 51.4K, DOOM 19.68 → 24.55 fps (closed 2026-12-05).

The open items, per direction, in no order — the user picks what is next:

- **Direction 1:** the marginal WiFi signal (physical: antenna / AP); the
  io2 blind window that corrupts frames during disk I/O (a faster SD clock
  or an interruptible io2); the ESP's minutes-long WiFi silences; C sockets
  for the k_run/c_run bridge.
- **Direction 2:** q. 7, the CRC errors host → card (~1 in 50 full packets,
  recovered; the deferred 47 Ω series resistors); q. 5, the `:kbo0` BIO
  bug (an OS-library bug, leaves the driver unkillable); q. 3, a second card.
- **Direction 3:** the external-slot (25K) table; the JTAG contacts 9-14.
- **Direction 4:** the Primer 25K bring-up (the 9K port again, then the bus
  node on the external slot); the Labtam bell (Excelsior's own sound) on the
  OneChipBook's FPGA (user, 2026-12-05); the 2.6 graphics microcode subset
  (not scheduled; software games first).
- **Direction 5:** JTAG programming of the 20K from the Kronos (no case
  opening for a new bitstream); remote boot over the bus; the host as a
  gateway (ip forwarding or NAT, then UDP/TCP between the machines);
  `kbusd` in the kernel; the Kronos disk layout (q. 5).
- **Direction 6:** the games after DOOM (the candidate list and its
  suggested order in the direction's section).
- **Direction 7:** a case window for the 20K's USB-C; the 25K's carrier; the
  +5 V budget for two cards.
- **Direction 8:** closed; reopen only on a bigger part (the 25K).
