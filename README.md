# Kronos on FPGA — booting Excelsior on real silicon

Kronos is a 32-bit stack/RISC CPU designed in Novosibirsk (1984–1991) to run the
Excelsior iV operating system. This repository pairs the upstream **Kronos3vm**
software emulator and the full Excelsior OS sources with a set of **FPGA ports** that
run the same OS on real hardware, plus a resurrected **Kronos C toolchain**.

The headline result of this branch: the **OneChipBook** port boots the genuine
Excelsior OS from an SD card into SDRAM and runs it as an **interactive workstation**
on a 2011-era Altera Cyclone — VGA text console, PS/2 keyboard, SD read/write, a
2-way write-back data cache, and a self-hosting C compiler, all on the FPGA.

## Start here

- **[vm/vhdl/onechipbook_kronos/README.md](vm/vhdl/onechipbook_kronos/README.md)** —
  the OneChipBook port: what works, how to build with Quartus II 11.0, how to
  simulate, and how to build the SD card. This is the flagship.
- **[vm/vhdl/onechipbook_kronos/M3B_DESIGN.md](vm/vhdl/onechipbook_kronos/M3B_DESIGN.md)**
  — the design + bring-up story (the Kronos instruction-set gap, boot flow, disk
  layout, and how the boot fault was root-caused and fixed).

## FPGA ports

| Port | Board / FPGA | Status |
|------|--------------|--------|
| **OneChipBook** ([vm/vhdl/onechipbook_kronos](vm/vhdl/onechipbook_kronos)) | OneChipBook 1.2 — Altera Cyclone EP1C12, 32 MB SDRAM, VGA, PS/2, microSD | **Boots the real OS interactively on hardware.** |
| Tang Nano 9K ([vm/vhdl/tang_nano_kronos](vm/vhdl/tang_nano_kronos)) | Sipeed Tang Nano 9K — Gowin GW1NR-9C, SPI LCD | The origin of the effort; the CPU runs, but the 9K's tiny RAM caps the OS. Superseded by OneChipBook once the RAM wall was hit. See [STATUS.md](STATUS.md). |
| Tang9k video card ([vm/vhdl/tang9k_card](vm/vhdl/tang9k_card)) | Tang Nano 9K as a video/audio expansion card | Design stage — a framebuffer + audio card for the OneChipBook, intended to run DOOM. See its [DESIGN.md](vm/vhdl/tang9k_card/DESIGN.md). |

Why the platform moved from the Tang Nano 9K to the OneChipBook, and what other
boards were considered, is written up in
[TANG_NANO_20K_ASSESSMENT.md](TANG_NANO_20K_ASSESSMENT.md).

The vendor-neutral Kronos core the ports share lives in
[vm/vhdl/5.0](vm/vhdl/5.0); each port keeps its board-specific and
platform-adapted VHDL in its own `src/` (e.g. the OneChipBook's Cyclone-tuned cache
and memory copies) so the shared core is never edited in place.

## Repository map

```
excelsior/            Excelsior OS sources + disk images (upstream)
vm/
  int/                Kronos3vm software emulator (upstream VS project + a ported src/)
  pcc-host/           Kronos C compiler host toolchain (cpp / pcc / a_asm / clink)
  uart/               UART host tools
  xdu/, client/       disk / client utilities (upstream)
  vhdl/
    5.0/              vendor-neutral Kronos core + reference boards
    onechipbook_kronos/   OneChipBook (Cyclone EP1C12) port  ← flagship
    tang_nano_kronos/     Tang Nano 9K (Gowin) port          ← origin
    tang9k_card/          Tang Nano 9K video/audio expansion card design
ctool_scripts/        on-board C-compiler driver scripts
```

## The Kronos C toolchain

`vm/pcc-host/` is the Kronos **pcc** C compiler, cross-built on Linux and emitting
Kronos `.cod`. It self-hosts: a C program can be compiled entirely on the Excelsior
OS (cpp → pcc → a_asm → clink) and the resulting `.cod` loads and runs. The
`ctool_scripts/` are the on-board driver scripts, and `vm/pcc-host/ktool/` packages
the compiler + runtime + headers into an SD volume.

## Upstream

- Kronos: <https://kronos.ru/>
- Repo: <https://github.com/leok7v/kronos> (this fork adds the FPGA ports and C toolchain)

The Kronos3vm release documentation (`readme.eng.txt`, `readme.rus.txt`, and the
`doc/*.pdf` manuals) ships with the distribution ZIP rather than in git.
