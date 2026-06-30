# Kronos on Tang Nano 9K — Status

**Last updated:** 2026-06-30
**Status: BOOTING ON HARDWARE (wrapped up).** With the data cache bypassed, the
board runs our bootloader and prints `#booter: too small memory` /
`failed to mount XD0` (LED read-trace confirms: reads P, G, code; writes '#', not
'T'). The root cause was a chain of *hardware-only* bugs the behavioural sim could
not reproduce — the decisive one (#5) being the Gowin-synthesized **data cache**
corrupting CPU read data; bypassing it (every access misses → read straight from
the proven-good RAM) fixed the boot.

**Final wrap-up (2026-06-30):** kept the working print-stub booter, the cache
bypass, the 16 KB RAM expansion, and the out-of-range-reads-return-0 fix.

**Real Excelsior OS boot — investigated, out of reach on the 9K.** The genuine
`xd0.dsk` boot sector is a two-stage loader (entry F=434) that reads the booter +
`SYSTEM.BOOT` from disk and requires ≥64 KB RAM (`word 316`). The 9K's one *hard*
wall is **RAM**: 8 KB, ~58 KB ceiling, vs the 64 KB floor and a far larger OS.
(The disk is *not* a wall — the 9K has a microSD slot; this project just used a
BSRAM stub instead of writing an SD controller. There is also a software blocker:
the genuine boot loops in the warm-restart on the 9K before any disk access.)
→ Boards with bulk external RAM remove this wall and are credible next platforms:
the **Tang Nano 20K** (8 MB SDRAM, least-effort same-Gowin port) and the
**OneChipBook 1.2** (32 MB SDRAM + built-in VGA + PS/2 keyboard — a usable
workstation, at the cost of a cross-vendor Altera port). Full analysis +
head-to-head in [TANG_NANO_20K_ASSESSMENT.md](TANG_NANO_20K_ASSESSMENT.md).

The bootloader logic is correct (verified in simulation). The hardware-only bugs,
in the order they were peeled back:
1. **BootROM.vhdl was missing from the synthesized build** → RAM came up all
   zero (clean-zero register screen). **Fixed** by adding it to the Gowin
   project and re-synthesizing (done 2026-06-29).
2. **The boot copy assumed a 1-cycle ROM read latency, but the real Gowin pROM
   is 2 cycles** → every RAM word landed one address off (`ram[k]=rom[k-1]`),
   corrupting the boot descriptor chain (non-zero garbage screen). **Fixed in
   RTL** with a latency-robust copy.
3. **Same 2-cycle BSRAM latency on the CPU read path**: `ack_mem` was asserted 1
   cycle after the address, but `internal_ram` read data needs 2, so the CPU read
   stale RAM and faulted. **Fixed in RTL** by delaying `ack_mem` one cycle.
   (Robustness fixes #2/#3 are correct but were not the actual blocker.)
4. **Localising the corruption (LED self-tests).** A series of LED diagnostic
   builds proved: the main RAM reads+writes perfectly on hardware (LED1/LED2), so
   the CPU's *cache path* corrupts read data. A read-chain trace then showed the
   RAM bus carries the correct value yet the CPU latches a wrong one — corruption
   on the cache **return** path, not the RAM or the cache storage. (Reimplementing
   `GowinBlockRam` as an inferred BSRAM was tried and abandoned — Gowin can't infer
   a legal `WRITE_MODE` for a true dual-port RAM; the explicit DPB is required and
   is functionally fine.)
5. **THE BLOCKER — the Gowin-synthesized data cache (`DataCacheFM`) corrupts CPU
   reads.** The CPU logic is identical to the reference Tang Nano port and works in
   behavioural sim, so the divergence is purely in how Gowin maps the cache (its
   BSRAM/timing), which behavioural sim can't reproduce. **Fixed** by **bypassing
   the cache**: force `cache_hit0/1 = '0'` so every access misses and reads
   straight from the proven-good RAM (`do_rg_data <= dat_i`). Slower but correct;
   verified in sim and **on hardware** (boots, prints the message). Re-enabling the
   cache later (as an optimisation) would need post-synthesis simulation to find
   the exact Gowin cache bug.
6. **Console printed each char repeatedly** (cosmetic, surfaced once the boot
   actually ran): the LCD console logic wrote every cycle `stb` was held high.
   **Fixed** by firing once per transaction (rising edge of `stb_lcd_text`).

> This file supersedes the earlier `CURRENT_STATUS.md`, `FINDINGS.md`,
> `SOLUTION.md`, `BOOTLOADER_ANALYSIS.md`, and `BOOTLOADER_FIX_SUMMARY.md`
> (all from 2026-02-08/09). Those described an *earlier* design that monitored
> UART writes via `DirectUARTtoLCD` and an Excelsior boot sector that looped on a
> memory test. **That is no longer how the design works** — see "History" below.
> They are removed here; git history retains them.

---

## Current design (as of the 2026-02-28 build)

- **Boot image:** a hand-written minimal bootloader in
  [BootROM.vhdl](vm/vhdl/tang_nano_kronos/src/BootROM.vhdl) (512 words, inferred
  by Gowin as a pROM). It is copied into BRAM at startup, then the CPU runs it.
- **Console:** the CPU writes characters to word address **`0x7F000`**, which the
  top level maps **directly into the LCD text buffer** (no UART serial decoding).
  `0x7F000` is also wired to the `SerialPort` UART for an external TX copy.
- **Boot sequence the bootloader performs:** warm restart (`rs_mode="01"`) reads
  `P=mem[0]=144`, then `G=mem[144]=433`, `F=mem[433]=6`, and begins executing at
  word 6, which is `PUSH32 0x7F000 / PUSH8 char / STW` for each character of:
  `#booter: too small memory\r\nfailed to mount XD0\r\n`, then `PUSH 0; SETM; IDLE`
  (clean halt).

### Memory map (19-bit word address space)

| Range | Peripheral | Decode |
|---|---|---|
| `0x00000`–`0x7DFFF` | Internal RAM (only 8 KB / 2048 words implemented) | `wb_adr(18:11)="00000000"` |
| `0x7EE00` | LED output register (low 6 bits) | `wb_adr(18:8)="11111101110"` |
| `0x7F000` | Console → LCD text buffer **and** UART TX | `wb_adr(18:0)="1111111000000000000"` |
| `0x7F010`–`0x7F01F` | RAM disk controller (16 sectors) | `wb_adr(18:4)="111111100000001"` |
| `0x7F800`–`0x7FBFF` | LCD text buffer (30×16 chars) | `wb_adr(18:10)="111111110"` |

> Note: older docs claim the UART/console is at `0x7E000`. In the current top
> level it is **`0x7F000`** ([TangNano9KBoard.vhdl:1012-1013](vm/vhdl/tang_nano_kronos/src/TangNano9KBoard.vhdl#L1012)).

---

## Verified working (simulation)

Run [sim/tb_boot_copy.vhdl](vm/vhdl/tang_nano_kronos/sim/tb_boot_copy.vhdl) — it
reproduces the exact top-level boot-copy + RAM + CPU path. With the 2026-02-28
sources it produces a **fully correct** run:

```
BOOT: mem[0]=0x90  mem[6]=0x07F00012  mem[144]=433 (G)  mem[433]=6 (F)
CPU released from reset at boot_cycle 513
CPU READ addr=0→144(P)  addr=144→433(G)  addr=433→6(F)  addr=6→0x07F00012
CONSOLE: # b o o t e r :   t o o   s m a l l   m e m o r y CR LF
         f a i l e d   t o   m o u n t   X D 0 CR LF
CPU IDLE at cycle 2629 — bootloader completed!
```

So the BootROM contents, the ROM→BRAM copy state machine, the warm-restart
register restore, the CPU core, and the console path are all **correct**.

### Reproduce
```bash
cd vm/vhdl/tang_nano_kronos/sim
./compile_boot_copy.sh        # builds tb_boot_copy with GHDL
ghdl -r --std=93 -fsynopsys -fexplicit -frelaxed --workdir=work_bc \
     tb_boot_copy --stop-time=8ms --ieee-asserts=disable
```
For a clean report (no per-cycle instruction trace) set
`constant trace : boolean := false;` in
[src/KronosTypes.vhdl](vm/vhdl/tang_nano_kronos/src/KronosTypes.vhdl) before
building; set it back to `true` to see the full PC/register trace.

---

## Root cause #1 (FIXED): BootROM.vhdl was missing from the synthesized build

On the physical board the LCD shows a register/diagnostic dump with **all-zero**
`G`/`F`/`PC` and a repeating column flood — **not** the `failed to mount XD0`
message that simulation produces. Re-flashing the existing `.fs` does **not**
change it (confirmed 2026-06-29). The cause is now pinned down:

**The flashed bitstream was synthesized without `BootROM.vhdl` in the compile
list**, so the `boot_rom_inst` instantiation had no implementation:

- Synthesis log [impl/gwsynthesis/tang_nano_kronos.log](vm/vhdl/tang_nano_kronos/impl/gwsynthesis/tang_nano_kronos.log):
  `WARN (EX4760) : 'bootrom' is not compiled in library 'work'` and
  `WARN (EX4206) : Using initial value for 'boot_rom_data' since it is never assigned`.
- The synthesis filelist [impl/gwsynthesis/tang_nano_kronos.prj](vm/vhdl/tang_nano_kronos/impl/gwsynthesis/tang_nano_kronos.prj)
  lists 23 files; `BootROM.vhdl` is the **only** file in `tang_nano_kronos.gprj`
  that is absent from it.
- Effect: `boot_rom_data` is undriven (reads 0) → the boot copy fills RAM with
  zeros → warm restart reads `P=G=F=PC=0` → the CPU executes all-zero memory,
  faults, and the microcode dumps zeroed registers in a loop. This is exactly
  the clean-zeros screen.

Why it only fails on hardware: the GHDL sim explicitly compiles `BootROM.vhdl`
(see `compile_boot_copy.sh`), so it has the real ROM; the Gowin build did not.

How it happened: `BootROM.vhdl` was added to `tang_nano_kronos.gprj` at 14:44 on
2026-02-28, but the Gowin IDE session that synthesized at 17:00 was started
earlier and used a stale in-memory filelist, regenerating a `.prj` without it.

### Fix

1. In Gowin IDE, **close and re-open the project** (or restart the IDE) so it
   reloads `tang_nano_kronos.gprj` — confirm `BootROM.vhdl` appears in the
   source tree. (It is already in the `.gprj`, listed before `TangNano9KBoard`.)
2. Re-run **Synthesize** and **Place & Route** to regenerate the bitstream.
3. **Verify the new synthesis log no longer contains** `EX4760 'bootrom' is not
   compiled` or `EX4206 ... 'boot_rom_data' ... never assigned`, and that
   `Analyzing ... BootROM.vhdl` is present.
4. Re-flash:
   ```bash
   openFPGALoader -b tangnano9k vm/vhdl/tang_nano_kronos/impl/pnr/tang_nano_kronos.fs
   ```
   Expected on the LCD: `#booter: too small memory` / `failed to mount XD0`,
   then a clean halt (no flood). (After fixing #1 alone, the screen instead
   showed **non-zero garbage** — that is root cause #2 below.)

---

## Root cause #2 (fix in RTL, needs re-synth): boot copy assumed 1-cycle pROM latency

After fixing #1, the board no longer showed clean zeros but a **non-zero
register/garbage flood** — the CPU was reading real-but-misaligned data. Cause:

The boot copy (BootROM pROM → BRAM) was written assuming the ROM returns data
**1 cycle** after the address is presented (true for the GHDL behavioral model).
The **real Gowin pROM has 2-cycle read latency**, so the streaming copy wrote
each ROM word to the wrong RAM address: `ram[k] = rom[k-1]`. That shifts the
process-descriptor chain (`P→G→F`), so warm restart loads garbage registers and
the CPU faults into the microcode dump.

Proven in simulation by wrapping the real ROM in a 2-cycle-latency model
([sim/BootROM2cyc.vhdl](vm/vhdl/tang_nano_kronos/sim/BootROM2cyc.vhdl),
[sim/tb_boot_copy_2cyc.vhdl](vm/vhdl/tang_nano_kronos/sim/tb_boot_copy_2cyc.vhdl)):

| ROM read latency | boot copy result | console |
|---|---|---|
| 1 cycle (behavioral) | correct | message + clean halt |
| 2 cycle (Gowin-like), OLD copy | `ram[k]=rom[k-1]`, G=0 | nothing, CPU faults |
| 2 cycle, NEW latency-robust copy | correct (`mem[6]=0x07F00012`, G=433, F=6) | message + clean halt |

### Fix (in RTL — [TangNano9KBoard.vhdl](vm/vhdl/tang_nano_kronos/src/TangNano9KBoard.vhdl) boot FSM)
The copy no longer assumes a fixed latency: it holds each ROM address for
`SETTLE_CYCLES` (=3, ≥ any BSRAM latency), then latches `boot_rom_data` into
`boot_data_hold` and writes that. Verified correct in sim at **both** 1- and
2-cycle latency.

---

## Root cause #3 (fix in RTL, needs re-synth): CPU read path had the same latency bug

Fixing #2 changed *nothing* on the board — the same garbage persisted. That was
the key clue: the failure is **insensitive to how RAM is written**, so the
problem is the **read** side. `internal_ram` is a Gowin BSRAM with 2-cycle read
latency, but `ack_mem` was asserted only 1 cycle after the address, so the CPU
sampled the bus a cycle early and read **stale RAM** on every access → it loads
garbage registers and faults, no matter what the RAM actually contains.

Proven in sim by modeling `internal_ram` with a 2-cycle read
([sim/tb_boot_copy_ram2.vhdl](vm/vhdl/tang_nano_kronos/sim/tb_boot_copy_ram2.vhdl)):

| RAM read latency | ack timing | result |
|---|---|---|
| 1 cycle | 1 cycle (orig) | message + clean halt |
| 1 cycle | 2 cycle (delayed) | message + clean halt |
| **2 cycle** | **1 cycle** | **CPU reads stale data, faults (the hardware bug)** |
| 2 cycle | 2 cycle (delayed) | message + clean halt |

### Fix
Delay `ack_mem` one cycle (assert only after `stb_mem` has been high two cycles)
so the read data is valid whatever the BSRAM latency. Verified correct in sim for
all four combinations above — safe at 1-cycle, fixes 2-cycle.

> #2 and #3 are the **same underlying fact** — Gowin BSRAM/pROM has 2-cycle read
> latency, not the 1 cycle a behavioral `q <= mem(addr)` implies — biting both
> the boot-copy write path and the CPU read path. Both are now latency-robust.
> **Re-synthesize and reflash to apply.**

### Secondary cleanups (after the fix works)
- Add an SDC timing constraint for the 27 MHz clock (P&R report currently shows
  `Timing Constraints File: ---`).
- The unused legacy modules (`DirectUARTtoLCD`, `UARTtoLCD`, `UARTDiagnostic`,
  `TextScroller`) are still in the `.gprj`; they can be removed to speed builds.

---

## History (for context, not current)

- **Pre-2026-02:** ran the real Excelsior `xd0.dsk` boot sector. It looped on a
  memory test probing `0x01000000` (16 MB) that doesn't exist on 8 KB of BRAM —
  hence the earlier "infinite loop" analysis docs.
- **Early 2026-02:** console was captured by monitoring UART bus writes
  (`DirectUARTtoLCD`) and by serial decoding (`UARTtoLCD`). Both were abandoned —
  console is now mapped straight to the LCD buffer.
- **2026-02-28:** replaced the Excelsior boot sector with the minimal `BootROM`
  bootloader above and added `tb_boot_copy` to verify the copy pipeline.

Legacy/unused modules still in `src/` (kept for reference): `DirectUARTtoLCD`,
`UARTtoLCD`, `UARTDiagnostic`, `TextScroller`, `UARTTestPattern`, `SimpleLEDTest`.

## Git

All Tang Nano work was previously untracked; it is now committed on branch
`tang-nano-9k-port`. Gowin `impl/` build output, GHDL `work/`, large `sim_*.txt`
logs, and `flash_complete.bin` are git-ignored (regenerable).
