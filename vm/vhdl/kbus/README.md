# kbus — the Kronos interprocessor bus, model and checks

Design: `doc/BUS.md`. This directory holds the first executable form of it:
the protocol engine and the arbiter as synthesizable VHDL, and a GHDL
testbenches that try to break them. On silicon since 2026-10-24 (the bench
link) and 2026-10-25 (host + 20K under Excelsior, `kronos/`).

```
rtl/kbus_pkg.vhdl       header layout, CRC-16/CCITT, result codes
rtl/kbus_arbiter.vhdl   round-robin arbiter, REQ#/GNT#, optional watchdog (the BUS_MASTER role)
rtl/kbus_engine.vhdl    one node's protocol engine: word streams in and out, one
                        transmit attempt per packet, all timeouts; runs on BCLK's
                        two edges (a card) or on a 2x clock in one domain (the host)
rtl/kbus_regs.vhdl      what a CPU sees: ONE register map for every node, with or
                        without packet buffers, hardware retry, separate CPU clock
rtl/kbus_dpram.vhdl     the packet buffer (infers M4K / BSRAM)
rtl/kbus_sync.vhdl      two-flop crossing for the few bits that cross clock domains
rtl/kbus_node.vhdl      engine + registers (+ arbiter and bus clock): what a board instantiates
rtl/kbus_alive.vhdl     a card drives nothing unless the master's BCLK is running (BUS.md 5)
rtl/kbus_txfill.vhdl    the host's DMA fill of the transmit buffer + the staging window (below)
rtl/kbus_exerciser.vhdl a driver without a CPU: sends and checks kbus_pattern packets for ever
rtl/kbus_bench_report.vhdl  its counters as one line of text on a UART, once a second
rtl/kbus_bench_top.vhdl node + exerciser + report with real tri-state pins: a bench-link board
boards/                 bench-link bitstreams for Tang Nano 20K / 9K and Primer 25K (build_bench.sh)
boards/wirecheck/       the beacon self-test of the 20K's slot carrier (README there)
boards/walk/            the walking-zero test over all 28 carrier lines (doc/CARRIER-WIRING.md 6)
boards/sniff/           a passive bus sniffer on the 20K (nothing driven)
boards/bclkcount/       does the 20K see each BCLK edge exactly once? (two counters)
boards/ocb/             the OneChipBook as a CPU-less bus master (bench_ocb + card1)
sim/kbus_node_sim.vhdl  engine-level node: wire model (delay, skew, setup/hold police,
                        dying node, bit flips), packet producer with retry, checking consumer
sim/tb_kbus.vhdl        engine level: three nodes, bus monitor, scenarios S1..S17
sim/kbus_cpu_sim.vhdl   a CPU with the driver a real OS would run (the same for all nodes)
sim/kbus_regnode_sim.vhdl, sim/tb_kbus_regs.vhdl
                        CPU level: host on the 2x clock (0, 1 or 2 buffers) + two cards
                        on their own clocks, scenarios R1..R11
sim/tb_kbus_exer.vhdl   two bench tops + a CPU node on one set of wires
sim/tb_kbus_slotpair.vhdl  the slot bench as built: bench_ocb as master + the 20K's card1
sim/tb_kbus_alive.vhdl  the alive gate (a mutant without it must fail)
sim/tb_kbus_hw.vhdl     hardware-served channels: two real nodes, the card's hw_pkt path
sim/tb_kbus_txfill.vhdl the host's DMA fill on the real SDRAM controller and model
sim/run_kbus.sh         everything below, ~7 min
fit/fit_host.sh         Quartus 11.0 synthesis + fit of the host's node alone (EP1C12)
```

    bash sim/run_kbus.sh            # WAVE=1 also writes work_kbus/good/kbus.ghw for gtkwave
    bash fit/fit_host.sh 0 8        # host node, transmit unbuffered, 256-word receive buffer
    boards/build_bench.sh tangnano20k master slow   # a bench-link bitstream (Gowin gw_sh)

What the script demands:

1. **The design passes** both benches: engine level on ideal, moderate and
   near-limit wires, with one node a whole cycle late, in both clocking modes
   and through a 1500-packet soak; CPU level with the host unbuffered, with a
   receive buffer, with both, near the timing limit, and through 600-packet
   soaks.
2. **The bench can fail**: data landing inside a receiver's setup window, and a
   rogue driver on the data lines, must both be caught.
3. **Mutants die**: nineteen copies of the RTL, each with one rule removed, must
   each fail some scenario — nine in the engine (CRC not checked, RDY# ignored,
   acknowledge sampled early, a "ready" level taken for an acknowledge, no
   stall timeout, address not checked, "not armed" ignored, grant withdrawal
   ignored, CRC never re-initialised) and ten in the register layer (a write
   beyond LEN passed on, a header accepted while busy, channel mask ignored,
   bad packets handed over, no hardware retry, CANCEL ignored by the buffer or
   by the engine, no interrupt, a CPU access that may wait for ever, a packet
   announced before its CRC).
4. **Margins survive**: three ownership rules can be removed today without any
   failure, because registered inputs and outputs already put 8–9 idle cycles
   between two owners (the bench measures and checks the gap). They stay in
   the RTL; if one of those lines ever reports FAIL, a margin has been eaten.

The scenarios: single packet; empty and maximum (255-word) packets; every pair
of nodes; all nodes requesting at once; back-to-back bursts; slow consumer
(flow control by RDY#); slow producer (gaps by VLD# — the unbuffered host);
both; receiver not armed (refuse, knock, back-off, deliver); a damaged payload
bit (NAK, retry, no duplicate); a lost acknowledge (retry recognised as a
duplicate by SEQ); producer and consumer stalls beyond the timeout; an absent
destination; receiver and sender vanishing mid-packet; a packet that overstays
(arbiter withdraws the grant); random soak. Global invariants at the end: no
packet acknowledged with wrong contents, no receiver overrun, no undefined
level sampled, never two drivers, no setup/hold violation.

Engine-level scenarios are listed above; the CPU-level ones: identity
registers; every pair through the registers; all CPUs sending at once; a slow
host (long gaps between window accesses); a damaged bit into a card (hardware
retry, the driver never notices) and into the host; channel protection; driver
mistakes (flagged, never on the wire); CANCEL out of every corner; polling
instead of interrupts; a wedged bus (FRAME# stuck low must not hang a CPU);
random soak.

Numbers the model established (BCLK 12.886 MHz, 77.6 ns):

- a packet occupies the bus for **17 + 4·LEN cycles**, measured (header 4,
  accept ~3, CRC 2, acknowledge signature ~8): 21 cycles = 1.6 µs for one
  word, 1037 = 80 µs for the maximum; between packets 8–9 idle cycles
  (different owners), ~22 (same owner). A 64 KB frame = 63 packets ≈ 5.2 ms.
- the round trip "emit → the other side reacts → act on it" is 4 cycles, one
  word, which is why flow control is per word and needs exactly two words of
  storage in a receiver.
- nothing depends on cycle alignment between nodes: a node may be a whole
  cycle late. The only electrical requirement is that transitions stay out of
  each receiver's setup/hold window.
- **the acknowledge is a signature, not a level**: RDY# high while the receiver
  checks the CRC, then low. Found by the bench: a receiver that has lost count
  (a damaged LEN byte) keeps saying "ready" = low, which a level-sampled
  acknowledge took for an ACK — a silently lost packet. The two sample points
  have a 4-cycle window (`T_ACKHI` 1..4 all pass).
- an unbuffered host costs bus time: the same 90 packets took 216 frames on
  the wire against 174 with buffers, because every delivery to it starts with
  a refused attempt (knock → arm → retry).

What it costs on the host FPGA (EP1C12, Quartus 11.0, `fit/fit_host.sh`,
2026-09-19; the host had 763 LE and 0 M4K free):

| host node | LE | M4K |
|---|---|---|
| no buffers | 867 (engine 514, registers 287, arbiter 64) | 0 |
| receive buffer only | **865** | **2** |
| both buffers | 1053 | 4 |

So it does NOT fit today's host as it stands, and the receive buffer is free in
logic — once two M4Ks exist, "receive buffered, transmit unbuffered" is the
configuration to use. Area-optimised synthesis made it worse (913). What is
left to squeeze, in order of pain: one shifter shared by transmit and receive
(−32), the arbiter moved to a card (−64), a one-word receive path and no
transmit shifter on the host (−75, halves the host's own throughput).

## The bench link (first hardware)

No CPU, no OS, no disk: `kbus_bench_top` = bus node + exerciser + serial report.
One board is the **master** (node 0: makes BCLK from its crystal, holds the
arbiter), one or two are **cards** (nodes 1, 2), joined by the 26-way ribbon of
doc/BUS.md §5a. Built and timing-clean on all three boards (2026-09-20, Gowin
V1.9.9.03, ~1750 LUT = 9 % / 21 % / 8 %; bus clock domain ≥ 57 MHz against 13):

    boards/build_bench.sh tangnano20k master slow    # BCLK ~1 MHz: first, under the analyser
    boards/build_bench.sh tangnano9k  card1
    boards/build_bench.sh primer25k   card2
    openFPGALoader -b tangnano20k boards/work/tangnano20k_master_slow/impl/pnr/*.fs   # SRAM load

Pins: `boards/*.cst` (20K = the carrier as wired, BUS.md §5b: VLD# 48, REQ2#/GNT2# 51/49; 25K = PMODs j6 + j5, BCLK
on H5; 9K = header pins 25-30, 33-35, 40-42, 48, 49, 76, 77, BCLK on 35).
Button 1 = reset, button 2 held = receive only. Each board prints once a second
at 115200:

    K1 T01A4 F0000 R019F B0000 M0000 D0000 E00000000 X0

T sent + acknowledged, F given up after the hardware's 8 tries, R received
good, B announced but bad, **M CRC good but contents wrong (must stay 0)**, D
duplicates (only after a lost acknowledge), E the node's error counters (CRC /
aborts / failed sends / overruns), X driver misuse. A healthy link: T and R
climbing, all else zero. LEDs: clk heartbeat, BCLK heartbeat, rx blink, tx
blink, sticky "something was wrong", sticky "a send was given up" (the 25K's
two LEDs show rx blink and the sticky error). The payload is `kbus_pattern`
(kbus_pkg): a pure function of the header, the same in the testbenches, in
the exerciser, and — one day — in a driver on the Kronos.

Not built: channel 0 / remote boot, broadcast (DST 15), multi-packet queues
on the cards. (The hardware-served channels exist since 2026-11-23, below; the
node is in `OneChipBook.vhdl` behind `WITH_KBUS`, which `OneChipBookTop.vhdl`
sets on since 2026-10-24 — doc/BUS.md §8.)

## The cards' palette (2026-11-24)

Channel 7, inside kbusd like the clock. The IGD480 driver writes its 16
colours into the card's `igd_regs` (memory 1F0010h..), but the palette RAM
that colours the card's pixel indexes is in the host's `video_in`. A card's
kbusd polls PALSTAT (1F0021h, bit 0 = a PALET word was written since the last
clear) once a tick, clears it FIRST, reads the 16 words and sends them to node
0; the host's kbusd takes the packet in its interrupt handler, hands it to a
process that decodes each word's three nibbles through the driver's `ptrans`
table (complement + bit reverse, its own inverse), widens 4 to 6 bits and
writes PAL_ADDR 0 then 16 PAL_DATA words (auto-increment). `-p` turns a card's
poll off (a bitstream without igd_regs would read SDRAM there). CONTROL 6 on
kbo0 = sent, failed, received; `kbusd stat` prints them. Both kbusd copies
are one binary, so the host's is live only after its next power cycle
(rc-started, invisible to ps).

## Hardware-served channels (2026-11-23)

`kbus_regs` has the generic `HW_CHANS : std_logic_vector(15 downto 0)` (bit i =
channel i of 0..15; default empty, so every existing build is unchanged). With a
receive buffer, a good packet on one of those channels never raises RX_PKT and
never interrupts: it surfaces on `hw_pkt` with its header on `hw_hdr`; the
consumer reads its words out of the receive buffer through `hw_raddr` / `hw_q`
(the buffer's own RD_LAT) and frees the buffer with one `hw_free` pulse.
`kbus_node` passes the generic and the five ports through. The first consumer is
the 20K's GPU DMA (`vm/vhdl/gpu/card/gpu_dma.vhdl`, channels 2 and 4, GPU.md 7).
Bench: `sim/tb_kbus_hw.vhdl`, two real nodes on the wires, part of `run_kbus.sh`.

## The host's DMA fill of the transmit buffer (2026-11-23; the line port 2026-11-24)

`rtl/kbus_txfill.vhdl` sits between the host CPU and its node's CPU port and
owns two registers of the node's page, `A TXDMA` and `B STGWIN` (BUS.md 8).
After `TXHDR` the driver writes `TXDMA` = length and source word address, and
the engine reads the words from the SDRAM (a third master beside the CPU and
the disk's DMA; its request stays up from word to word, so the arbiter holds
the grant while the CPU is quiet) and writes them into the window as the CPU
would, two clocks a word with priority over the CPU's own accesses to the
node, so `TX_DONE` and the retries work as before. The source must lie in the
staging window above RAM_TOP, which `STGWIN` opens: uncached by address, hence
coherent with the write-back cache, which has no flush. `kbusd` detects the
block by the DAh in `TXDMA`'s top byte, opens the window at start and uses the
fill for every payload at or above 7F0000h (`-m` forces the CPU's move);
`gpush` puts its pictures there. Why: the host CPU's move costs ~1.1 us a word
into any window, buffered or not — the host's send rate was its own copy rate
(GPU.md 7). Bench: `sim/tb_kbus_txfill.vhdl` (two real nodes, a 12-clock
memory model behind the host's arbiter with a CPU stand-in on it; part of
`run_kbus.sh`): a full packet costs 210 us on a quiet bus in the model, 130 of
them the reads. The bench presents the strobe as the OneChipBook does, masked
by the acknowledge — the first silicon boot hung because the block's own
acknowledge was gated on the strobe (never do that on the host's bus page).
On silicon (2026-11-23): a DOOM frame 17 ms over the bus (19 with the CPU's
move), 0 aborts, the card's buffers bit-exact; the fill paced at ~19 cycles a
word = the SDRAM controller's single-read cost. Since 2026-11-24 the fill
reads through the controller's LINE PORT (bursts of up to 64 words out of one
row, one word per two clocks) into a 256-word FIFO: in the bench, on the real
controller and model, a full packet costs 111 us TXDMA → TX_DONE, ~30 of them
the reads; on silicon a DOOM frame 9 ms over the bus (17 before), 0 aborts,
the card's buffers bit-exact.

## The console terminal over the bus (2026-11-24)

Log into the 20K from the host's console: `kterm` on the host, the 20K's
login shell on its tty1. Four pieces, all in `kronos/`:

* `kbusd` — a third device **`kbi1`**: the receive ring for channel **5** alone,
  the console channel; it DROPS when full instead of refusing, so a terminal
  nobody reads can never stall the bus (`CONTROL 5` on kbo0 = the drops; `kbusd
  stat` prints them). kbi0 keeps every other software channel.
* `SIOkbus.d/.m` — `SIOqqBUS`'s interface (the DL11 serial line under
  `TT2ANSI`) served by kbusd's devices: one byte per payload word, up to 255 a
  packet, keys in through kbi1, output out through kbo0 to the peer node
  (init's `csr` = the node, 0 = the host).
* `TT2KB.m` — `TT2ANSI.m` (sys/drvvm) with `IMPORT sio: SIOkbus`, no
  `SYSLOG<n>`, defaults `tno 1, node 0`; registers tty1 and key1. `TT2KB 1 0 0 &`
  from `/usr1/kb` in the 20K's rc (the loader finds `SIOkbus.cod` through BIN's
  "."), after kbusd; the profile's `login &` on tty1/key1 then serves the host.
* `kterm.m` — the host side: `kterm [node]` (default 1) reads the keyboard with
  the break key off, sends every key as a packet, writes what comes back on
  kbi1 to its own terminal as it is (TT2KB emits the same ANSI sequences the
  host's TT2ANSI would), **Ctrl-Q leaves**. Falls back to kbi0 on a kbusd
  without kbi1 (then do not run gpush at the same time).
* **Mouse words and screen words** (2026-11-26, `kterm.m`'s header): with a USB
  mouse on the host's Type-A socket (I/O 044h STATUS, 045h MOTION) kterm sends
  the movement in the same channel-5 packets as the keys — 4Dh in bits 31..24,
  buttons 23..16, dy 15..8, dx 7..0 (signed bytes, +dy = up) — and the card's
  SIOkbus hands them to busmouse (/dev/mou0, ped and bCAD). Leaving (Ctrl-Q)
  sends 54000000h: the card shows its text console and notes the graphics mode
  it had; starting sends 47000000h: the noted mode comes back. `kronos/kmou.m`
  sends fake mouse words (a square) to test the path without a mouse.

Proven 2026-11-24 after a cold reload of the 20K: `kterm`, Enter, `sys`, `ls`,
`kbusd stat` on the card, Ctrl-Q; 36 keys out, 49 packets back, 0 dropped,
0 refused. The lessons, each cost a round of silicon debugging:

1. **A driver's doio runs in the CLIENT's process**, where only the resident
   kernel modules may be called. A library such as BIO is another task's
   instance there: a call does nothing, silently (even a `std.print`). So
   SIOkbus's `read`/`write` only move bytes between rings and signals; the
   bus I/O happens in TT2KB's own processes — TT2ANSI's monitor (`get()`,
   blocking in the kbi1 read) and a `sender` process made at init
   (`os.make_process`, a counting `os.sendup` signal) that drains the output
   ring into kbo0 packets. kbusd's own doio only calls os/low/fs, which is why
   it never met this.
2. **`bio.read` calls a short read an error** (`no_data`, A3h) and gpud, gpush,
   kbdtest all use `bio.fread`, which does not. A packet is always shorter
   than the buffer. kterm and SIOkbus both lost every packet to this at first.
3. **The 20K's `/dev/tty1` was a plain file** (57 bytes, "Jul 19"), not a device
   node (`ls -l`: no `TT` flag; `bio.kind` = 1): every write to tty1 went into
   that file, so no request ever reached TT2KB, and the boot-time `login` on
   tty1 printed into the file while reading real keys from key1 — a second
   reader that then took every other keystroke of a login started by hand.
   `rm /dev/tty1`, `mknode /dev/tty1 tty1` (as sys) fixed it on the card's
   disk; key1, tty0 and kbi1 were proper nodes. `kronos/ttyw.m` is the probe
   that showed it (open, kind, write, doio WRITE with every result printed);
   `kronos/kbregs.m` dumps the node's registers (`kbregs knock` clears the
   sticky KNOCK flag first).
4. **The host's old kbusd refused the card for minutes** while its kbi0 ring was
   full of console packets nobody read (flow control, as designed: the
   console ring's DROP policy exists for this), and the lost packets then
   advanced node 1's sequence numbers so that a later packet with the same
   number modulo 16 was dropped as a duplicate (`gpush status` "no answer"
   once). `tb_kbus_regs` R13 (the receiver holds a packet unacknowledged,
   senders are refused, the release lets the next one in — the `hold` input
   of `kbus_cpu_sim`) passes in every HOSTBUF variant: the hardware was never
   stuck. The duplicate filter's blind spot after 16n lost packets is closed
   since the same day: `packet` sets header bit 28, the RETRY flag, on every
   try but the first, and the receiver drops a repeated SEQ only when the flag
   is set (kbusd.m's header). The flag rides in the header's four unused bits,
   which the hardware passes through untouched.

## The cards' clock (2026-11-24)

A card has no RTC, so its `dt` says Jul 19 2017 00:00 plus the uptime (io2
gettime's fallback). Channel **6** inside kbusd: a card's `timeproc` asks node 0
(payload `0, 0`) up to 6 times, 10 s apart, until a reply `1, time` arrives;
the host's kbusd answers every request with its `Time.time()`. Setting the OS
clock is not enough: `XD.doio` re-reads io2 gettime on EVERY disk access and
plants it as the OS clock (that is how the host's RTC reaches the OS), so on a
card `Time.set_time` lasts until the next disk access. Hence the **soft clock**
in the 20K's bitstream (`tang_nano_20k/src/soft_clock.vhdl`, I/O 030h-036h,
036h reads the marker 5Ch): six binary fields and a commit, which pulses the
disk controller's `rtc_valid` for one clock — the load it is built for — and
its counters run on from the host's time. kbusd's `setclock` does both and
prints `kbusd: the clock is set from node 0 (... into the soft clock)`; on a
card without the block, or on the host (036h reads the rtcset busy flag), it
sets the OS clock only. Bench: `onechipbook_kronos/sim/tb_soft_clock.vhdl` on
the real controller and SD model (in `run_sd_checks.sh` there). On silicon
2026-11-24: the card's `dt` reads the real date 6-7 s behind the PC, answered
on the first request; in the module's flash since that afternoon (a reload from
the flash boots with the right clock).
The cards follow the host, right or wrong — and on 2026-11-24 the host was wrong
too: `dt` said Jul 19 2017 + uptime, io2 gettime's fallback, because the
DS3231 had LOST its time (its registers no longer decoded to a legal date, so
i2c_rtc's `valid` stayed low). `rtcset 2026 11 24 13 37 09` (os_util/rtcset.m,
built with build_kronos.sh, pushed to /usr1/c2) restored it: the chip is read
at its next 1-s poll, and the OS clock follows at the next disk access — a
`dt` one second after the set still shows the old time. Since the chip keeps
time only while the board is powered, its backup battery is the suspect.
`kronos/rtcbusy.m` reads the set block's busy flag (I/O 36h).
