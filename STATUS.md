# Kronos on Tang Nano 9K — Status

**Last updated:** 2026-06-29
**Bottom line:** The minimal bootloader is **verified correct in simulation** (it
prints the intended message and halts). The remaining problem is **hardware
bring-up**, not CPU/bootloader logic.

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

## Open issue: hardware shows zeros, not the message

On the physical board the LCD shows a register/diagnostic dump with **all-zero**
`G`/`F`/`PC` and a repeating column flood — **not** the `failed to mount XD0`
message and clean halt that simulation produces. Because the logic is
sim-verified, the cause is at the hardware/bring-up layer. Ranked suspects:

1. **Stale bitstream on the board.** There is exactly one bitstream,
   `impl/pnr/tang_nano_kronos.fs` (2026-02-28), and the screenshot may predate a
   flash with it. **First step: re-flash with the current `.fs` and re-observe.**
   ```bash
   openFPGALoader -b tangnano9k vm/vhdl/tang_nano_kronos/impl/pnr/tang_nano_kronos.fs
   ```
2. **pROM/BSRAM fidelity.** If Gowin infers the BootROM pROM or the single-port
   BRAM with a different read latency than the GHDL behavioral model, the
   boot-copy can land data off-by-one and corrupt the `P→G→F` descriptor chain,
   so the CPU executes garbage and traps into the microcode register dump
   (matching the zeros on screen). Verify by reading back BRAM init / checking
   the synthesis log for how `BootROM` and `internal_ram` were inferred.
3. **No timing constraints.** The P&R report shows `Timing Constraints File: ---`.
   The microcode pROM is large (117 KB source); add an SDC for the 27 MHz clock
   and check for setup violations on the ROM read path.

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
