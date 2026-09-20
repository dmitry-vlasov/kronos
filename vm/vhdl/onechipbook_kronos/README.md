# Kronos on the OneChipBook (Altera Cyclone EP1C12)

Port of the Kronos CPU **and the real Excelsior OS** to the OneChipBook 1.2 — a
retro-style FPGA workstation ([OneChipBook-12 by 8086YES!](https://www.tindie.com/products/cycle/onechipbook-12-a-fpga-development-platform-2/))
built around an Altera Cyclone **EP1C12** (2011-era Cyclone I) with 32 MB SDRAM,
1024×768 VGA, a PS/2 port and a SD slot.

It is a working interactive workstation: the board boots the genuine Excelsior iV
OS from the SD card into SDRAM, brings up a VGA text console and a PS/2 keyboard,
lets you log in and run commands, and reads **and writes** the SD card — all on
real silicon. The Kronos C toolchain even self-hosts on it.

## What works (on hardware)

- **Boots the real OS** from SD into SDRAM (address bus widened to 23 bits →
  up to **31.75 MB** usable; see the RAM-extension notes in the design doc).
- **VGA text console** — 1024×768, 128×50 chars, 8×14 font, ANSI escapes + scrolling.
  The system clock *is* the pixel clock (no separate video PLL needed for text).
- **PS/2 keyboard** — scan-set-2 decoded into the DL11 console receiver.
- **Data cache** — 2-way set-associative, write-back (best ~15 k dhrystones, ≈7×
  the uncached core).
- **SD** — multi-partition card (MBR): boot + system + a native Excelsior
  sources volume + a FAT16 exchange partition. Reads and writes.
- **Serial console** — bidirectional 3.3 V TTL @ 57600 on the DB9 (see pinout doc).
- **Suspend-to-RAM** sleep mode (SDRAM self-refresh; wake on any PS/2 key).
- **Real-time clock** — a DS3231 on I²C (FPGA 8/11) polled in fabric and fed
  straight into the io2 `gettime` the OS already calls on every disk access, so
  the machine finally knows the date **with no software change at all**. With no
  module fitted it falls back to the old fixed date and free-running clock.
  Kept ten years behind real time on purpose — see the 2017 ceiling below.

Default build config (in [src/OneChipBookTop.vhdl](src/OneChipBookTop.vhdl)):
system PLL on at **25.77 MHz** (`SYS_PLL_ON`, ×6/5 of the 21.477 MHz oscillator)
and suspend enabled (`SUSPEND_EN`). Flip those generics off to fall back to the
21.477 MHz / no-sleep configuration.

## Performance

The write-back data cache is what makes the OneChipBook usable — it took Dhrystone from
**2,157 to ~15,000 runs/s, about 7×**. Getting there was hard-won:

| Configuration | Dhrystones/s |
|---------------|--------------|
| No cache (SDRAM on every access) | 2,157 |
| Write-back, **direct-mapped** | ~10,700 best — but **8,700–12,200** run-to-run |
| Write-back, **2-way** set-associative | ~12,200 (run-to-run spread cut from 29% → 10%) |
| 2-way @ **25.77 MHz** (×6/5 PLL) | **14,976 mean, 15,060 best** (16 runs) ≈ **7×** |

The wild direct-mapped spread was **conflict misses, not measurement noise** —
performance tracked the miss count exactly, jumping in discrete steps. Only once
associativity tamed the misses did the clock bump pay off cleanly. (Lesson learned the
hard way: take ≥8 runs before trusting any single Dhrystone number on this machine.)

## The buildable projects

| Quartus project | Top entity | Purpose |
|-----------------|------------|---------|
| `kronos_onechip` | `OneChipBookTop` | **The workstation** — CPU + SDRAM + cache + microcode + `sd_disk_controller` + DL11 console + VGA + PS/2. Boots the OS from SD. |
| `expansion_beacon`   | `expansion_beacon` | Expansion-slot pin-ID beacon — transmits each expansion-slot contact's FPGA pin number over UART to map the connector. |
| `esp_bridge`         | `esp_bridge`       | Wires the console DB9 straight through to the ESP-01S in the board's factory socket `P15` (FPGA 236/237), so the host talks to the WiFi module with no baud rate or protocol in between. How FPGA 236 = ESP RXD was established. |
| `vga_probe`          | `vga_probe`        | **VGA test pattern with nothing behind it** — the console's exact 1024x768@60 timing, no CPU/SDRAM/text RAM/font ROM, 105 LE. DIP SW1-3 pick the pattern; all open = full black, where every RGB pin is static and the FPGA cannot be the source of any noise you see. Built to tell a bad cable or a noisy 3.3 V rail apart from a video-logic fault. |
| `rtc_probe`          | `rtc_probe`        | DS3231 RTC bring-up probe — powers the module from an FPGA pin, bit-bangs I²C, and reports the registers, decoded time and temperature on the console DB9 at 57600. Sim: `sim/tb_rtc_probe.vhdl`. |

(The earlier bring-up projects — core-fit, SDRAM, and SD diagnostics — were
one-shot scaffolding and have been removed now that the full design subsumes them.
They remain in git history.)

## Prerequisites

- **Quartus II 11.0sp1** — the last Quartus that supports the original Cyclone
  (EP1C12). Install it on a modern Linux with
  [tools/install_quartus11_linux.sh](tools/install_quartus11_linux.sh).
- **A USB-Blaster** (or clone) — to program the on-board EPCS serial flash.
- **A SD card** — holds the OS and disk images.
- **Python 3** — for the SD-card / volume builders (`mkxd.py`, `mkcard.py`) and the
  `tools/` scripts.
- **GHDL** — optional, for running the simulation before you flash.

## Quick start — build a Kronos workstation

From a fresh checkout to a booting board (paths are relative to this directory):

1. **Install Quartus 11.0** (once):
   ```sh
   bash tools/install_quartus11_linux.sh
   ```
2. **Build the bitstream, then the EPCS flash image** (the second step is required —
   `--flow compile` does *not* regenerate the `.pof`):
   ```sh
   ~/altera/11.0/quartus/bin/quartus_sh --flow compile kronos_onechip
   quartus_cpf -c -d EPCS4 output_files/kronos_onechip.sof output_files/kronos_onechip.pof
   ```
3. **Flash it** to the on-board EPCS in Active Serial mode, then unplug the Blaster
   and power-cycle so the FPGA configures from flash:
   ```sh
   ~/altera/11.0/quartus/bin/quartus_pgm -c USB-Blaster -m AS \
       -o "P;output_files/kronos_onechip.pof"
   ```
   Steps 2 and 3 together are `bash tools/flash.sh kronos_onechip`.
4. **Build the SD** from the ready-made boot + system volumes (add `--xd2` with a
   sources volume if you want the Excelsior sources on the card — see *Build the SD
   card* below):
   ```sh
   python3 mkcard.py --xd0 ../../../excelsior/xd/xd0.dsk \
                     --xd1 ../../../excelsior/xd/xd1.dsk --out card.img
   sudo dd if=card.img of=/dev/sdX bs=1M      # /dev/sdX = your card, double-check it!
   ```
5. **Boot:** insert the SD and power on. At the `username:` prompt type **`sys`**
   and you are logged in to the Excelsior shell.

Recommended before flashing: run the simulation (see [Simulate](#simulate)) to confirm
the build boots to *"Loaded OK"*. The sections below detail each step.

## Build (Quartus)

The EP1C12 is the *original* Cyclone, supported only up to **Quartus II 11.0sp1**
(dropped in 11.1; 13.0sp1 is the last for Cyclone *II*, not I) — not modern Quartus
Prime. Device is `EP1C12Q240C8` (no "N" suffix in 11.0; C8 = slowest/safest grade).
Pins come from the board schematic — see [doc/ONECHIPBOOK_PINOUT.md](doc/ONECHIPBOOK_PINOUT.md).

Headless compile:

```sh
~/altera/11.0/quartus/bin/quartus_sh --flow compile kronos_onechip
```

**Then build the EPCS configuration image explicitly** — `--flow compile` does *not*
regenerate the serial-flash `.pof`, so a stale image gets flashed if you skip this:

```sh
quartus_cpf -c -d EPCS4 output_files/kronos_onechip.sof output_files/kronos_onechip.pof
```

Program the `.pof` to the on-board EPCS in **Active Serial** mode (the EPCS is
reached through the ASP header, not JTAG), then unplug the Blaster and power-cycle
so the FPGA configures from flash:

```sh
~/altera/11.0/quartus/bin/quartus_pgm -c USB-Blaster -m AS \
    -o "P;output_files/kronos_onechip.pof"
```

`~/altera/11.0/quartus/bin/quartus_pgm -l` lists the attached cables if
`USB-Blaster` is not the right name. **`bash tools/flash.sh <project>` does the
compile, the `quartus_cpf` step and the programming in one go** — use it to swap
between `kronos_onechip` and a bring-up project like `rtc_probe` without
forgetting the `.pof` regeneration.

## The clock

The board has no RTC of its own, so the OS booted at its 1986 epoch — and stayed
there, because `XD.m` calls `gettime` and `set_time` on **every** disk operation
and re-planted the epoch each time. A DS3231 soldered inside the case (SDA =
FPGA 11, SCL = FPGA 8, 3.3 V off the `P15` socket) now answers that call:
[src/i2c_rtc.vhdl](src/i2c_rtc.vhdl) polls it once a second and
[src/sd_disk_controller.vhdl](src/sd_disk_controller.vhdl) hands the reading back
through the same six words. The OS is never told the RTC exists.

**Until 2026-09-12 the RTC was deliberately set ten years slow.** The `Time`
module statically linked into the Feb-2001 world's `XD` rejected any year past
**2017**; `pack()` then returned -1 and `set_time(-1)` dropped the machine back
to 1986 — exactly the bug this is meant to fix. So `i2c_rtc` refused to report
anything outside 1986..2017 (it drops `valid`, and the controller falls back to
its fixed date), and there is deliberately **no year fudge anywhere in the RTL**.
Since the board runs the December-2025 world (`Time` with `LAST_YEAR = 2053`,
see `doc/MIGRATION-RUNBOOK.md`), `i2c_rtc`'s `YEAR_MAX` is 2053: build and flash,
then set the true date once with `rtcset` (`os_util/rtcset.m`, also 1986..2053).
The year is read as 2000 + BCD, so 2000..2053 are the usable values.

`valid` is the load-bearing signal: it is asserted only when the device ACKed
*and* every field decodes to a date the shipped `Time.pack` will accept. Anything
else — no module, a dead battery, a bus error — leaves the board behaving exactly
as it did before the RTC existed. `sim/tb_i2c_rtc.vhdl` tests all three cases and
`sim/tb_gettime.vhdl` tests what the OS actually sees.

## Simulate

```sh
cd sim && bash compile_onechip.sh          # boots the modelled SD boot chain
bash run_sdram_checks.sh                        # SDRAM controller / suspend checks
bash run_sd_checks.sh                           # SD reader: strict card, mutants, io2 (~3 min)

# unit benches (GHDL, VHDL-93 + synopsys packages)
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
ghdl -a $STD ../src/i2c_rtc.vhdl ds3231_model.vhdl tb_i2c_rtc.vhdl
ghdl -e $STD tb_i2c_rtc
ghdl -r $STD tb_i2c_rtc --stop-time=3ms                     # RTC present, 2016
ghdl -r $STD tb_i2c_rtc -gYEAR_BCD=16#26# --stop-time=3ms    # date out of range
ghdl -r $STD tb_i2c_rtc -gSLAVE_PRESENT=false --stop-time=3ms  # no module fitted
ghdl -a $STD ../src/sd_reader.vhdl ../src/sd_disk_controller.vhdl \
             sd_model_xd0.vhdl tb_gettime.vhdl tb_rtc_gettime.vhdl
ghdl -e $STD tb_gettime && ghdl -r $STD tb_gettime --stop-time=200ms
ghdl -e $STD tb_rtc_gettime && ghdl -r $STD tb_rtc_gettime --stop-time=200ms
```

`tb_gettime` drives the `rtc_*` port by hand (fallback date, running clock, the
RTC taking over, and the module going away); `tb_rtc_gettime` runs the whole
chain — DS3231 model → `i2c_rtc` → `sd_disk_controller` → io2 `gettime` — with
nothing forced, which is what catches a mis-wired calendar.

The sim uses the `*_sim.vhdl` CPU variants (the real `cpu/` files don't compile
under GHDL due to a textio `write()` overload — Quartus is unaffected) plus the same
inferred Altera memory the synthesis build uses.

## Build the SD card

The ready-made boot (`xd0.dsk`) and system (`xd1.dsk`) volumes live in
[`excelsior/xd`](../../../excelsior/xd). `mkcard.py` assembles them into one
partitioned image; `mkxd.py` builds extra native Excelsior volumes if you want them.

```sh
# minimal: boot + system only
python3 mkcard.py --xd0 ../../../excelsior/xd/xd0.dsk \
                  --xd1 ../../../excelsior/xd/xd1.dsk --out card.img

# optional: also carry the Excelsior sources as a third volume (unit 2)
python3 mkxd.py create src.dsk --size-mb 128 --label src
python3 mkxd.py import src.dsk ../../../excelsior/src
python3 mkcard.py --xd0 ../../../excelsior/xd/xd0.dsk \
                  --xd1 ../../../excelsior/xd/xd1.dsk --xd2 src.dsk --out card.img

sudo dd if=card.img of=/dev/sdX bs=1M      # write to the SD (check /dev/sdX!)
```

`mkcard.py` also lays down a FAT16 exchange partition (`--fat-mb`, default 64) so you
can move files between the board and a PC. `card.img` and the `*.dsk` volume images are
build outputs (git-ignored).

## Tooling

Host-side scripts for building, flashing, and driving the port:

| Script | Purpose |
|--------|---------|
| `mkxd.py` | Create and populate native Excelsior (XD) filesystem volumes host-side (the OS's own on-disk format). |
| `mkcard.py` | Assemble the partitioned SD image (MBR: boot + system + sources + FAT) from the XD volumes. |
| `tools/gen_font_rom.py` | Generate [`src/font_rom.vhdl`](src/font_rom.vhdl), the 8×14 text-console font ROM. |
| `tools/patch_columns.py` | Patch the terminal column constant (`tt_reset`) in a compiled `.cod` so the console uses all 128 columns (the OS ships configured for 80). |
| `tools/uart_capture.py` | Record the board's console stream off the UART, byte-exact (for replay/debugging). |
| `tools/install_quartus11_linux.sh` | Install Quartus II 11.0 on a modern Linux (works around the 2011 32-bit installer crash). |
| `tools/flash.sh` | Build + `quartus_cpf` + program EPCS in one step: `bash tools/flash.sh <project>`. |
| `tools/slip.sh` | `up`/`down`/`status` for the SLIP link to the ESP-01S. **`slattach` and any raw serial tool are mutually exclusive on the one adapter** — always `down` before esptool/conread. |
| `tools/esptest.py` | `boot` (watch the ESP8266 ROM banner at 74880) / `ping` (hand-built SLIP-framed ICMP echo, no slattach, no root). The way to test the link without the kernel in the way. |
| `tools/conread.py` | Stream the console: `conread.py 57600` for `rtc_probe`/the OS, `115200` for the ESP through `esp_bridge`. |
| `tools/espwatch.py` | Two-rate ESP sniffer (74880 then 115200). |
| `sim/gen_xd0_dec.py` | Convert `xd0.dsk` (raw SD image) into `xd0.dec` for the sim's `sd_model_xd0`. |
| `sim/gen_mbrtest.py` | Build a tiny partitioned SD image for the MBR-parser testbench (`tb_mbr`). |
| `sim/gen_part_sim.py` | Build a partitioned reproduction image for the OneChipBook boot sim. |
| `os_util/` | Excelsior-side Modula sources (`sleep`, `sleeptime`) for the suspend-to-RAM feature. |

## Directory layout

```
src/                 synthesizable VHDL (OneChipBook* top, cache, SDRAM, DL11,
                     VGA console, PS/2, sd_disk_controller, suspend, PLLs, font ROM)
sim/                 GHDL testbenches + compile scripts (onechip boot, SDRAM, suspend)
tools/               host utilities (font ROM gen, column patcher, UART capture,
                     Quartus 11 installer)
os_util/             Excelsior-side Modula sources (sleep/suspend helpers)
doc/                 design documentation (see below)
mkcard.py, mkxd.py   SD card + Excelsior-volume image builders
*.qpf / *.qsf / *.sdc Quartus projects for the two buildable designs
```

## Design docs

- [doc/DESIGN.md](doc/DESIGN.md) — the OneChipBook architecture: the Kronos
  instruction-set gap, VM semantics, boot flow, MBR disk layout, and the bring-up
  debugging record.
- [doc/ONECHIPBOOK_PINOUT.md](doc/ONECHIPBOOK_PINOUT.md) — authoritative FPGA pin map
  (core I/O, VGA, PS/2, SD, and the expansion-slot contacts).
- [doc/SUSPEND_TO_RAM.md](doc/SUSPEND_TO_RAM.md) — the sleep-mode design (SDRAM
  self-refresh + inactivity sequencer + wake logic).
