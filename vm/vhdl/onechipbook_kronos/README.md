# Kronos on the OneChipBook (Altera Cyclone EP1C12)

Port of the Kronos CPU to the OneChipBook 1.2 (Altera Cyclone **EP1C12**, 32 MB
SDRAM, 1024×768 VGA, PS/2 keyboard, SD). Goal: boot the real Excelsior OS and run
it as an interactive workstation — the 32 MB SDRAM clears the RAM wall that capped
the Tang Nano 9K.

## Status — core port (this stage)

The **vendor-neutral Kronos core** (CPU + 4-way caches + 80 Kbit microcode ROM) is
ported to Altera and proven to boot in simulation. What changed vs. the Xilinx/
Gowin builds:

| Piece | Xilinx/Gowin | OneChipBook (Altera) |
|-------|--------------|----------------------|
| Microcode ROM (2048×40) | inferred | **unchanged** — inferred, maps to M4K |
| `BlockRam` (4× in cache) | `RAMB16_S36_S36` primitive | **inferred** dual-port → M4K ([src/BlockRam.vhdl](src/BlockRam.vhdl)) |
| `DistrRam` (4× in stack) | `RAM16X1D` primitive | **inferred** → LUT/MLAB ([src/DistrRam.vhdl](src/DistrRam.vhdl)) |
| Boot image into RAM | Gowin: boot-copy FSM (no init) | **direct RAM init** — Quartus honours it |
| `trace` (textio) | `true` | `false` for synthesis ([src/KronosTypes.vhdl](src/KronosTypes.vhdl)) |
| Clock | DCM / Gowin rPLL | altpll *(added with the board)* |

The one inferred memory file is shared by **both** Quartus (M4K) and GHDL (sim).

## Build (Quartus)

The EP1C12 is the *original* Cyclone — supported only up to **Quartus II 11.0sp1**
(removed in 11.1; note 13.0sp1 is the last for Cyclone *II*, not I). Not modern
Quartus Prime. Open [kronos_onechip.qpf](kronos_onechip.qpf), then Compile. This
synthesises [OneChipKronos](src/OneChipKronos.vhdl) — Kronos + caches + microcode +
a 1024-word init'd bring-up RAM holding the stub booter — to confirm the core
**fits the EP1C12** and meets timing.

Device is `EP1C12Q240C8` (Quartus 11.0 has no "N" suffix; C8 = slowest/safest grade).
Pins are set from the board schematic — see [ONECHIPBOOK_PINOUT.md](ONECHIPBOOK_PINOUT.md).

### Installing Quartus 11.0 on a modern Linux

The 2011 32-bit installer crashes on modern distros ("ImportError: No module named
_md5"). [tools/install_quartus11_linux.sh](tools/install_quartus11_linux.sh) works
around it (LD_PRELOAD the installer's own OpenSSL 0.9.8 + the system 32-bit zlib,
and call `altera_installer_cmd` directly). The installed tools then run natively —
no workaround needed for `quartus_sh`/`quartus_map`/`quartus_fit`.

### Headless compile (no GUI)

```sh
~/altera/11.0/quartus/bin/quartus_sh --flow compile kronos_onechip
```

### M4K budget (why the bring-up RAM is only 1024 words)

Microcode (~20 M4K) + 4 cache `BlockRam` (~16) + 1024×32 RAM (~8) ≈ 44 of the
EP1C12's 52 M4K. The **real** design moves main memory to external SDRAM, freeing
the internal RAM entirely — so the full design has ample M4K headroom.

## Simulate

```sh
cd sim && bash compile_onechip.sh
# -> *** PASS: ported core booted -- fetched code, wrote '#', halted ***
```

Uses the `*_sim.vhdl` CPU variants (the real `cpu/` files don't compile under GHDL
due to a textio `write()` overload — Quartus is unaffected) plus the **same**
inferred Altera memory the synthesis build uses.

## Next stages (need the board / its schematic)

1. **altpll** clocking (replace the raw clock).
2. **SDRAM controller** — 32 MB main memory on the Wishbone bus (reuse the board's
   OneChipMSX reference core). This is what lets the genuine 2-stage `xd0.dsk`
   loader (needs ≥64 KB) and the full OS fit.
3. **SD boot** — `sd_reader` + `sd_boot_loader` are already written and
   vendor-neutral (see `../tang_nano_kronos`); just reassign pins.
4. **VGA** text console (replace the LED/console latch) + **PS/2** keyboard — first
   interactive I/O. Reuse the OneChipMSX VGA/PS2 controllers.
5. Re-test the **data cache** on Altera silicon (its read-corruption bug was
   Gowin-synthesis-specific; it may work here, or need the same bypass).
