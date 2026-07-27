# Generating the PSRAM IP — instructions

> **DONE 2026-07-27.** Generated at
> `src/psram_ip/psram_memory_interface_hs_2ch/`, module
> `PSRAM_Memory_Interface_HS_2CH_Top`. Every setting below came out as planned;
> `psram_param.v` confirms `Memory_Clock = 166`, `DQ_WIDTH = 8`,
> `ADDR_WIDTH = 21`, `Burst_Length = "32_Bytes"` / `burst_num = 8`,
> `Fixed_Latency_Enable = "Fixed"`, `Initial_Latency = 6`, `shift_delay = 232`,
> and the `.ipc` confirms `SIMULATION=false`. Ports match the predicted shape
> exactly: `addr0/1[20:0]`, `wr_data0/1[31:0]`, `rd_data0/1[31:0]`,
> `data_mask0/1[3:0]`, `IO_psram_dq[15:0]`, `O_psram_cs_n[1:0]`.
> **Measured logic cost: 1,062 LUT + 62 ALU + 684 REG + 2 BSRAM** — see
> `DESIGN.md` §4, which it pushes to ~102% of budget, and §8a for the new
> questions the generated files raised.
>
> This document is kept as the record of *why* each option was chosen, and as
> the recipe if the IP ever needs regenerating (most likely to change
> `Burst Mode` after phase 2).

**What this produces:** the Gowin PSRAM memory-interface core that
`psram_controller.vhdl` will wrap, plus the six facts in §4 that the controller
design depends on and that cannot be read out of the encrypted IP source.

**Time:** ~20 minutes, all in the Gowin IDE GUI. The IP generator is a GUI-only
tool (`IDE/ipcore/PSRAM_HS/libPSRAM_HS.so`), so this part cannot be scripted.

**IDE:** `/home/dmitry/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_ide`

---

## 1. Create the project

`File → New → FPGA Design Project`

| Field | Value |
|---|---|
| Name | `psram_probe` |
| Location | `vm/vhdl/tang_nano_9k/psram_probe` |
| Series | GW1NR |
| Device | **GW1NR-9C** |
| Part Number | **GW1NR-LV9QN88PC6/I5** |

The part number must match exactly — the PSRAM IP keys its default timing off
the device, and picking plain `GW1NR-9` instead of the `C` version has bitten
this project before (`tang-nano-9k` memory, on the `.prj` vs `.gprj` mismatch).

## 2. Open the IP generator

`Tools → IP Core Generator` → in the tree, **Hard Module → PSRAM → PSRAM Memory
Interface HS**.

**If you see both `PSRAM Memory Interface HS` and `PSRAM Memory Interface HS
2CH`, pick 2CH first** — see §3.

## 3. RESOLVED (2026-07-27): use 2CH, Dq Width 8, Addr Width 21

Settled by reading the core's port arithmetic in
`IDE/ipcore/PSRAM_HS_2CH/data/PSRAM_TOP.v`, confirmed against the dialog.

**"2CH" means two independent *user* ports, not a wider bus.** The core exposes
`cmd0/cmd_en0/addr0/wr_data0/rd_data0/rd_data_valid0/data_mask0/init_calib0` and
an identical set with suffix `1`, feeding two `psram_memory_interface` instances
that each drive their own x8 die:

```verilog
inout  [2*DQ_WIDTH-1:0] IO_psram_dq;    // 8 + 8  -> dq[15:0]
output [2*CS_WIDTH-1:0] O_psram_cs_n;   // 1 + 1  -> cs_n[1:0]
input  [4*DQ_WIDTH-1:0] wr_data0;       // 32 bits per channel
```

`Dq Width 8` is **per channel** and fixed by the device. With `PSRAM_WIDTH = 8`:
`CS_WIDTH = 1`, `MASK_WIDTH = (4*8)/(8*1) = 4`.

**Address unit — `addr` counts 16-bit words.** The device is 64 Mb = 8 MB across
two dies, so 4 MB per channel. `2^21 = 2,097,152` addresses against 4 MB is
**2 bytes per address**, the native HyperRAM CA granularity. Check:
`2^21 x 2 B x 2 channels = 8 MB`. A 32-bit user beat therefore consumes two
consecutive `addr` values, so the Kronos word address maps to `addr` shifted left
by one, with `addr[0] = 0`.

> This shift is **derived, not measured.** Phase 1 confirms it directly: an
> address-in-address pattern shows the true stride immediately — if consecutive
> `addr` values land 4 bytes apart rather than 2, drop the shift. Do not let this
> reach the CPU unmeasured.

**Why 2CH and not the plain `PSRAM_HS` core.** The 1CH core with Dq Width 16
would drive both dies in lockstep as one flat 8 MB — fewer moving parts, one
address space. It was rejected because `4 * DQ_WIDTH` would then be **64-bit
beats**, making every 32-bit Kronos word half a beat: a mux on every read and
mask placement on every write, permanently, in the hot path. The 2CH core's
**32-bit beat is exactly one Kronos word**, and its 4-bit `data_mask` is exactly
that word's byte enables. (If the 1CH dialog also pins Dq Width at 8 it reaches
only 4 MB and is not an option regardless.)

The cost of two channels is one address bit of routing and ANDing `init_calib0`
with `init_calib1`. Bring-up uses a **linear split** — the top address bit picks
the channel — for a flat 8 MB with trivial decode. Burst-interleaving the two
channels is strictly better for sequential streams and is a phase-4 experiment,
not a bring-up requirement.

## 4. Settings

| Option | Set to | Why |
|---|---|---|
| Memory Type | `W955D8MKY-6I` | the only supported part; `-6` = 166 MHz max |
| Dq Width | **8** | per channel, fixed by the device — see §3 |
| Addr Width | **21** | per channel; 16-bit word address over 4 MB — see §3 |
| Psram Width | 8 | fixed by the IP |
| **Memory Clock** | **166 MHz** | the `-6I` speed grade, i.e. the part's rated max — see below. The dialog's 50–250 range is the IP's, not this die's |
| ~~CLK Ratio~~ | **not offered for this device** | confirmed 2026-07-27: the dialog has no such field, matching `CLKDIV DIV_MODE="2"` in the RTL. User clock is fixed at `memory_clk / 2` = **83 MHz**. Nothing to choose |
| Initial Latency | **6**, greyed out | confirmed fixed by the dialog. 6 memory clocks = 36 ns at 166 MHz; 12 = 72 ns if fixed-latency mode is on |
| **Burst Mode** | **32** bytes | offered: 16/32/64/128. Becomes the burst-buffer line size — 32 B = 8 Kronos words. Reasoning in §4a |
| **Fixed Latency Enable** | **enabled** (if changeable) | with Initial Latency fixed at 6, this is the choice between "always 12 clocks" and "6 normally, 12 on a refresh collision" — i.e. 72 ns vs 36 ns per access. That difference is **~1 CPU cycle at 27 MHz**, so buy the determinism for bring-up and flip it in phase 4 with a measurement in hand |
| Initial Latency | leave default | |
| Drive Strength | leave default | |
| Deep Power Down | **disabled** | |
| Hybrid Sleep Mode | **disabled** | suspend-to-RAM is a later phase |
| Refresh Rate | normal | |
| PASR | disabled | |
| Shift Delay | **leave default** | first thing to sweep if the soak test fails |
| **Simulation** | **UNCHECKED** | the help file is explicit: *"When running the board test must cancel it and generate the IP again."* A sim-mode core will pass in the IDE and fail on the board. |

Generate into `vm/vhdl/tang_nano_9k/src/psram_ip/`.

## 4b. REGENERATE AT 64 BYTES (2026-07-27)

Phase 2 settled this. Regenerate the IP with **Burst Mode = 64**, everything
else unchanged, into the same directory.

The §4a argument for 32 B rested on three points and two of them have now been
measured away:

* *"Latency to the first word is identical at every burst size, so a larger
  burst buys only buffer coverage."* — True, and phase 1 confirmed bursts are
  **critical-word-first**, so 64 B costs nothing in latency to the word the CPU
  waits for.
* *"Channel occupancy — a larger burst holds the channel 4x longer."* — Real,
  but phase 2's boot trace shows it does not bite: 64 B is **1.27x faster**
  than 32 B on real traffic (129 → 102 ns/access with write-combining, 263 →
  248 ns as built).
* *"Flip-flops — a buffer entry is burst-sized registers."* — Still true, and
  now affordable: phase 2 also showed **2 entries is the right count** (1 is
  catastrophic, 3+ add nothing), so 64 B x 2 entries is 1,024 FF of the 6,480
  available, against 2,213 currently used by the whole soak build.

The unmeasured-hit-rate worry that justified caution in §4a is gone: it is
measured now, on 852,180 accesses of a real boot.

## 4a. Burst Mode — why 32 (superseded by §4b)

The dialog offers **16 / 32 / 64 / 128** bytes. At 166 MHz with fixed latency
the fixed overhead per burst is CA 18 ns + latency 72 ns = **90 ns**, and each
4-byte beat is 12 ns (83 MHz user clock):

| Burst | Kronos words | data time | total/burst | ns/byte | 2 buffer entries |
|---|---:|---:|---:|---:|---|
| 16 B | 4 | 48 ns | 138 ns | 8.6 | 256 FF (4%) |
| **32 B** | **8** | **96 ns** | **186 ns** | **5.8** | **512 FF (8%)** |
| 64 B | 16 | 192 ns | 282 ns | 4.4 | 1,024 FF (16%) |
| 128 B | 32 | 384 ns | 474 ns | 3.7 | 2,048 FF (32%) |

The ns/byte column argues for 128 and it is **the wrong metric** — bandwidth is
not this design's bottleneck (§2.4 of `DESIGN.md`). Three things push back:

* **Channel occupancy.** Latency to the first word is identical at every burst
  size, so a larger burst buys *only* buffer coverage while holding the channel
  4x longer at 128 B. With a 2-entry buffer and an unmeasured hit rate, a
  poorly-localised miss stream gets much worse rather than better.
* **Flip-flops.** A buffer entry is burst-sized registers. At 64 B and above the
  entries stop fitting (16–32% of the device's 6,480 FF) and must move into
  BSRAM, which costs a cycle on every hit and adds complexity — on a design
  already sitting at ~95% logic (§4 of `DESIGN.md`).
* 32 B is 8 words, the conventional cache-line size, and already an **8x** step
  up from Kronos's current one-word line. Room to be wrong in either direction.

Regeneration is a ~5-minute GUI trip, and phase 2's gate — burst-buffer hit rate
on a replayed access trace — is exactly the measurement that decides whether 64
is worth it.

> **RESOLVED 2026-07-27 — a burst starts at `addr`.** Reading at address 4
> inside a burst written at 0 returns `00050004` (halfwords 4,5) and at address
> 8 returns `00090008`. So **critical-word-first comes for free** and burst size
> costs nothing in latency to the word the CPU is waiting for.
>
> That removes the worst objection to the larger sizes. The case for 32 B is now
> purely channel occupancy and flip-flop cost, both of which still hold — but
> **64 B is a live option for phase 2**, not a dead one, and worth revisiting
> once the burst-buffer hit rate is known.

## 5. What to send me

Four things, and then I can write `psram_controller.vhdl`:

1. **The generated wrapper file** — `*_TOP.v` or `psram_ip.v` in the output
   directory. This has the concrete port list with real widths, which is what I
   actually design against.
2. **The generated `.ipc` file** (the IP's saved configuration) — it records every
   option you chose.
3. **The parameter file** if one is emitted (`psram_param.v` or similar) — it
   carries `ADDR_WIDTH`, `BURST_MODE`, `BURST_NUM`, `MASK_WIDTH`.
4. **Answers to these**, which the dialog shows but the files may not:
   - What `CLK Ratio` values were selectable, and what user clock does the IP
     report for a 166 MHz memory clock?
   - What `Burst Mode` values were selectable? (This sets the burst-buffer line
     size: at 32-bit beats, a 32-byte burst is **8 Kronos words**, 16 bytes is 4.)

Just running `ls -R` over the output directory and pasting it, plus the `*_TOP.v`,
covers most of this. §3 already answered the core choice and the address unit.

## 6. Then: the fit check (phase 0)

Once the IP exists I can drive the rest from the CLI (`gw_sh`), but it needs one
GUI step too — adding the sources to the project. Either add them in the IDE
(`Project → Add Files`: the generated IP, plus `vm/vhdl/5.0/cpu/*.vhdl` and the
vendor-neutral files from `vm/vhdl/onechipbook_kronos/src/`), or just tell me and
I will write the `.prj` filelist directly — per the `tang-nano-9k` memory, the
generated `impl/gwsynthesis/*.prj` **is the source of truth** for what actually
gets compiled, and it can silently diverge from the `.gprj` when the IDE is
stale. That divergence has already cost this project one debugging cycle.

The phase-0 gate is a number: total **Logic** in
`impl/pnr/psram_probe.rpt.txt` against the 8,640 budget. See `doc/DESIGN.md` §4
for what it has to fit under and what gets cut if it does not.

---

## Notes

**Why 166 MHz and not something else in the 50–250 range.** Three reasons, and
the middle one is the one that is easy to get backwards:

* **250 is out of spec.** The range is the IP's, shared across every device it
  supports. This die is `W955D8MKY-**6I**` — a 6 ns part, so 166 MHz. Higher is
  overclocking, which is a bad bet for a machine that has to boot an OS at
  temperature.
* **Lower is worse, not safer.** The CA phase and initial latency are counted in
  **memory clocks**, so halving the clock doubles miss latency in nanoseconds.
  Kronos has a one-word cache line, so the CPU stalls on the *first* word of
  every miss — this design is latency-bound, not bandwidth-bound. 166 MHz is
  simultaneously the rated maximum and the latency-optimal choice.
* **It is what Gowin validates.** The help text says the delay defaults are
  "optimized for embedded devices"; if they are tuned at a particular frequency,
  a deviation shows up as a calibration failure that looks like a hardware bug.

There is one tempting configuration to *not* chase yet: a 108 MHz memory clock
would put the user side near the board oscillator and could remove the clock
crossing. It does not survive contact with the RTL — `CLKDIV DIV_MODE="2"` fixes
the user clock at `memory_clk / 2`, so 27 MHz would need a 54 MHz memory clock,
which is at the very bottom of the range and roughly triples miss latency. The
CDC is mandatory; the controller is written with it either way.

**The IP body is encrypted** (`psram_code.v` is `pragma protect`-ed base64), so
GHDL will never simulate it. Everything we verify in sim will be against a
behavioural model of the *user-side contract only*. That model is worth nothing
unless it is hardened — an unhardened one "would have accepted ANY version" of
the open-row SDRAM change (`sdram-open-row`). The real acceptance gate for the
PHY is the 8 MB hardware soak test in `doc/DESIGN.md` §7 phase 1, which is why
that phase exists and why it comes before the CPU.
