# Kronos on the Tang Nano 20K

The second Kronos: the Excelsior OS on a Sipeed Tang Nano 20K (Gowin
**GW2AR-LV18QN88C8/I7**, 8 MB SDRAM in the package). The same board is also the
**GPU and sound card** of the OneChipBook ([../onechipbook_kronos](../onechipbook_kronos/README.md))
and **node 1** of the interprocessor bus. It sits on the internal-slot carrier
(`hw/carrier20k/`), is powered from the slot, and boots its own Excelsior from
its microSD card.

Design documents: [doc/GPU.md](../../../doc/GPU.md) (the card), [doc/BUS.md](../../../doc/BUS.md)
(the bus, §5b = the carrier wiring), [doc/PIPELINE.md](../../../doc/PIPELINE.md)
(direction 8: the pipelined front end, closed 2026-12-05), [doc/ROADMAP.md](../../../doc/ROADMAP.md)
directions 4, 6 and 8, [doc/CARRIER-WIRING.md](../../../doc/CARRIER-WIRING.md).

## What is in the flash

| | |
|---|---|
| Image | **d4f**: 57.86 MHz (27 × 15 / 7), direction 8's front end + 4-word D lines + write buffer |
| Build | `CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1 ./build.sh` (reports Fmax 60.42) |
| Real Fmax | passes at 58.5, fails at 59.4 (PLL-only rebuilds, PIPELINE.md §14) |
| Written | 2026-12-04 by hand (`openFPGALoader -f --verify`), cold start proven (7dab042) |
| md5 / backup | `4934e04f…` / `~/dev/kronos-backups/2026-12-04-d4f-soak/` |
| Dhrystone | ~51.4 K (51.0-51.5 K from the flash) |
| DOOM demo1 | 24.55 fps headless; 18.84 fps on the panel with 8-voice effects and FM music |
| Logic | ~92 % of the chip |

Inside it: the Kronos core (20K forks), the split cache, the SDRAM controller,
the SD disk controller, the DL11 console, the soft clock, the perf counters, bus
node 1 (gated by `kbus_alive`), and the card: the host's text console
(`vid_console`), framebuffer scanout incl. the IGD480 mode (`vid_scan`,
`igd_regs`), the bus DMA path (`gpu_dma`), the blitter + text drawer (`gpu_blt`
behind `gpu_arb`), the 8-voice mixer and the sound return in the HS pulse
(`gpu_aud`), and the FM synthesizer (`gpu_fm`).

**The flash rule** (ROADMAP direction 4): the module is powered by the slot and
comes up before the host, so only a bitstream whose every bus output is gated by
`kbus_alive` may go into the flash.

## Build

Gowin EDA **V1.9.9.03** Education. `build.sh` expects `gw_sh` at
`~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh` (override with
`GW_SH=`). It runs with `LD_PRELOAD=libfreetype.so.6`, because `gw_sh` otherwise dies
on a freetype symbol clash.

```sh
./build.sh                 # the DEFAULT: 51.0 MHz, lockstep fetch -- NOT the flash image
./build.sh --sram          # ...and load it to SRAM (lost on power-off)
CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1 ./build.sh   # the flash image
openFPGALoader -b tangnano20k -f --verify impl/pnr/kronos20k.fs   # write it, port closed
```

`--flash` is refused for FETCH/DLINE/WBUF on purpose, so the flash is only ever
written by hand. A flag build copies the top level to `impl/variant/` and edits
its generics, so `src/TangNano20K.vhdl` keeps the 51 MHz defaults. Every run
regenerates the tracked **`src/DataCacheFM_split.vhdl`** from
`src/mk_datacache_split.py`. The committed copy is the default generation, not the
flash's cache, so a flag build leaves the tree dirty: restore that file before
committing.

The build prints LUT/FF/BSRAM use, the reported Fmax and the cpu_clk setup TNS.

### Flags

| Flag | Default | Meaning |
|---|---|---|
| `DWAYS` / `FASTST` / `NOTLB` / `BYTEST` / `DCLEAN` | 2 / 1 / 1 / 1 / 1 | 2-way way-predicted D side, one-cycle stores, no TLB, byte stores, the clean walk (I/O 058h) |
| `FETCH=1` | 0 | the prefetching fetcher (`src/Fetch.vhdl`, PIPELINE §4.1) |
| `FUSE=1` | 0 | + the imm8 fuse (§4.2); implies FETCH |
| `TAKE=1` | 0 | + branch commits, side slot, RAS (§4.3); implies FUSE |
| `BURST=1` | 0 | up to 4-word SDRAM burst refills of fetch misses (§4b); implies FETCH |
| `DLINE=1` | 0 | 4-word data lines: 512 sets × 2 ways × 4 words (§7) |
| `WBUF=1` | 0 | the one-line write buffer for dirty victims (§8); needs DLINE |
| `IWAYS=2` | 1 | 2-way I side, measured a wash (§4.4); SRAM only |
| `NOBYP=1` | 0 | fetch readiness without the landing bypass; a dead end (§12) |
| `CLK_MHZ=` | 51 | 27, 30, 46, 50, 506, 51, 54, 58 (the PLL rows in build.sh) |
| `OC_PER=` | — | overconstrain cpu_clk's SDC period (ns) while the PLL stays put |
| `PSDA` / `CAPADJ` / `VPSDA` | 1010 / 1 / 1110 | SDRAM clock phase (×22.5°, 225°), read capture cycles, PCLK phase (315°) |
| `CACHE=off/noi/wt/noabsorb` | split | bisection caches (`unified` is refused) |
| `MEMTEST` `HANG_REPORT` `PERF_SPLIT` `WRFAKE` | — | debug builds, SRAM only |
| `RPT_PATHS=N` `SDRAM_RPT=1` `SDRAM_IO=1` | — | extra timing reports / SDRAM pin analysis |

### The margin rule

Gowin's timing report is optimistic, and by how much depends on the netlist:
0.6-1.9 MHz on d4f, more than 4 MHz on some DLINE/WBUF placements, which hung.
Builds are deterministic, but the placement scatters about ±1.2 MHz between
netlists that differ only trivially. So a new netlist must report clearly above
its clock (the flash: 60.42 at 57.86) and must pass the 13-run checksummed DOOM
soak (`demo1 -fsum 100`, 50/50 every run) from SRAM before it goes to the flash.

## Loading and the console

- `./console.py` — a two-way console at 57600 (auto-detected port). Use
  `--flash FS` to program SRAM and attach in one process, `--capture N --login sys`
  for scripted runs. **Ctrl-]** quits.
- `./load20k.sh FS` — load into SRAM, log in as `sys`, `cd /usr1/c`. Its serial
  by-id path is hard-coded for one board.
- `openFPGALoader -b tangnano20k -r` reloads from the flash. Use it only with the
  console port closed.

## Memory and I/O map

22-bit word addresses; `rg_io` = FFFFF000h truncates to the I/O page at **3FF000h**.

| Region | Words |
|---|---|
| OS RAM (`RAM_TOP_BLK` 27) | 000000h-1AFFFFh (6912 KB) |
| GPU memory (framebuffers, IGD480 planes at 1F8000h) | 1B0000h-1FFFFFh |
| Bus payload window | 3F4000h |
| I/O page | 3FF000h-3FFFFFh |

| I/O word | Block |
|---|---|
| 000h | legacy console |
| 010h-017h | SD disk controller (io2) |
| 030h-036h | soft clock (`src/soft_clock.vhdl`; kbusd sets the time of day from the host) |
| 050h-057h | perf counters (`src/perf_ctr.vhdl`; DOOM `-perf N`) |
| 058h | the clean walk (DCLEAN) |
| 0E0h-0EFh | bus node 1 (`../kbus/rtl/kbus_regs.vhdl`, the host's layout) |
| 100h-13Fh | the card (`../gpu/card`): scanout, DMA, blitter, TXT_CHAR at 118h, sound at 120h-125h |
| FB8h-FBBh | DL11 console |

## Cache geometry as flashed

- I side: 2048 sets × 1 word, direct-mapped; fetch misses refill with up to
  4-word SDRAM bursts whose tail lands in the fetch unit's slots, not the cache.
- D side: 512 sets × 2 ways × 4-word lines (4096 words), way-predicted, write-back
  with a one-line write buffer, byte stores, the clean walk, no TLB.
- Coherence for code loaded as data: a store that hits an I line is written
  through; an I refill looks in the D cache first (see `mk_datacache_split.py`).

## Clocks

- CPU: PLL from 27 MHz, `27 × (FBDIV+1) / (IDIV+1)`. The default 51.0; the flash
  57.86. Nothing between 51.0 and 54.0 can be made.
- SDRAM: device clock = CLKOUTP at 225° (`SDRAM_PSDA` 1010), `SDRAM_CAP_ADJ` 1.
  The SiP pins have no I/O registers.
- Video: a second PLL, 64.8 MHz pixel clock, PCLK sent at 315° (VPSDA 1110).

## Sources

| From | Files |
|---|---|
| here, `src/` | `TangNano20K.vhdl` (top), 20K forks `Kronos`, `Decode`, `KronosALU`, `DataStorage`, `BlockRam`, `DistrRam`; `Fetch.vhdl`; `sdram20k.vhdl`; `soft_clock`, `perf_ctr`, `disk_report`, `hang_report`, `mem_bist`; the cache generators `mk_datacache_dm.py` → `mk_datacache_split.py` → `DataCacheFM_split.vhdl` |
| `../onechipbook_kronos/src` | `KronosTypes`, **`Microcode.vhdl` + `Kronos.mkas` (shared — never edit without the OneChipBook)**, `sd_reader`, `sd_disk_controller`, `dl11_console` |
| `../5.0/cpu` | `uCmdBits`, `InstructionCache` (the lockstep fetcher when FETCH=0) |
| `../gpu/card` | `font_rom` `vga_console` `con_rx` `vid_console` `vid_scan` `igd_regs` `gpu_dma` `gpu_blt` `gpu_arb` `gpu_fm` `gpu_aud` |
| `../kbus/rtl` | the bus node (`kbus_*`, incl. `kbus_alive`) |

The file list and its order are in `kronos20k.tcl`. Pins: `tangnano20k.cst`.
Clocks: `kronos20k.sdc`.

## Simulation (GHDL; use `GHDL=ghdl-llvm` — mcode leaks memory)

| Script | What |
|---|---|
| `sim/run_boot_sim.sh` | the whole machine boots: `PART=1` → "Loaded OK"; `FULLIMG=1` = the oracle (kernel mounts root, loads drivers). The flash config: `FULLIMG=1 CLK=58 TAKE=1 BURST=1 DLINE=1 WBUF=1 GOWINRAM=1 GHDL=ghdl-llvm sim/run_boot_sim.sh --stop-time=320ms` (HALT(85h) at ~301 ms) |
| `sim/run_cache_checks.sh` | the generated cache, every flag, both RAM models, mutations that must fail |
| `sim/run_fetch_checks.sh` | the fetch unit vs a scripted port + `check_fuse.py` / `check_take.py` |
| `sim/run_sdram_checks.sh` | `sdram20k` vs the strict model at each clock + negative controls |
| `sim/run_perf_checks.sh`, `sim/run_mem_bist.sh` | perf counters; the SDRAM tester |
| `../onechipbook_kronos/sim/dcol/run_dcol.sh CORE=20k` | DOOM's microcode drawers on the 20K core (`DLINE=1` too) |
| `../onechipbook_kronos/sim/dcol/run_strap.sh` | the S > H trap on the OCB and 20K cores |
| `../onechipbook_kronos/sim/quot/run_quot.sh` | QUOT/REM/shift microcode |
| `../gpu/card/run_*_sim.sh` | the card's blocks |
