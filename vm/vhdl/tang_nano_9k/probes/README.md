# Isolation probes

Throwaway single-module synthesis runs used to root-cause the phase-0 fit
(see `../doc/DESIGN.md` §4b). Kept because they are the evidence behind the
numbers there, and because re-running one is the fastest way to re-check a
Gowin mapping question.

Run any of them from the project root:

```
cd vm/vhdl/tang_nano_9k
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 \
  ~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh probes/p_dc21.tcl
```

then read `impl/gwsynthesis/*_syn.rpt.html` (Resource Utilization Summary) or
`impl/pnr/*.rpt.txt` for a `run all`. Each run overwrites `impl/`.

| Probe | Question it answered | Result |
|---|---|---|
| `probe_microcode` | Does the 2048x40 microcode ROM infer? | **Yes** — 0 LUT, 5 pROM |
| `p_alu` | Is the ALU expensive on Gowin? | **No** — 732 logic vs 1,800 Cyclone LCs |
| `p_b26` / `p_b32` | Does `BlockRam` infer at a non-power-of-2 width? | **Yes** — 2 BSRAM both |
| `p_bw41` / `p_bw64` | Does it infer wider than Gowin's 32-bit DPB port? | **Yes** — 3 and 4 BSRAM |
| `p_dc21` | 2-way `DataCacheFM` at `address_size=21` | **9,414 logic / 4,244 FF** |
| `p_dc50` | 5.0 direct-mapped cache, same wrapper | **636 logic / 361 FF** |
| `p_cpu` / `p_cpu_big` | Whole CPU | 11,996 logic with the 2-way cache |
| `breakdown` | Whole probe on a larger part, to escape the resource-limit abort | 15,417 logic |
| `p_decpnr` | Is `Decode`'s `stack` the RAM that PnR rejects? | Inconclusive (I/O limit) but confirmed the extraction |
| `p_disk`, `p_dl11` | peripherals, for the budget | small; kept for re-use |

An earlier batch (`p_dc`, `p_ds`, `p_ic`, `p_dec`) was deleted: those used
`DataCache`/`DataStorage`'s **default `address_size = 32`** rather than this
board's 21, so their numbers are inflated and were actively misleading while
hunting the cause. `p_dc21` supersedes them.

The first four are **disproved hypotheses** — each looked like the obvious cause
of the blow-up and each was wrong. They are listed deliberately: the real cause
(the 2-way cache) only became visible after they were ruled out by measurement.
