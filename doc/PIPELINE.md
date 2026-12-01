# PIPELINE.md — Direction 8 Phase 1: the paper design

2026-12-01, draft 1. Inputs: the Phase 0 counters (ROADMAP direction 8),
the microcode dispatch table (Kronos.mkas, `mkas.py -l`), the Decode/Kronos
RTL. No RTL is written by this phase; its gate is at the bottom.

## 1. What the machine already is (and what 2.42 is made of)

The core is ALREADY a 4-stage pipeline — of MICROinstructions: Decode
(µaddress mux + synchronous ROM) → Read (register decode/read) → Exec
(ALU or the cache) → Write, one µword per unstalled clock, a global
`stall`, and a 1-deep µcode speculation (`fall_back`). An M-instruction
costs exactly its µword count. The dispatch is `u_adr = 0x700 + opcode`:
one ROM word per opcode that either IS the instruction or jumps to a
routine.

What the dispatch table says about the hot opcodes (µwords = clocks,
cache hits assumed; verified against Kronos.mkas 2026-12-01):

| Class | µwords | Why |
| --- | --- | --- |
| LI0..LIF, ADD/SUB/compare, COPT | 1 | the dispatch word does it all |
| LLWn / LGWn / LSW0 (loads!) | 1 | `mem_read=n` in the dispatch word |
| SLWn / SSW0 (stores) | 1 | FASTST one-cycle stores |
| LIB, LLA, ENTR (imm8 ops) | 2 | +1 fetch skid: `y_imm8` pops the byte, the next opcode is not at `i_bus` yet |
| JFSC/JBSC not taken | ~4 | dispatch + flag test + eat offset + ret |
| JFSC/JBSC taken | ~5 + refill | `z=rg_pc, return-jump` restarts the byte fetcher; the refill is the I-stall |
| CLn / RTN | ~6–9 + refill | frame regs one µword each + the same fetch restart |
| INC1, LXA, SXW, STORE | 3–5 | read-modify-write / index chains |

So **loads are NOT the cost** (contrary to the assessment's multi-cycle
assumption — a hit load is 1 clock), and the measured dry execute of
2.42 cycles/instruction decomposes, with the measured class counts
(468.3 instr/loop, 1133 execute cycles), roughly as:

| Bucket | cycles/loop | share of execute |
| --- | --- | --- |
| 1 per instruction, the floor | 468 | 41% |
| imm8 fetch skids (LIB 14.1, LLA 6, ENTR 12, …) | ~40 | 4% |
| conditional + unconditional jumps (28.3 + 4) | ~170 | 15% |
| calls + returns (15 CL + 15 RTN) | ~260 | 23% |
| multi-step rest (INC1, SXW, STORE, LXA, MOVE…) | ~120 | 11% |
| (then stalls on top: 7.4% of total cycles) | ~80 | — |

The pipeline project is therefore NOT "overlap the stages" — they
overlap. It is: (a) kill the fetch skids, (b) kill the taken-jump /
call / return restart dance, (c) keep the 1-clock ops at 1 while the
clock rises past the two timing walls. DOOM adds (d): the I-side stalls
(86% of its stall time) — a fetch problem, same unit as (a) and (b).

## 2. The design: a new front end first, the back end second

Two shapes were on the table: evolve the µmachine, or rewrite as a
classic 5-stage with squash-and-refetch. The measurements pick a
sequence that is both: **the new FETCH + DECODE unit is built first and
dropped into the EXISTING verified back end** (Read/Exec/Write stay),
then the back end is rebuilt only where the clock demands it. Every
step lands on silicon trace-identical, like every past win; there is no
big-bang core swap to debug blind.

### 2a. Stage F — the fetch unit (replaces the byte fetcher)

- 32-bit fetch from the I-cache into a 2×32-bit buffer; a length
  decoder (M-code lengths are trivial: opcode ± 1/2/4 literal bytes)
  cracks it into (opcode, literal) pairs, one per clock, literal
  ALIGNED and SIGN/ZERO-EXTENDED at fetch time.
- Kills the +1 imm8 skid (bucket b: LIB/LLA/ENTR/JFSC-offset become part
  of their one issue slot).
- Branch handling IN FETCH: short conditional jumps are
  predicted static — backward taken, forward not taken (dry: JBSC is the
  loop branch, JFSC the if — the common cases both predict right).
  Predicted-taken redirects the fetch immediately: no `return-jump`
  µwords, no fetcher restart, the refill overlaps the redirect.
- A 4-entry return-address stack: CLn pushes the fetch PC, RTN redirects
  from the top in fetch — the ~3-cycle restart+refill disappears from
  the common path.

### 2b. Stage D — direct issue (the microcode becomes the slow lane)

- A hardwired issue table (LUT ROM, ~256 × 44 — NOT block RAM, only 4
  BSRAM are free) maps the hot ~48 opcodes straight to ONE µword-shaped
  issue packet: the same fields the Read stage consumes today
  (x/y/z regs, alu op, mem_read/mem_write, stack ±). The stack pointer
  arithmetic (stk/stk±1/±2) moves here, off the Exec-adjacent path.
- Everything else — string/FP/IO/CX/traps/the SYS drawers — issues a
  "microcode" packet: the EXISTING Decode+Microcode engine runs the
  instruction exactly as today (it stays bit-identical, shared with the
  OCB), then hands back. Dispatch cost unchanged for the tail; the
  drawers keep their measured 41%.
- Condition flags for a predicted branch resolve in Exec; a wrong
  prediction squashes F/D (2 in-flight slots) and refetches: ~3 cycles,
  only on mispredicts instead of every taken jump.
- CL/RTN crack into 2–3 issue packets (save/restore L, S, PC in
  parallel datapaths) instead of 6–9 serial µwords.

### 2c. The commit rule (what "squash" means here)

The back end stays in-order, one packet per clock, and the ONLY
speculation in flight is: (1) a predicted branch not yet resolved, (2)
packets younger than it. Both F/D slots and the not-yet-issued packet
die on a squash; packets already in Read/Exec/Write were PAST the
branch resolution and never speculative. The E-stack pointer copy that
decode advances is restored from the architectural one (which Exec/Write
maintain exactly as today's `stk` process). Memory writes: a store
issues only when its packet is non-speculative — with a 1-deep branch
shadow that means a store waits ≤1 cycle after a branch, which dry's
mix meets for free (stores after compares, not after jumps). I/O space
is never issued under a branch shadow at all. NO store buffer, NO
E-stack rename, NO replay machinery: the D-miss/way-mispredict freeze
stays the back end's global stall exactly as today (measured: 7.4% on
dry — not worth new machinery at this CPI level; revisit at Phase 4's
clock).

### 2d. What this buys (the budget, measured counts)

| Bucket | today | after F+D | saved/loop |
| --- | --- | --- | --- |
| floor | 468 | 468 | — |
| imm8 skids | 40 | 0 | 40 |
| jumps | ~170 | 28.3×1 + ~15% mispredict ×3 ≈ 42 | ~128 |
| calls + returns | ~260 | 30×~2.5 + ENTR 12×1 ≈ 75 (+12 saved in skids) | ~185 |
| multi-step rest | ~120 | ~100 (INC1/SXW/STORE cracked; tail unchanged) | ~20 |
| stalls | ~80 | ~80 | — |
| **total/loop** | **~1213** | **~840** | CPI 2.59 → **~1.79** |

Dry at 51 MHz: ~43.4 K → **~61 K (1.4×)**. With Phase 4's clock (the
walls are untouched by F/D, so 58.8 MHz Fmax stands today; the two wall
fixes from the assessment then target 62–75): **1.7–2.1×** before any
folding. Folding (Phase 5) then fuses the measured pairs — LLWa;LLWb;ADD
and ADD;SLWc are dry's top adjacencies — in the SAME issue table, D
issuing one packet for two opcodes when the pattern and the port budget
allow; target CPI 1.3–1.45, **2.0–2.5× total**. DOOM: bucket (b+c+d)
is 59% of its frame at 3.60 — F/D attacks the same costs plus the
I-stall through the 32-bit fetch; the drawers' 41% rides the clock only.

## 3. Timing and resource gate (the Phase 1 exit)

Levels today: 12–13 at Fmax 58.8–61.6 MHz (cpu_clk), and the fabric
holds 9 levels at 86 MHz on vclk — ~1.0–1.1 ns/level routed. Budgets:

| Stage | new logic | levels (est) | risk |
| --- | --- | --- | --- |
| F: buffer + length decode + redirect | 32-bit shifter, 2-bit len add | 5–6 | low |
| D: issue LUT-ROM + stack-ptr add + RAS | ROM 6 levels equiv + 4-bit add | 6–7 | medium: the ROM feeds Read's register decode — may need its own register slice (it has one: today's ROM is synchronous too) |
| R/X/W | unchanged | unchanged (walls as today) | — |

Resources: issue table ~500–700 LUT, fetch unit ~600–900 LUT, RAS +
crack sequencer ~300 FF/LUT → CLS 83% → **~88–90%**, BSRAM +0. Inside
the gate, with no slack to waste — the bisection flags (`PIPE=0` builds
the old Decode front end) stay mandatory.

**Gate verdict (draft): PASS** — levels fit per stage, CLS ≤ ~90%,
BSRAM untouched, and the CPI budget above is built from measured
counts, not assumptions. Open before Phase 2 freezes the RTL plan:

1. The issue-packet format: exactly today's `u_cmd` fields, or widened
   for the 2-packet CL/RTN crack? (Decides how much of Read changes.)
2. Mispredict plumbing vs the µcode `fall_back`: reuse it (it already
   restores `u_adr` and refuses the ROM) or a parallel small FSM?
3. JFSC's flag source when the compare is the previous packet (today:
   `flag_op1` is two registers behind — the F/D unit must see the same
   latency or predict through it).
4. Where LLW (long form), LGW/LEW land: direct table or tail? (Each is
   rare in dry; DOOM histogram should decide the table's 48.)
5. The OCB: F/D is 20K-only behind `PIPE=1`; Decode.vhdl/Microcode.vhdl
   stay byte-identical. Confirm no shared-file edit is needed at all.

## 4. What Phase 2 builds, in order (each lands on silicon)

1. The fetch unit alone, feeding the EXISTING Decode's `i_bus` interface
   (a drop-in byte source with redirect): proves the I-side win on DOOM
   before any decode work.
2. The issue table for the 1-µword opcodes + imm8 class (skids gone).
3. Branch prediction + RAS (+ the µcode `return-jump` bypass).
4. The CL/RTN crack.
5. Folding only after Phase 4's clock, per the roadmap.

Benches at every step: boot sim, run_cache_checks, run_strap, sim/quot,
dhrystone cycle count vs this file's budget; silicon: dry ×8, demo1
checksums + `-perf` splits, the 95-minute soak before any adoption.
