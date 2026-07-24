# Kronos on the OneChipBook (Altera Cyclone EP1C12)

Port of the Kronos CPU **and the real Excelsior OS** to the OneChipBook 1.2 — an
Altera Cyclone **EP1C12** board (2011-era Cyclone I) with 32 MB SDRAM, 1024×768
VGA, a PS/2 port and a microSD slot.

It is a working interactive workstation: the board boots the genuine Excelsior iV
OS from the SD card into SDRAM, brings up a VGA text console and a PS/2 keyboard,
lets you log in and run commands, and reads **and writes** the SD card — all on
real silicon. The Kronos C toolchain even self-hosts on it.

## What works (on hardware)

- **Boots the real OS** from microSD into SDRAM (address bus widened to 23 bits →
  up to **31.75 MB** usable; see the RAM-extension notes in the design doc).
- **VGA text console** — 1024×768, 128×50 chars, 8×14 font, ANSI escapes + scrolling.
  The system clock *is* the pixel clock (no separate video PLL needed for text).
- **PS/2 keyboard** — scan-set-2 decoded into the DL11 console receiver.
- **Data cache** — 2-way set-associative, write-back (best ~15 k dhrystones, ≈7×
  the uncached core).
- **microSD** — multi-partition card (MBR): boot + system + a native Excelsior
  sources volume + a FAT16 exchange partition. Reads and writes.
- **Serial console** — bidirectional 3.3 V TTL @ 57600 on the DB9 (see pinout doc).
- **Suspend-to-RAM** sleep mode (SDRAM self-refresh; wake on any PS/2 key).
- **Real-time clock** via the io2 bridge (survives disk access; year/day/time).

Default build config (in [src/OneChipBookM3bTop.vhdl](src/OneChipBookM3bTop.vhdl)):
system PLL on at **25.77 MHz** (`SYS_PLL_ON`, ×6/5 of the 21.477 MHz oscillator)
and suspend enabled (`SUSPEND_EN`). Flip those generics off to fall back to the
21.477 MHz / no-sleep configuration.

## The two buildable projects

| Quartus project | Top entity | Purpose |
|-----------------|------------|---------|
| `kronos_onechip_m3b` | `OneChipBookM3bTop` | **The workstation** — CPU + SDRAM + cache + microcode + `sd_disk_controller` + DL11 console + VGA + PS/2. Boots the OS from SD. |
| `expansion_beacon`   | `expansion_beacon` | Pin-ID beacon for bringing up the Tang Nano 9K video/audio expansion card (see [../tang9k_card/DESIGN.md](../tang9k_card/DESIGN.md)). |

(The earlier M0–M2 bring-up projects — core-fit, SDRAM, and SD diagnostics — were
one-shot scaffolding and have been removed now that M3b subsumes them. They remain
in git history.)

## Build (Quartus)

The EP1C12 is the *original* Cyclone, supported only up to **Quartus II 11.0sp1**
(dropped in 11.1; 13.0sp1 is the last for Cyclone *II*, not I) — not modern Quartus
Prime. Device is `EP1C12Q240C8` (no "N" suffix in 11.0; C8 = slowest/safest grade).
Pins come from the board schematic — see [ONECHIPBOOK_PINOUT.md](ONECHIPBOOK_PINOUT.md).

Headless compile:

```sh
~/altera/11.0/quartus/bin/quartus_sh --flow compile kronos_onechip_m3b
```

**Then build the EPCS configuration image explicitly** — `--flow compile` does *not*
regenerate the serial-flash `.pof`, so a stale image gets flashed if you skip this:

```sh
quartus_cpf -c -d EPCS4 output_files/kronos_onechip_m3b.sof output_files/kronos_onechip_m3b.pof
```

Program the `.pof` to the on-board EPCS with the USB-Blaster, unplug the Blaster,
and power-cycle so the FPGA configures from flash.

### Installing Quartus 11.0 on a modern Linux

The 2011 32-bit installer crashes on modern distros ("ImportError: No module named
_md5"). [tools/install_quartus11_linux.sh](tools/install_quartus11_linux.sh) works
around it (LD_PRELOAD the installer's OpenSSL 0.9.8 + system 32-bit zlib, then call
`altera_installer_cmd` directly). The installed tools run natively afterwards.

## Simulate

```sh
cd sim && bash compile_onechip_m3b.sh          # boots the modelled SD boot chain
bash run_sdram_checks.sh                        # SDRAM controller / suspend checks
```

The sim uses the `*_sim.vhdl` CPU variants (the real `cpu/` files don't compile
under GHDL due to a textio `write()` overload — Quartus is unaffected) plus the same
inferred Altera memory the synthesis build uses.

## Build the SD card

```sh
python3 mkxd.py    ...   # format/populate native Excelsior volumes
python3 mkcard.py  ...   # assemble the multi-partition card image (MBR)
sudo dd if=card.img of=/dev/sdX bs=1M      # write to the microSD
```

`card.img` and the `*.dsk` volume images are build outputs (git-ignored).

## Directory layout

```
src/                 synthesizable VHDL (OneChipBookM3b* top, cache, SDRAM, DL11,
                     VGA console, PS/2, sd_disk_controller, suspend, PLLs, font ROM)
sim/                 GHDL testbenches + compile scripts (m3b boot, SDRAM, suspend)
tools/               host utilities (font ROM gen, column patcher, UART capture,
                     Quartus 11 installer)
os_util/             Excelsior-side Modula sources (sleep/suspend helpers)
mkcard.py, mkxd.py   SD card + Excelsior-volume image builders
*.qpf / *.qsf / *.sdc Quartus projects for the two buildable designs
```

## Design docs

- [M3B_DESIGN.md](M3B_DESIGN.md) — the M3b architecture: the Kronos instruction-set
  gap, VM semantics, boot flow, MBR disk layout, and the bring-up debugging record.
- [ONECHIPBOOK_PINOUT.md](ONECHIPBOOK_PINOUT.md) — authoritative FPGA pin map,
  including the expansion-slot contacts used by the video card.
- [SUSPEND_TO_RAM.md](SUSPEND_TO_RAM.md) — the sleep-mode design (SDRAM self-refresh
  + inactivity sequencer + wake logic).
- [../tang9k_card/DESIGN.md](../tang9k_card/DESIGN.md) — the Tang Nano 9K video/audio
  expansion card intended to run DOOM.
