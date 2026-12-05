# Kronos CPU on FPGA

Kronos is a 32-bit stack/RISC CPU designed in Novosibirsk (1984–1991) to run the
Excelsior iV operating system. This repository pairs the upstream **Kronos3vm**
software emulator and the full **Excelsior OS** sources with FPGA implementations of
the CPU, plus a resurrected **Kronos C toolchain**.

The vendor-neutral Kronos core lives in [vm/vhdl/5.0](vm/vhdl/5.0); each board
implementation adapts that shared core to specific silicon.

Two FPGA machines run Excelsior today: the **OneChipBook** (the host workstation)
and a **Tang Nano 20K**, which is both a second Kronos and the OneChipBook's GPU /
sound card on a slot bus. The work is steered from
[doc/ROADMAP.md](doc/ROADMAP.md), which records where every direction stands.

## Prerequisites

Different parts of the repo need different tools:

| To build… | You need |
|-----------|----------|
| The **Kronos3vm emulator** ([vm/int](vm/int)) | CMake ≥ 3.5, SDL2, a C++ compiler (gcc/clang) |
| An **FPGA bitstream** | the board's vendor toolchain — the OneChipBook needs **Quartus II 11.0sp1** (see [its README](fpga/onechipbook/README.md)); the Tang Nano 20K needs **Gowin EDA V1.9.9.03 Education** (`gw_sh`, path override `GW_SH`, see `fpga/tang20k/build.sh`) and **openFPGALoader** |
| **Simulations** (GHDL testbenches) | GHDL — most benches `--std=93`, the GPU/sound-card benches `--std=08`; use the LLVM backend (`ghdl-llvm -O2`) for the long boot sims |
| The **SD-card / disk-image builders** and host tools | Python 3 |
| The **Kronos C toolchain** ([toolchain/pcc](toolchain/pcc)) | a host C compiler (gcc) — see `toolchain/pcc/build.sh` |
| The **20K carrier PCB** ([hw/carrier20k](hw/carrier20k)) | KiCad |

## FPGA implementations

| Target | Board / FPGA | Status |
|--------|--------------|--------|
| **Xilinx Spartan-3** ([vm/vhdl/5.0/board](vm/vhdl/5.0/board)) | Digilent Spartan-3 Starter Board ([`DigilentSpartan3StarterBoard.vhdl`](vm/vhdl/5.0/board/DigilentSpartan3StarterBoard.vhdl)) and Xilinx SP305 ([`XilinxSpartan3SP305.vhdl`](vm/vhdl/5.0/board/XilinxSpartan3SP305.vhdl)) | The reference FPGA implementations (Kronos + serial + ATA). |
| **OneChipBook** ([fpga/onechipbook](fpga/onechipbook)) | OneChipBook 1.2 — Altera Cyclone EP1C12, 32 MB SDRAM, VGA, PS/2, USB, SD | Boots the real Excelsior OS interactively on hardware. |
| **Tang Nano 20K** ([fpga/tang20k](fpga/tang20k)) | Sipeed Tang Nano 20K — Gowin GW2AR-18, 8 MB in-package SDRAM, microSD | A second Excelsior machine on a pipelined fork of the core: in its flash at 57.86 MHz ("d4f": 4-word data lines + a write buffer), ~51.4 K Dhrystones, DOOM 24.55 fps headless. It also sits in the OneChipBook's internal slot as its GPU / sound card ([doc/GPU.md](doc/GPU.md), [doc/PIPELINE.md](doc/PIPELINE.md)). |

## OneChipBook port

The OneChipBook port takes the Kronos core to an Altera Cyclone EP1C12 board and boots
the genuine Excelsior OS from an SD card into SDRAM, running it as an interactive
workstation on real silicon — VGA console (rendered by the Tang Nano 20K card in the
internal slot since 2026-11-22; without the card the host shows a "no video card"
raster and the serial console at 57600 8N1 is the way in), PS/2 keyboard, USB mouse,
SD read/write, the ESP-01S SLIP/WiFi link (TCP/IP), the DS3231 clock, a 2-way
write-back data cache (≈7× the uncached core — ~15,000 Dhrystones), suspend-to-RAM, and
a self-hosting C compiler, all on the FPGA.
Its Cyclone-adapted VHDL (cache and memory copies) lives in its own `src/`; the
shared core in `vm/vhdl/5.0` is changed only in backward-compatible ways (f067aac
added the `NINT` interrupt-line generic, default 4).

## Tang Nano 20K: the second Kronos and the GPU / sound card

The 20K boots Excelsior from its own microSD whenever the slot gets power and talks
to the OneChipBook over the interprocessor bus ([doc/BUS.md](doc/BUS.md),
[fpga/kbus](fpga/kbus)). As the host's card it renders the text console,
scans framebuffers (including the original IGD480 graphics mode), blits, and plays
8-voice sound effects plus FM music ([doc/GPU.md](doc/GPU.md),
[fpga/gpu](fpga/gpu)). Its core is a pipelined fork of the OneChipBook's
(decoupled fetch, branch commits, burst refill, 4-word D lines + write buffer) that
shares the same microcode ROM — the record is [doc/PIPELINE.md](doc/PIPELINE.md).
DOOM runs on it ([apps/doom](apps/doom/README.md)); the carrier board that holds it in the
slot is [hw/carrier20k](hw/carrier20k/README.md).

- **[fpga/onechipbook/README.md](fpga/onechipbook/README.md)** —
  what works, the **prerequisites and step-by-step build/flash/SD-card guide**, how to
  simulate, and the host tooling.
- **[fpga/onechipbook/doc/DESIGN.md](fpga/onechipbook/doc/DESIGN.md)**
  — the design + bring-up story (the Kronos instruction-set gap, boot flow, disk
  layout, and how the boot fault was root-caused and fixed).

## The Excelsior OS

Kronos3vm is a software emulator of the Kronos computer; it runs Excelsior iV and
ships with the full OS source, ready for system builds.

- **Sources:** [`excelsior/src`](excelsior/src) — the complete Excelsior iV system
  (kernel `sys/`, firmware `fw/`, shell + utilities, fonts, and user accounts under
  `users/`).
- **Documentation:** [`excelsior/src/doc`](excelsior/src/doc) — the 1988 Excelsior
  manuals (`adm`, `ar1`–`ar3`, `lib`, `pr`, `shell`, `util1`/`util2`). The 1991/92
  manuals that match the sources are [`doc/sys1-4.doc`](doc) and
  [`doc/util.doc`](doc/util.doc) (the full set: `excelsior/src/users/filippov/doc/`).
- **Project docs:** [`doc/ROADMAP.md`](doc/ROADMAP.md) (the status of all work),
  [`doc/KRONOS-EXCELSIOR-HANDBOOK.md`](doc/KRONOS-EXCELSIOR-HANDBOOK.md) (how the OS
  and the boards fit together), [`doc/MIGRATION-RUNBOOK.md`](doc/MIGRATION-RUNBOOK.md).
- **Windows distribution readmes:** `readme.eng.txt`, `readme.rus.txt` (the
  Kronos3vm release text).
- **Disk images:** [`excelsior/xd`](excelsior/xd) — the bootable OS volumes
  (`xd0.dsk` = boot, `xd1.dsk` = system/root).

### Running it under the emulator

The [`vm/int`](vm/int) emulator is the reference oracle the FPGA work is validated
against (a portable CMake/SDL build sits alongside the original Visual Studio project):

```sh
cd vm/int && cmake -B build && cmake --build build
cp ../../excelsior/xd/xd0.dsk ../../excelsior/xd/xd1.dsk /tmp/   # the emulator writes to its disks
./build/kronos_vm /tmp/xd0.dsk /tmp/xd1.dsk
```

Always boot copies: the emulator opens every image read-write, so running it on the
tracked `excelsior/xd/*.dsk` changes them in git.

At the `user:` prompt, log in as **`sys`** — you'll get a shell prompt like
`17:12 sys !` (the time, the current directory, and `!`). Type `ls` to look around.

### Using the OS

The Excelsior command interface is Unix-like:

- **`ls`**, **`cd`**, **`cp`**, **`rm`**, **`ln`**, **`cat`** — the familiar file utilities.
- **`kc`** — a Norton-Commander-style file manager (more convenient than raw `ls`/`cd`).
- **`ex`** — the text editor.
- **`mx`** — the Modula-2 compiler (the docs call it `m2`, which is now outdated).
- Executables are `.cod` files — **run one by typing its name without the extension**.
  Scripts have the `.@` or `.sh` extension.
- Most utilities print usage with the `-h` switch.

## The Kronos C toolchain

[`toolchain/pcc/`](toolchain/pcc) is the Kronos **pcc** C compiler, cross-built on Linux
and emitting Kronos `.cod`. It self-hosts: a C program can be compiled entirely on the
Excelsior OS (cpp → p_code → [aopt →] a_asm → lnk; on the host the same compiler runs
as cpp → pcc → asm → clink) and the resulting `.cod` loads and runs.
[`toolchain/pcc/ktool/scripts/`](toolchain/pcc/ktool/scripts) holds the July (legacy `/usr1/c`) driver scripts and a
two-file example, with Excelsior RS line ends — do not convert them to LF. The
optimized worlds' scripts are generated by `toolchain/pcc/rt2/mkvol2.py` and
`rt3/mkvol3.py`, and `toolchain/pcc/ktool/` packages the compiler + runtime + headers
into an SD volume.

## Repository map

Upstream's tree (`excelsior/`, `vm/`, `misc/`, `full-kronos.zip`, the readmes) stays
where it was; everything this fork adds lives in its own top-level directories.

```
excelsior/            Excelsior OS sources (src/), 1988 docs (src/doc/), disk images (xd/)   [upstream]
vm/                                                                                       [upstream]
  int/                Kronos3vm emulator: SourceCode/ (VS) + src/ (portable CMake/SDL) + tools/
  vhdl/5.0/           the vendor-neutral Kronos core + the Xilinx Spartan-3 reference boards
  xdu/, client/       disk / client utilities
fpga/                 the FPGA machines
  onechipbook/        the OneChipBook (Cyclone EP1C12): the host workstation
  tang20k/            the Tang Nano 20K (Gowin): the second Kronos + the GPU / sound card
  gpu/                the card's video and sound (card/), the host's video_in / audio_in (host/)
  kbus/               the interprocessor slot bus (rtl/, sim/, bench boards/)
drivers/              Excelsior-side software for that hardware
  bus/                kbusd, kterm, kbnet, TT2KB/SIOkbus, the cards' rc.@ (boot/)
  gpu/                gpud, gputest, snd, igdfirst, pperf ...
  onechipbook/        sleep/sleeptime, rtcset, usbmou, the SLIP/IP tools (ping, dns, tget, wget, ntp)
apps/                 programs ported to / built for Kronos
  doom/               DOOM (linuxdoom-1.10)
  metamath/           Metamath (metamath-exe build harness) + kmm.c, a minimal verifier
  ped/ bmg/ games/ bcad/ launch/   the original graphics software on the card's IGD480 mode
toolchain/pcc/        the Kronos C compiler (K&R pcc 1988 + an ANSI C89 front end), runtimes,
                      the native toolchain worlds (ktool/ = /usr1/c, rt2/ = /usr1/c2, rt3/ = /usr1/c3)
tools/uart/           host <-> board serial tools (console, file transfer, timing)
hw/carrier20k/        KiCad carrier for the 20K
doc/                  ROADMAP, handbook, runbook, BUS / GPU / PIPELINE / CARRIER-WIRING, the 1991/92
                      OS manuals sys1-4.doc / util.doc
misc/                 upstream slide-show GIF                                                [upstream]
.claude/commands/     /roadmap and /direction session prompts
```

## Upstream

- Kronos: <https://kronos.ru/>
- Repo: <https://github.com/leok7v/kronos> (this fork adds the FPGA ports, the slot bus and the GPU / sound card, the C toolchain, networking and DOOM)
