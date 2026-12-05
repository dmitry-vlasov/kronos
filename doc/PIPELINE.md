# PIPELINE.md — Direction 8 Phase 1: the paper design

> **STATUS 2026-12-05: DIRECTION 8 CLOSED** (doc/ROADMAP.md direction 8).
> Built and in the 20K's flash: the fetch unit (§4.1), the imm8 fuse (§4.2),
> branch commits + side slot + RAS (§4.3), SDRAM burst refills (§4b),
> 57.86 MHz (§4c-d), 4-word D lines + write buffer (§7-§8, §15): dry
> 43.4 K → 51.4 K, DOOM 19.68 → 24.55 fps. NOT built: stage D (§2b), the
> CL/RTN crack (measured empty, §4.4), folding. §1-§3 are the paper design as
> written on 2026-12-01; §4 onwards is the record.

2026-12-01, draft 2 — **PHASE 1 CLOSED: the five open questions are answered
in §3.1** (from the RTL, the microcode and a DOOM opcode histogram run in the
VM the same day). Inputs: the Phase 0 counters (ROADMAP direction 8),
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
(Corrected in §6: that counter was D waits + fetch; the real split is
15.6 % D-cache waits, 2.3 % fetch waits.)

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
- *(As built: a 4-word FIFO, not 2×32; every short jump is hinted and
  committed, no BTFN rule — §4.3; the 4-entry RAS as designed.)*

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
- *(NOT built — direction 8 closed before stage D; the CL/RTN crack measured
  empty, §4.4, ROADMAP direction 8.)*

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
(The "I-stall" here was mostly D waits — §6.)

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
the gate, with no slack to waste — the bisection flags (build.sh
`FETCH/FUSE/TAKE/BURST`; `FETCH=0`, the default, builds the old lockstep
front end) stay mandatory.

**Gate verdict: PASS** — levels fit per stage, CLS ≤ ~90%,
BSRAM untouched, and the CPI budget above is built from measured
counts, not assumptions. The five questions that were open in draft 1
are closed below.

## 3.1 The five questions, closed (2026-12-01)

**1. The issue-packet format: today's `u_cmd` fields, unwidened.**
The back end consumes exactly `ub_reg_x/y/z` (5+5+5), `ub_alu` (5),
`ub_flag` (3) and an 8-bit constant lane (today Decode's `c_bus` mux:
imm byte / `cmd_imm` nibble / `trap_rg` / `ub_const`) — `ub_goto`,
`ub_addr` and `ub_trap` are µsequencer-internal and stay in the slow
lane. An issue packet = those 31 bits, with the front end driving the
constant lane (the fused literal replaces the `rg_imm` byte read), plus
side-band bits that are NOT µword fields: `cmd_end` (retire mark — the
`stk_e`/`pc_r` trap shadows step on it), a branch-shadow mark, and the
slow-lane handoff. Multi-µword instructions (CL/RTN, LLW long, LEW,
INC1…) issue SEQUENCES of standard packets from a small crack sequencer
in D — the packets are literally today's µwords with the goto hops,
skids and `return-jump` delay slots removed. Read/Exec/Write change
nothing.

**2. Mispredict plumbing: a parallel small FSM in the front end — do
NOT reuse `fall_back`.** `fall_back` is Decode-internal and restores a
µADDRESS (`addr_jump`, the µstack); a front-end mispredict restores a
FETCH PC and buffer state. They coexist cleanly: slow-lane instructions
keep the whole old machinery (including the µ-goto speculation relay),
direct-issue branches resolve in the front end. What IS reused: the
`flag` signal and its timing (see 3).

**3. JFSC's flag latency: the RTL already defines the resolve point —
issue + 2, no bypass needed.** Measured from the RTL: a µword's
`ub_flag` select is registered twice (`flag_op0`→`flag_op1`) and its ALU
result once (`z_alu`), so a µword's flag condition meets ITS OWN result
exactly 2 cycles after it leaves the ROM. Today's conditional jumps are
built on that: the dispatch word (`[x=rg_stk flag=flag_z goto=JSFC]`)
pops the bool and sets the condition, the next word (`[goto=JSF]`) is a
relay hop that keeps `speculation` up, and `fall_back` fires (or not) 2
cycles after the dispatch — the µcode predicts TAKEN into the routine
and falls back to the not-taken word. The front end replicates the same
timing at the M level: the branch packet carries the pop+test, resolve
samples `flag` at issue+2, the shadow is 2 slots, mispredict ≈ 3 cycles
(squash 2 + redirect). The budget's `mispredict ×3` stands. Found on
the way: the short jumps' PC arithmetic is HARDWARE — µaddresses 0x71B/
0x71F fire `i_inc_pc`/`i_dec_pc` in `InstructionFetch` with the offset
byte still on `i_bus`; the front end takes that over (offset fused at
fetch), and CL's refill is ALREADY overlapped (the PC loads at cl_n's
3rd µword, the frame writes continue behind it) — the crack's win on CL
is the serial µwords, not the refill.

**4. The direct table, measured (DOOM demo1 opcode histogram, VM,
2.097 G instr ≈ 417 K/frame — within 1.3 % of the silicon counter's
422.8 K; dump `kronos-backups/2026-12-01-dir8-phase0/doom_vm.hist`).**
The table is per-opcode-CLASS, so "48" was the wrong unit: as a 256-entry
LUT ROM every opcode has an entry, each marked direct or slow-lane. With
direct = {LI0..LIF + imm8 loaders, LLWn/SLWn/LGWn/SGWn/LSWn/SSWn short
forms, ALU/compare/COPT/DROP, all 8 short+long jumps + ORJMP/JMP/ADDPC,
CL/CLn/RTN cracked, and the 2-packet cracks LLW/SLW/LGW/SGW long, LXW/
LXB/SXW/SSW-indexed, LLA-chain, INC1/DEC1/INC/DEC}: **coverage 95.8 %
of DOOM's and 96.3 % of dry's dynamic instructions.** LLW long (2.2 %
DOOM), LGW long (2.6 %) and especially LEW (5.35 % — DOOM's #7 opcode)
are IN — LEW cracks to ~4 packets (two chained loads stay serial) vs
~6 cycles today. The slow lane keeps ≤ 4.2 % of instructions and
nothing above 0.75 %: STORE 0.75, SYS 0.73 (the drawers — by design),
MUL 0.67, CX 0.46, STOT/LODFV/SHL/SWAP below 0.5 each.

**5. The OCB: ZERO shared-file edits, audited against both project
files.** The 20K already compiles its own forks of Kronos.vhdl,
Decode.vhdl, KronosALU.vhdl, DataStorage.vhdl, DataCacheFM_split.vhdl
(generated by the 20K-local mk_datacache_split.py), BlockRam/DistrRam
(kronos20k.tcl); the OneChipBook uses 5.0's Kronos/Decode/ALU/
InstructionCache and its own src/ copies of DataStorage, DataCacheFM,
BlockRam, DistrRam, KronosTypes and Microcode (kronos_onechip.qsf).
Genuinely shared: the OCB's src/KronosTypes.vhdl and src/Microcode.vhdl +
Kronos.mkas, 5.0's uCmdBits.vhdl, and 5.0/cpu/InstructionCache.vhdl (entity
InstructionFetch).
The pipeline touches the forks, a NEW 20K-local Fetch.vhdl, the top and
the tcl; InstructionFetch is not edited but REPLACED on the 20K behind
the build flag, and the microcode stays byte-identical. Confirmed.

## 4. What Phase 2 builds, in order (each lands on silicon)

1. The fetch unit alone, feeding the EXISTING Decode's `i_bus` interface
   (a drop-in byte source with redirect): proves the I-side win on DOOM
   before any decode work. **The port audit (2026-12-01) found what this
   really takes.** A buffer alone wins NOTHING in lockstep (an early miss
   is an early stall of the same length); the CPU must RUN through I-side
   refills, so `ready` drops `d1_ready` and takes the fetch unit's
   `i_ready` = "a byte is wanted (`i_read` or `i_inc_pc`/`i_dec_pc` —
   the short jumps read the offset WITHOUT `i_read`) and the buffer
   doesn't have it". That decoupling breaks two lockstep invariants
   inside the split cache, both fixed in the 20K-local generator, emitted
   only under the PREFETCH build:
   - `a1_stb = not stall and a1_read` deadlocks (a dispatch stalled on an
     empty buffer gates its own refill): port 1 acceptance and the
     `a1_bus1` capture go stall-free, and `ds_ok`'s "a1_bus1 is moving"
     term follows.
   - port 0 never defers to port 1 (today `stall` covers it): rd0's
     CACHE state gets `elsif rd1_state = FLUSH or READ then null` before
     every bus-taking branch, as CLN_CHK already does. D-hits and store
     absorbs still complete during an I-refill — only bus ops wait.
   Known, accepted relaxation: the buffer (2 words + the in-flight word)
   can serve bytes a concurrent store just changed, and a store can
   absorb while port 1 refills the same word — code that stores into the
   straight-line instructions it is about to execute, with no jump
   between. No loader does that (a jump/return always intervenes, and
   any redirect flushes the buffer); the snoop machinery itself is
   untouched. Watch demo1 checksums and the boot for it anyway.

   **LANDED 2026-12-02 (src/Fetch.vhdl, build.sh FETCH=1, SRAM only).**
   Three silicon iterations taught the shape:
   - 2-word FIFO, registered request raise: dry 40,983 (−5 %), DOOM
     19.30 fps (−2 %). The registered raise costs one stall cycle on
     EVERY taken jump/call/return, and 2 slots of lookahead start a
     sequential refill too late to hide it.
   - 4-word FIFO + back-to-back fills (the next request leaves on the
     landing's heel, a word every 2 cycles): dry ~41,500, DOOM 19.49.
   - + the combinational redirect (`golive_c`: a redirect with the port
     free presents `f + pc_new` IN the redirect cycle — lockstep's own
     a_read path and adder — and a landing bypass serves `d_bus` as it
     lands): dry 42.4–43.1 K vs lockstep's 43.1–43.5 K, DOOM 2.59 M
     cyc/frame = 19.72 fps (counters) / 19.78 (wall) vs 19.68, demo1
     `-fsum 100` 50/50 checksums = the host, Fmax 56.2 MHz TNS 0.
   - A THIRD lockstep invariant surfaced on silicon (boot hang, one
     word lost in dcol): `we0key` smashes the victim's tag in the SAME
     single not-ready cycle the FLUSH decision reads the pre-smash
     keys — atomic only because the data side never waited in CACHE.
     The rd0 defer added wait states, the smash ran early, dirty
     victims were orphaned. Fix: `we0key`/`we0dat` hold while
     `rd1_owns` (FLUSH/READ). The unit bench (sim/tb_fetch.vhdl,
     run_fetch_checks.sh) now asserts the port protocol in seconds.
   - Verdict: PARITY (DOOM +0.2 %, dry −0..1 %). The remaining 19 %
     I-stall is jump-target misses — a prefetcher cannot hide a miss
     it learns about in the redirect cycle; that is step 3's
     prediction, as §2d budgeted. Step 1's value is the decoupled
     front end steps 2–4 build on, at zero cost.
2. The issue table for the 1-µword opcodes + imm8 class (skids gone).

   **LANDED 2026-12-02 (the IMM8 FUSE: Decode fork + the fetch unit's
   second lane, build.sh FUSE=1, SRAM only).** The shape that emerged:
   the 1-µword opcodes need NO table (the dispatch word IS the packet
   and already issues 1/cycle); the whole step-2 win is the skid, and
   the skid is a PATTERN — `[ .. y_imm8 .. goto=ret ]`, a word whose
   only sequencing is the hop to the shared `ret` dispatch word. The
   fuse dispatches IN that word's cycle on the byte after the literal
   (the fetch unit's `i_bus2` lane), consumes both bytes (`i_read2`,
   pc += 2) and fires `cmd_end` with the trap shadow at pc + 1 — the
   fused word becomes exactly a 1-µword instruction. The sets:
   FUSE_OP = {LIB LLA LGA LSA ENTR} (dispatch entries) and FUSE_ADDR =
   {ret_skip1, JSFC+1, JSBC+1} (the not-taken conditional jumps' offset
   eaters, reached by fall_back — the bigger half of the win). Both are
   derived from the shared microcode (NOT edited) and locked by
   sim/check_fuse.py. Fusing is OPPORTUNISTIC — only when i_ok2 says
   the byte is already buffered, with no error and no pending interrupt
   (an interrupt takes the fused dispatch slot exactly as at `ret`) —
   so no new stall or error path exists; unfused = today, bit-exact.
   - Benches: tb_fetch 50 fused pairs + 15 fallbacks byte-exact, fused
     trap shadow verified; strap 4 cores identical (the fused pf core
     FASTEST); dcol 12308/12308 with the fuzz case 454 → 425 cycles;
     PART boot console identical, kernel boot 1.2 ms faster.
   - Silicon 2026-12-02: dry 43,859–44,642, center 44,247 (lockstep
     43,103–43,478: **+2.2 %**), cycles 127.3 M vs 130.3 M; DOOM
     2.56 M cyc/frame = 19.94 fps counters, 20.00 wall (baseline
     19.68: **+1.3 %**), code outside drawers 3.53 cyc/instr (was
     3.60); demo1 `-fsum 100` 50/50 = the host.
   - Cost: Fmax 56.2 → 51.47 MHz (TNS 0 at 51.0, slack +0.18 ns). The
     critical path is port-1 tag read → hit → bypass → i_ok2 → fuse_go
     → the dispatch µaddress. If margin is needed later, drop i_ok2's
     bypass term (fuse from registered buffer state only — the fallback
     then costs the old skid cycle right after redirects, rare).
3. Branch prediction + RAS (+ the µcode `return-jump` bypass).

   **LANDED 2026-12-02 (the BRANCH COMMITS + the side slot: Decode fork +
   src/Fetch.vhdl, build.sh TAKE=1, SRAM only).** Ground truth first: the
   VM grew taken/not-taken counters and a modeled 4-entry RAS (vm/int,
   `# taken`/`# ras` lines in the ophist dump). Dry: JSFC 35 % taken,
   JSBC 50 %, RAS 99.95 % hit. DOOM: JSFC 53 % taken (7.2 % of all
   instructions — the dominant opcode is a coin flip), JSBC 81 %, JLBC
   94.7 % but long (out of scope), RAS 92.7 %. So: hint ALL four short
   jumps, no BTFN restriction.
   The shape that emerged — three mechanisms sharing machinery, all
   opportunistic with today's path as the bit-exact fallback:
   - the NT COMMIT (`nt_go`): a short conditional resolves while
     0x71B/0x71F executes under live speculation, `flag` holding the
     dispatch word's own test. Not taken: the fall-through opcode is
     already on the second lane (i_bus is the offset, i_bus2 the next
     opcode) — dispatch it THERE via the fuse's own i_read2/i_fuse
     mechanics instead of falling back to the eat word: 4 → 3 cycles,
     and the fall_back stall never happens. Uses i_ok2r, a registered-
     only i_ok2, so flag never chains behind the landing bypass.
   - the TAKEN COMMIT (`take_go` + the SIDE SLOT): the jump's dispatch
     cycle hints the fetch (i_hint/i_hdir, offset on i_bus2, registered
     slots only); the fetch prefetches f + pc + 2 ± offset into a side
     slot through the same port (one request outstanding in total). At
     a taken resolve with the word landed clean and still armed
     (i_ok3), dispatch its byte (i_bus3) and switch the stream
     (i_take): 5 → 3 cycles. A hit lands exactly at the resolve cycle.
   - RAS + ADOPT: cl_m pushes (i_rpush), an RTN dispatch pops and hints
     the top (i_hras); a pc_jmp_ok redirect whose target matches adopts
     the side word — landed, landing, or in flight (jmp_hit is
     REGISTERED a cycle early from pc + 1 ± offset; a live compare
     against pc_new dragged the tag/bypass path onto the port pins:
     Fmax 51.5 → 44.0, fixed together with `pc_red`, a redirect-only
     pc_new copy for the golive arm — the port path now carries no
     fuse logic at all). write_pc1 redirects never adopt: the side
     fetch went through the I-cache, so the prefilled line is the
     prize and the redirect's own request just hits it.
   - TWO BUGS THE BENCHES COULD NOT SEE, found by the PART boot:
     (1) stale RAS entries across write_f let `f + old-pc` point
     anywhere — a side fetch can then install a line OUTSIDE the
     cacheable region through port 1 (the invariant "nothing ever
     requests an uncacheable address" was load-bearing); the RAS is
     EMPTIED on write_f, so every side address is current-module code.
     (2) ORJMP/ANDJMP relay through the SAME 0x71B words with a real
     flag test, but their not-taken eat word POPS the stack
     (`[x=rg_stk y_imm8 goto=ret]`) — the NT commit skipped that pop
     and leaked one E-stack slot per not-taken ORJMP until the
     kernel's bitblt arguments went negative (trap 4A, the ROM
     monitor). The commits now require `addr_jump` — which at the
     resolve holds exactly the word fall_back would run — to be one
     of the two PURE eat words; sim/check_take.py locks the purity
     and the whole opcode/address derivation like check_fuse.py does.
   - Benches: tb_fetch tests 14–20 (commits at all four alignments,
     the committed trap shadow, the missing-target adopt inside one
     miss, wasted hints, RAS push/pop/underflow, the NT suppression of
     the jump word's own redirect); dcol 12308/12308; strap 4 cores
     identical; PART boot console IDENTICAL (13 lines), the kernel's
     first output 1.1 ms EARLIER than the reference.
   - Silicon 2026-12-02: dry 45,045–45,871, center 45,458 (fuse
     44,247: **+2.7 %**; lockstep 43,103–43,478: **+5.0 %**), cycles
     124.5 M vs 127.3 M; DOOM 2.53 M cyc/frame = 20.18 fps counters,
     20.24 wall (fuse 19.94/20.00: **+1.2 %**), code outside drawers
     3.45 cyc/instr (was 3.53); demo1 `-fsum 100` 50/50 = the host.
     The I-stall pool did NOT shrink (21.9 % of the frame, 89 % of
     stalls): the win is all µwords — DOOM's remaining target misses
     sit behind the LONG jumps (JLBC 94.7 % taken, 2-byte offsets,
     unhinted) and the drawers' SYS dispatches, next on the list if
     the I-side is attacked again.
   - Timing: Fmax 56.61 MHz, TNS 0 (BETTER than step 2's 51.47 — the
     pc_red refactor paid for the whole step).
4. The CL/RTN crack.

   **CLOSED 2026-12-02 — MEASURED EMPTY, AND THE STEP BECAME THE I-SIDE
   EXPERIMENT (IWAYS=2), WHICH MEASURED A WASH. Both verdicts are the
   step's product; nothing ships by default.**
   - The crack first: read against the real microcode, CLn is `entry +
     cl_n..return` = 7 µwords carrying 4 memory operations and 2 register
     writes through ONE memory port and ONE register write port — the
     dataflow floor. RTN is 7 ± a load-use interlock. §2b's "2–3 packets"
     assumed parallel datapaths this machine does not have. Available:
     ~1 cycle in 14–15. No step there.
   - The measured candidate instead: phase 0's I-stall pool (19 % of
     DOOM's frame, 86–89 % of its stalls). A 64M-access DOOM trace
     through the extended cache model (vm/int/tools/cachemodel_lines.c)
     said the fetch misses 51K per 1M fetched words as built (2048 × 1,
     word lines) and 26K at 1024 × 2 — the conflicts halve at the same
     8 BSRAM. An XOR-hashed index bought only 14 %. Line-size rows look
     good in miss counts but the SDRAM runs per-word auto-precharge, so
     a 2-beat refill pays ~2 misses — controller work, not cache work.
   - IWAYS=2 was built in the generator exactly like DWAYS=2: way-
     predicted (dsel1/ovr1 — the hit and data muxes select on the MRU
     bit, never the tag compare), snoop and dsnoop per way, LRU in one
     BSRAM, run_cache_checks.sh grew 3 positive rows + 4 mutation
     controls (all caught). TWO real lessons came out:
     (a) the refill gate and the hit suppression MUST share one
     collision term — an 11-bit FSM gate with a 10-bit hit gate let a
     refill allocate a line already valid in the other way (a
     DUPLICATE, one copy stale). Direct-mapped was immune by
     overwriting in place; the dsnoop-update write needed the same
     gate. (b) THE MARGIN RULE, which turned out not to be about
     IWAYS at all: builds that close timing on paper at 51.0 but
     report Fmax <= ~52.3 hang at the kernel handoff on real silicon
     -- including a plain TAKE reseed at 52.3 -- while 55+ builds of
     the same RTL run. The tool's model is ~2-3 MHz optimistic on
     this fabric, so a 51.0 image must REPORT ~54+. build.sh grew
     OC_PER (overconstrain the SDC while the PLL stays at the real
     clock): TAKE built against 17.857 ns reports 55.0 and runs --
     the shipping recipe now. The step-2 reserve (i_ok2 from
     registered slots only, now permanent; dry and DOOM measured
     unchanged) and pipelined perf taps calm the cone, but IWAYS=2
     under the same overconstraint tops out at 52.0 reported: the
     two-way I side cannot reach the real 51.0 bar on this fabric.
   - Silicon at 50.14 (boot + login + demo1 `-fsum 100` 50/50 = the
     step-3 run): SDRAM reads 53.6K → 46.4K per frame (the model's
     halving is real), but the frame only 2.53 → 2.49 M cycles
     (−1.6 %) and wall clock a WASH against step 3 at 51.0 (20.21 vs
     20.24 fps). **The I-stall pool is LATENCY-bound, not miss-count
     bound**: its mass is the ~15–25-cycle per-word SDRAM service and
     the redirect waits, not excess misses. The next real I-side lever
     is the refill path itself — burst/open-row reads, critical-word
     first — i.e. the memory controller, not the cache. IWAYS=2 stays
     in the generator behind its flag, correct and documented, OFF.
4b. **THE SDRAM REFILL PATH (step 4's lever) — ON SILICON 2026-12-03:
   demo1 2.48 M cycles/frame = 20.56 fps counters / 20.44 wall (step 3/4:
   2.53 M = 20.2), dry 44.6–45.5 K (parity), `-fsum 100` 50/50 = the host,
   stalls 21.5 → 20.4 % of the frame. build.sh BURST=1 (implies FETCH,
   SRAM-only).** One SDRAM row opening now serves up to 4 sequential fetch
   words instead of four openings: the controller (sdram20k.vhdl) grew
   CAS-pipelined burst reads behind `wb_blen` (ack per beat, A10 rides the
   last, both requester and controller clamp at the row end; the strict
   model + a new BR_EARLY negative verify every clock), the cache asks on
   a fetch miss (`a1_blen`, latched beside `a1_bus1`) and streams the tail
   into the FETCH UNIT'S SLOTS — only the requested word allocates, so the
   I-cache's dsnoop invariant is untouched — and the fetch asks for what
   its buffer can hold (golive "11", registered raises 3−cnt).
   THE FOUR BUGS SILICON FOUND (every bench was green; the kernel handoff
   on the board, then a new FULLIMG boot sim — gen_full_sim.py puts the
   REAL xd1 behind the MBR so the kernel mounts root and loads drivers in
   GHDL — reproduced and named them):
   (a) d1_vld, registered one cycle behind the ack (serving dat_i live had
   chained the top's dat_i mux into Decode's dispatch cone: Fmax −6 MHz),
   missed the two ACK-LESS serves — the dsnoop hit and the TLB-miss error
   — which the old level protocol (d1_ready = '1' at IDLE) covered for
   free. Freshly-loaded driver code is dirty in the D-cache, so the
   handoff dsnoop-hits constantly: the fetch never landed the word and
   resynced skewed. Every serve arm now strobes.
   (b) Burst TAILS bypassed the per-word dsnoop coherence entirely —
   stale memory copies of dirty words delivered as code. The fix is the
   TAIL-COHERENCE SCAN: while the SDRAM opens the row, the data side's
   snoop port (when free) walks the tail addresses through the existing
   dirty-hit comparators; any dirty hit, any lost port cycle, any verdict
   that would arrive late → the run is cut at its first word (d1_last
   early) and the fetch's re-ask is served by the normal dsnoop-hit arm.
   (c) The early d1_last broke the fetch's "last ⇒ port idle" assumption:
   its back-to-back raise now also requires d_ready = '1' (a squashed
   burst still drains its bus beats).
   (d) The squash decision FREEZES with the first beat (run_live): a scan
   verdict landing after beat 0 carried d1_last must not reopen the run.
   Also fixed on the way: a redirect landing in a mid-burst beat's cycle
   never set fl_skip (a shadowed elsif — tb_fetch caught the orphan beat
   being served as the new stream's word).
   THE LESSON (capture-dont-infer, again): dcol, strap, tb_fetch, the
   cache suite and the PART boot all stayed green through (a)–(d). The
   PART image dead-ends at "Loaded OK" BY DESIGN, so nothing simulated
   past the handoff until FULLIMG; and the classic cache benches speak
   the pre-PREFETCH port-1 protocol, so no pf/BURST cache can run under
   them at all (documented in run_cache_checks.sh). FULLIMG is now the
   oracle for anything touching the fetch path.
   Margin: the scan costs ~1 MHz of the placement lottery's center — the
   adopted image is OC_PER=18.0, reported 54.78 (TNS −0.7 over 4), which
   RUNS: boot + login first try, the full gate above, and the 13-run
   soak. The 55-reported bar stays the aim for reseeds.
4c. **PHASE 4 — THE CLOCK: 54.0 MHz ON SILICON 2026-12-03 (27×14/7,
   build `CLK_MHZ=54 TAKE=1 BURST=1 OC_PER=17.5 ./build.sh`; FLASHED
   2026-12-03 11:09 by hand, `openFPGALoader -f --verify`, dry ×3 from it
   47,619–48,543):
   DOOM demo1 2.49 M cycles/frame = 21.69 fps counters / 21.74 wall
   (8090 realtics; from 20.56 at 51.0), dry 47,619–48,543 (+5.9 %),
   `-fsum 100` 50/50 = the host in all 13 soak runs (8110–8160
   realtics).** The legal grid from 27 MHz (IDIV+1 ≤ 9) has nothing
   between 51.0 and 54.0, and the next point, 57.86, failed on the
   un-pipelined core. Under the margin rule a 54.0 image must report
   ≥ ~58; the burst build reported 53–55.8, its top 50 paths one cone:
   **the D-cache hit/way decision** (keys_d1/mru_d BSRAM → tag compare
   → hit_sel0 → cache_ready0 → `stall`, arriving ~13.5 ns in) fanning
   out through the fetch unit. Three cuts in Fetch.vhdl, none
   behavioural (tb_fetch counts identical after each, the FULLIMG
   oracle cycle-identical at 51.0: 333.31 / 342.52 ms):
   (1) the ADDRESS select loses its stall term — `golive_s` (no stall)
   picks a_bus/a_blen, only the request pulse `golive_c = golive_s and
   not stall` sees stall; a stalled cycle presents no request, so the
   index read the cache does at the stall-free address is discarded.
   This took stall off the port-1 index mux and the I-tag/I-data RAM
   address pins.
   (2) the SLOT UPDATE computes both outcomes from early signals — the
   running one (redir_run/adopt_run/shift_run → nsdat/nserr/ncnt) and
   the stalled one (reset or a landing word only → ssdat/sserr/scnt) —
   and stall picks between them in the LAST mux, instead of gating
   redirect/adopt/shift at the top of a deep chain.
   (3) the side engine's landing word writes sdat3/serr3 unconditionally
   (only sval stays gated by adopt/kills): safe because `i_ok3 = sval
   and sarm`, Decode commits only on i_ok3, and the adopt path reads
   sdat3 only under sval = '1'.
   Result: the 51.0 image reports 58.12, the 54.0 image 59.00 TNS 0
   (OC_PER=17.5 = the SDC at 57.1 MHz), +5 over its real clock. The
   FULLIMG oracle at CLK=54 is healthy (316.3 / 325.4 ms), dcol
   12308/12308, strap ALL PASS. On the board: boot + login first try,
   dry ×8, DOOM `-perf`, then the 13-run checksummed soak (~95 min),
   all clean. build.sh: OC_PER now also overrides a CLK_MHZ row's
   period. What is left at 54 is ~59–60 reported and no longer one cone:
   load-use (mru_d → z_bus → ALU), I-data → landing bypass → Decode →
   addr_next, I-hit → fetch → stall → rd0_state. 57.86 needs ~62
   reported, so the next clock step is a pipeline stage (the D-cache
   hit decision registered), not another cut.
4d. **57.86 MHz — FLASHED 2026-12-03 13:39 (27×15/7, build `CLK_MHZ=58
   TAKE=1 BURST=1 OC_PER=16.1 ./build.sh`, the SAME sources as 54.0):
   demo1 7662 realtics = 22.96 fps wall (54.0: 8136 = 21.62), dry 51,546
   (+6.7 %), `-fsum 100` 50/50 in all 13 soak runs (7660–7687 realtics),
   FULLIMG oracle at CLK=58 healthy (HALT(85h) at 310.2 ms).** No RTL
   change was needed: pushed against 16.1 ns the unchanged design reports
   61.82 (TNS −0.31 over 10 endpoints) — +3.96 over the clock, the same
   margin as the 51.0 TAKE image (55.0) that soaked. THE BREADTH REPORT
   (build.sh RPT_PATHS=N: the worst path to each of N cpu_clk endpoints)
   showed what stands above it: of the worst 400 endpoints, 159 were the
   fetch slots' data enables fed by the I-tag compare (keys_i → d1_vld →
   land), then load data → ALU (~30), the D-tag → stall cone, and the
   SDRAM controller's address paths. Three cuts were tried at the 16.1 ns
   target, all functionally neutral (tb_fetch/dcol/strap identical):
   (1) slot data written to the first empty slot every cycle, only the
   count waiting for the landing — removed the 159-endpoint family
   (230 → 74 endpoints within 0.4 ns) but exposed (2) the COMBINATIONAL
   cpu_reset (por_ctr compare + 3 flags) reaching stall → every slot,
   fixed by registering it; (3) the load-use bypass in one mux level
   (x_alt/x_msel) — moved the bottleneck to D-tag → stall → slot select.
   Reported 61.82 / 60.21 / 61.22 / 58.59 for base / +1 / +1+2 /
   +1+2+3: at this target Gowin's placement scatters ±1.5 MHz, so the
   cuts are not adopted; (1)+(2) are kept as a patch in
   ~/dev/kronos-backups/2026-12-03-dir8-58mhz/ for the next step.
   THE FLOOR NOW: the D-cache hit → stall cone feeds every pipeline
   enable. The next PLL points (60.0, 60.75, 61.7 MHz) need ~64–66
   reported, which takes stall OFF the late hit decision: a registered
   hit with replay of the consuming µop (the commit/undo question of
   §2c), since a plain load bubble costs ~150 cycles per dry loop
   (≈ −13 %), more than the clock gains.
4e. **THE REGISTERED-HIT PROBE (2026-12-03): taking both hits off
   `stall` buys NOTHING — the next clock is not one cone away.** Before
   building the registered D-hit + µop replay of 4d, a timing-only probe:
   DataStorage's `ready` made from one-cycle-late REGISTERED copies of
   d0_ready and the fetch's i_ready (functionally wrong — the ceiling a
   perfect replay design could reach), on top of 4d's cuts (1)+(2).
   Finding on the way: `stall` has TWO late heads, not one — besides the
   D-tag compare, the I-tag compare reaches it through the fetch's
   landing bypass (keys_i → we1 → cnt → i_ready → ready_s), and in the
   57.86 report that I-side head had more endpoints than the D-side.
   Result at the base's 16.1 ns target: **57.76 reported (TNS −58 over
   120)**, against 61.82 for the unprobed sources (15.2 ns: 57.55, TNS
   −376). With stall registered, the paths that were hiding behind it
   are just as long:
   - D-tag → the miss start (`adr_o`, `dat_o`, do1_rg_data): 47 endpoints
     below zero — the cache's own FSM still decides on the live hit;
   - load data → z_bus → bypass → ALU (−1.14 ns): the zero-bubble
     load-use path, pure data, no hit in it — a register here IS the load
     bubble (≈ −13 % on dry);
   - I-tag → the fetch's next request (a1_read → a1_bus) → cache_hash1 →
     the I-tag RAM's read-during-write forwarding compare (−1.21 ns);
   - I-data → Decode's addr_next / the ROM address.
   So the registered hit + replay is NECESSARY but nowhere near
   SUFFICIENT for 60–61.7 MHz: at least four more cuts are needed, one of
   which (load → ALU) has no known cost-free form — and the whole prize
   is +3.7 % to +6.6 % of clock. Not built. Probe patch, both reports and
   the report tools (fam.py, tpaths.py) are in
   ~/dev/kronos-backups/2026-12-03-dir8-58mhz/. Lesson: probe the
   CEILING (cheap, one build) before designing the cut — 4d's "the floor
   is the D-hit cone" was a reading of the top of the report, not a
   measurement of what lies beneath it.
5. Folding only after Phase 4's clock, per the roadmap.

6. **CYCLE CUTS (after the clock): THE STALL SPLIT, 2026-12-03 — the
   "I-side stall pool" was the D-SIDE all along.** The user's start was
   JLBC (taken 94.7 % in DOOM, long, unhinted). Measured first:
   - THE MISLABEL. perf_ctr bank 1's DSTALL/ISTALL came from dbg_cpu's
     ready_d/ready_s, read as "data"/"instruction". ready_d is DECODE's
     ready (low only on a fall_back), ready_s is DataStorage's: the
     D-cache's d0_ready AND the fetch unit's i_ready AND the S check.
     So "DSTALL" = fall_back clocks and "ISTALL" = D-misses + fetch waits
     together. Phase 0's "86 % of DOOM's stall time is the I-side", step
     4's I-pool experiment (IWAYS=2: a wash) and step 3's "the remaining
     target misses sit behind the long jumps" all stood on that reading.
   - THE INSTRUMENT. perf_ctr banks 2/3 (CTL bits 3..2): D-wait and
     fetch-wait clocks taken separately (DataStorage's new dbg_rdy =
     d0_ready & i_ready), the fetch waits split by the class of the
     instruction executing (the last unstalled dispatch's µaddress
     7xxh: long jump, short jump, call, RTN, SYS), fetch-wait events and
     their SDRAM clocks, the five classes' dispatch counts. Behind the
     top's PERF_SPLIT generic (build.sh PERF_SPLIT=1, SRAM only): off,
     the build is IDENTICAL to before (17,142 LUTs, 61.820 MHz, the same
     report); on, it costs placement (91 % logic: a 57.86 build reported
     57.72, a 54.0 one 57.27 and HUNG on the board — the margin rule —
     so the measurement ran at 51.0, reported 58.72). DOOM prints bank 2
     as `R` lines and bank 3 as `T` lines under `-perf N`;
     sim/run_perf_checks.sh covers all four banks.
   - THE NUMBERS (DOOM demo1, 51.0 MHz, `-perf 500`, 9 steady windows,
     `-fsum 100` 50/50 = the host; per frame of 2,507,057 cycles):
     | | cycles | share |
     | --- | --- | --- |
     | all stalls | 509,924 | 20.3 % |
     | **D-cache waits** | **391,376** | **15.6 %** |
     | …inside the drawer microcode (all its stalls) | 242,027 | 9.7 % |
     | fetch waits | 58,022 | 2.3 % |
     | …after a long jump (2,841 dispatched) | 524 | 0.02 % |
     | …after a short jump (41,103) | 23,728 | 0.95 % |
     | …after a call / RTN (4,238 each) | 4,664 / 2,977 | 0.19 / 0.12 % |
     | …after SYS (3,096) | 0 | 0 |
     | …other (sequential) | 26,129 | 1.04 % |
     | fall_back clocks | 60,581 | 2.4 % |
     DWAIT + FWAIT = bank 1's ISTALL to 0.01 %. SDRAM: 57.6 K reads and
     19.8 K writes a frame, busy 16.4 %.
   - VERDICT ON JLBC: its fetch waits are 524 cycles a frame — nothing.
     The only JLBC prize left is µwords (a taken long jump runs ~8, a
     committed short one 3): ~1,660 taken long jumps × ~5 ≈ 8 K cycles =
     0.3 %. Not built. THE LEVER IS THE DATA CACHE: 15.6 % of the frame,
     62 % of it inside the drawers — misses × latency on one-word lines
     (no spatial refill), dirty write-backs in front of refills.
7. **THE DATA CACHE, STAGE A: FOUR-WORD LINES (DLINE=1), 2026-12-03 —
   correct on silicon, -2.4 % cycles a frame, but it costs the clock.**
   - PRICED FIRST (vm/int/tools/cachemodel_dline.c on doom_take.trace, 94
     frames; the as-built row calibrated to 380 K D-wait cycles a frame
     against silicon's 391 K with read 6 / write 3 / FSM 2): 8192 data
     words do NOT fit (+8 data BSRAM against -2 tags, 4 free), so 4096
     words: 512 sets x 2 ways x 4-word lines — fills 37.3 K -> 17.1 K,
     write-backs 18.3 K -> 6.3 K a frame; -3.2 % of the frame with the
     write-back as four single writes, **-6.8 % with a one-line write
     buffer** (a write burst adds only 0.1 % once the buffer hides it);
     write-validate is worth 0.5 % (not built).
   - THE DESIGN (src/mk_datacache_split.py DLINE=1, needs the shipped data
     side): the data arrays keep 2048 words a way at a(10..0); tags and
     MRU shrink to 512 sets at a(10..2), tag format unchanged (BSRAM 92 ->
     90 %). A miss invalidates the victim's tag in CACHE (key latched),
     writes a dirty victim back word by word (FLUSH), fills the line by
     ONE 4-beat burst (bl_o = "11"), each beat through port 1 with a
     store merged into its word; the tag on the last beat, dirty for a
     store. The words are stepped by rewriting a0_bus1(1..0) — already the
     RAMs' address while busy — so no mux lands on a RAM address. A
     snooped store that hits is absorbed AND written through (the 1-word
     rule — invalidate — would lose the line's other dirty words); a
     snooped miss and every non-cacheable access leave the tags alone.
     The clean walk steps 512 sets through the same FLUSH.
   - BENCHES: both cache benches' memories answer bl_o bursts; the random
     test's LINE pool covers all four word offsets and puts the I/O
     register in a pool set (two controls were invisible without that);
     run_cache_checks.sh 77/77 with 12 DLINE mutations caught (two noted
     as equivalent, not controls); run_dcol.sh DLINE=1 (a private bench
     copy answering bursts — and driving its outputs 1 ns after the edge:
     the 20K core clocks its cache a DELTA after clk, so a word changing
     every cycle was sampled one beat late, a bench-only failure found by
     the new SPY=1 port-0 stream); FULLIMG boot = the reference's end.
   - TWO BUGS ONLY THE FULL CORE SHOWED: (1) a third mux on the data RAMs'
     outputs (the victim way, vic0) cost ~5 MHz in every placement —
     dropped: sel0 IS the victim once CACHE has invalidated it (a proven
     equivalence); (2) the FLUSH-entry CACHE cycle put nothing on the bus
     while ds_ok was still high, so the prefetcher started a refill BESIDE
     the write-back (the FULLIMG boot's rd-and-wr assert) — the first
     word now waits for a fetch refill to end (a register test in FLUSH;
     holding the fetch side off in CACHE instead cost 4.6 MHz).
   - SILICON (SRAM, DOOM demo1 `-fsum 100`): 46.29 MHz 50/50, 9216
     realtics; **51.0 MHz 50/50 twice, 8440 realtics vs the same sources'
     8621 (-2.1 %); per frame 2.693 M -> 2.629 M cycles, SDRAM busy 435 K
     -> 390 K, data+fetch waits 477 K -> 431 K** (the model said -79 K
     D-wait, silicon -46 K: whole dirty lines go out as four single
     writes in front of the refill). dhrystone 45.0 K = parity. A
     PERF_SPLIT=1 DLINE image at 51 (reported 57.15) corrupted DOOM after
     200 / 600 frames in two runs — a placement draw; the plain one
     (57.27) is clean: soak before trusting any DLINE image.
   - THE COST: five 57.86 builds of the final sources report 53.2-56.1
     MHz (the shipped sources: 61.82) — the load->bypass->ALU and
     adr_o->SDRAM families, no DLINE logic on them: placement. So stage A
     alone LOSES at the shipped clock (+2.4 % a cycle, -6.4 % of clock).
     Next: stage B, the write buffer (the model's other -3.6 %), and the
     clock back.
8. **THE DATA CACHE, STAGE B: THE WRITE BUFFER (WBUF=1, on DLINE),
   2026-12-03 — the model's number on silicon: -6.3 % cycles a frame.**
   - PRICED: the strict rule (EVERY miss waits while the buffer holds a
     line) costs 0.16 % against letting clean misses pass (-6.64 vs -6.80 %
     of the frame) — taken, so the control is one register (wb_hold) and no
     line comparator enters the miss or fetch-start decisions; copying the
     victim BEFORE the fill would cost 1.25 % — so it overlaps the fill.
   - THE DESIGN: a miss over a dirty victim issues its burst at once; during
     the fill's latency port 0 reads the victim's four words into four
     registers (a0_bus1(1..0) stepping, word k read in the fill's cycle k, a
     beat landing at the earliest in cycle k+1); the beats address port 1
     by their own counter br0; afterwards the buffer drains four writes back
     to back. While wb_hold no bus cycle starts — data miss, uncached access,
     snooped store, fetch refill, the clean walk's store — so nobody can read
     the buffered line's stale memory copy (burst tails included); hits and
     store hits never wait; a waiting miss does not invalidate its victim.
   - BENCHES: run_cache_checks.sh 89/89 incl. 8 WBUF mutations (3 caught by
     the cache's own "a bus cycle started while the buffer held a line"
     assertion); the random test's I/O checks now count the I/O register's
     own traffic; run_dcol WBUF=1 all pass; FULLIMG boot = the reference's
     end (1861 txd edges by 400 ms against 1687: further in the same time).
   - SILICON (SRAM, DOOM demo1 `-fsum 100` 50/50):
     | 51.0 MHz | reference | DLINE | DLINE+WBUF |
     | --- | --- | --- | --- |
     | realtics | 8621 | 8440 | **8087 (-6.2 %)** |
     | cycles a frame | 2.693 M | 2.629 M | **2.524 M (-6.3 %)** |
     | data+fetch waits a frame | 477 K | 431 K | **305 K** |
     **54.0 MHz (OC_PER 17.0, reported 58.89): 7637 realtics = 23.03 fps —
     the flashed 57.86 image's 22.96 at 7 % less clock**; dhrystone 47.6 K
     (the 57.86 image 51.5 K: dry is clock-bound).
   - THE CLOCK: 57.86 builds report 59.25-60.56 (needs ~61.8); the limiters
     are the shipped design's own families (keys_i -> fetch, data RAM ->
     ALU), none of WBUF's logic. At 57.86 WBUF would be ~24.6 fps (+7 %).
   - THE UNSEEN PATH: two images with >= +6 MHz reported failed on the board
     (a DLINE+PERF_SPLIT one at 51 corrupted DOOM, a WBUF one at 54 —
     reported 60.25 — never booted, twice), while +3.96 / +4.89 ones run.
     kronos20k.sdc constrains NOTHING on the SDRAM pins: the SiP pins have
     no IOB registers, so the pin-to-capture-register routing is whatever
     the placement draws, behind a phase chosen empirically per clock. The
     margin rule cannot see it. Fix candidates: I/O delay constraints (or a
     max_delay on dq -> capture), or a per-build SDRAM self-test before use.
9. **THE SDRAM PIN PATHS, MEASURED (2026-12-03) — NOT the explanation.**
   build.sh SDRAM_RPT=1 adds loose max/min delays (40 / 0 ns) on every SDRAM
   pin path plus report_timing for them. Even those PERTURB the placement
   (the flashed config rebuilt with them reports 60.59, not 61.82), so the
   tested images themselves cannot be measured; four rebuilt configs give:
   | config (board result of the original) | dq -> capture reg | outputs, max |
   | --- | --- | --- |
   | flashed 57.86 (good) | 1.94-3.14 ns | 11.08 ns |
   | WBUF 54 OC 17.0 (good) | 1.67-3.18 ns | 10.38 ns |
   | WBUF 54 OC 16.6 (never booted) | 1.79-2.92 ns | 9.99 ns |
   | DLINE+PERF_SPLIT 51 (corrupted DOOM) | 1.94-2.84 ns | 11.27 ns |
   The routes move by about 1 ns between placements and do not separate
   good from bad; the window has ~10 ns (at 50 MHz phases 135-315 all
   booted). A hand model needing >= 4.9 ns on dq is contradicted by working
   2 ns routes (board/package delays unknown). Constraining these paths
   would cost placement and fix nothing shown. Open: whether the 54 MHz
   image that "never booted" had a dead OS or a dead BUS NODE (bclk <->
   cpu_clk is declared asynchronous: a placement-sensitive crossing is
   invisible to the report) — the card's own console tells, after a power
   cycle; the DLINE+PERF_SPLIT corruption was CPU-side.
   **ANSWERED after the power cycle (the card's own console, /dev/ttyUSB2):
   the 54 MHz WBUF image (OC_PER 16.6) loads the kernel and the CPU dies —
   `6912KB memory / Loaded OK / osScheduler: illegal process 00000090 /
   cause: [4Ch]`.** Rebuilt from the same sources it reproduces its Fmax
   exactly (60.247; the twin 58.885, the DLINE one 57.150), and all three
   are clean on SETUP and on HOLD (TNS 0; the worst hold paths are the
   same video register -> BSRAM writes at +0.074 ns in good and bad alike).
   So a placement of correct RTL fails on silicon with +6 MHz reported and
   no hold, I/O or CDC explanation: the remaining suspects are paths whose
   real delay Gowin's model underrates (BSRAMs first — the two-writer RAM of
   2026-11-29 is the precedent) or BSRAM same-cycle collisions a placement
   makes real. The report cannot certify a new netlist: the gate stays
   silicon — boot, DOOM 50/50, soak — for every image.
10. **THE 57.86 PLACEMENT SEARCH FOR DLINE+WBUF (2026-12-03/04) — no
   placement.** 18 builds (OC_PER 15.6-16.5, place_option 0/1/2 — 2 is
   the same as 1 — route_option 1/2): reported 58.0-61.52, mean ~59.8; none
   reaches the ~61.8 the margin rule wants (the shipped sources' lucky draw
   is 61.82). The best (OC_PER 15.8, 61.52) HUNG on the board after
   "6912KB memory". The netlist's distribution sits ~2 MHz under the
   shipped one's, so more draws will not find it; the clock needs logic
   off the critical families (keys_i -> fetch, data RAM -> ALU, adr_o ->
   SDRAM). Cheapest first candidate: fold wb_hold into the registered
   ds_ok instead of the fetch side's start decision. List and logs:
   ~/dev/kronos-backups/2026-12-03-dir8-dline/placement_search_58.txt.
11. **THE ds_ok FOLD (2026-12-04) — correct, and no MHz.** wb_hold left the
   fetch side's start decision and joined ds_ok's set condition (ds_ok rises
   only the cycle after a cycle with the buffer empty). Exact: wb_hold is
   set only from CACHE, where p1_d already drops ds_ok, so ds_ok = '1'
   implies wb_hold = '0' (a new assertion; the fetch-side mutation now
   removes the term from ds_ok and is caught). run_cache_checks 89/89,
   FULLIMG boot sim at 58 healthy (HALT(85h) after "Can't mount /dev/xd2"),
   dcol 12308/12308. 119 LUTs fewer.
   - **The control** (the 1344137 card sources, no FM synthesizer, same
     OC_PERs as rounds 1-3): 59.03 / 60.66 / 60.16 / 59.92 / 59.08 / 60.32
     (mean 59.86) against 61.52 / 60.81 / 59.44 / 60.15 / 60.40 / 60.56
     (60.48) — inside the placement noise; the fold buys nothing.
   - **With the FM synthesizer** (the tree since 476f58e, 92 % logic):
     53.05-60.42; none near the 61.35 the flashed FM image runs on.
   - **The breadth report** (RPT_PATHS=400, tp_dsok_nofm_58_16{1,9}.txt):
     the worst keys_i -> sdat chain is the shipped core's chain — I-tag
     compare carry chain -> fetch cnt -> dbg_cpu1 (stall) -> cpu/n8 ->
     stk_w -> sdat — at most one LUT longer; the data-line logic is not on
     it. The shipped core had 175 endpoints within 0.5 ns, these have 400+.
     DLINE+WBUF uses LESS logic (18935 with FM) than the flashed FM image
     (19305), so it is not area either: the gap is routing/placement of the
     same cone, and the silicon failures at +6 MHz reported (§9) stay
     unexplained by the report. Cutting that cone is the shipped core's
     next timing step, not WBUF's.
12. **THE STALL-CONE CUT, NOBYP (2026-12-04) — a real timing cut, and the
   WBUF images still hang.** build.sh NOBYP=1 (SRAM only; Fetch.vhdl
   generic NOBYP via the top's PREFETCH = 2): the fetcher's i_ready no
   longer counts the landing bypass, so the I-tag compare (d1_vld) leaves
   the core's stall; a word that lands into an empty buffer is consumed
   from slot 0 one cycle later. run_fetch_checks both modes PASS; FULLIMG
   boot at 58 healthy, HALT(85h) at 304.6 ms vs 301.5 ms (≈ +1 % cycles).
   - **DLINE+WBUF+FM** (the tree, 92 % logic), 57.86 draws: 57.84 / 61.14 /
     58.83 / 61.00 / 59.08 / 60.50 against 53.05-60.42 without the cut —
     the keys_i -> sdat family is gone from the report. The ceiling probe
     (both readies registered, §4e's patch) came out WORSE: 54.6-57.7.
   - **On silicon the best (61.14, nobyp58_p7b_oc161.fs) HUNG after
     "6912KB memory"** — exactly where the 61.52 WBUF image hung — while
     the flashed FM image (reported 61.35), loaded the same way in the
     same session, booted to `username:`. Three DLINE/WBUF placements now
     fail on silicon at reported clocks the base core runs at (and one at
     54 MHz with +6.25): **the WBUF failure at speed is NOT this cone and
     not the report's business** — something the data-line traffic does
     breaks on silicon at >= 54 MHz in some placements. Next: capture it
     (the card console, hang_report), not more cuts.
   - **Base+FM+NOBYP** (the flash image's sources plus the cut, 94 %
     logic): 55.64-57.49 — worse; with the I head gone the D-tag head
     (keys_d1 -> sdat/pc_jmp) leads. NOBYP does not help the shipped core.
   - **CORRECTED BY §13: the hang IS timing** — the same placement runs at
     a lower clock. "Not the report's business" above was wrong.

13. **THE HANG CAPTURED (2026-12-04): THE SAME PLACEMENT RUNS AT A LOWER
   CLOCK — the WBUF failure is TIMING, and Gowin's report is optimistic by
   more than 4 MHz on these netlists.**
   - **The disk counters first** (no rebuild: disk_report's Ctrl-] line).
     The hung image stops issuing disk ops at op 0Ah inside the boot
     loader (`o=000A f=0001 l=00005987`; a healthy boot passes op 0Eh at
     the same LBA and prints `Loaded OK` at ~op 40h; `f=0001` is normal, the
     power-up phase). The 54 MHz WBUF image (+6.25 reported) and the 61.52
     one die at RANDOM points from run to run: boot loader, op 4Eh after
     `Loaded OK`, or `osScheduler: illegal process`, trap 4Ch (E-stack) in
     osFileSystem. Random corruption, not a logic dead end.
   - **Sim ruled out the RAM model**: FULLIMG boot at 58 with GOWINRAM=1
     (the BSRAM's held output on a same-port write, the silicon behaviour)
     — DLINE+WBUF+NOBYP HALT(85h) at 304 ms, the base at 310 ms: healthy.
     (Every earlier FULLIMG run of the prefetch configs used the default
     new-data model; the unit benches cover Gowin RAM only without
     PREFETCH.) The synthesis netlist has no latches.
   - **HANG_REPORT debug builds** at 57.86 with FM report only 52.0-54.5
     (the debug logic on a 92 % chip); at 54.0 without FM 57.0-58.4: all
     four placements boot and run demo1 `-fsum 100` 50/50. The debug logic
     moves the placement; none of them reproduced the hang.
   - **THE DECISIVE TEST — same netlist, slower PLL.** Gowin builds are
     deterministic: the same sources and options give the same bitstream
     except its `Created Time` line (also why a rebuilt flash image has
     another md5). Changing ONLY the PLL's IDIV/FBDIV (CLK_HZ, BAUD_DIV
     and every derived constant kept) keeps the placement — 5 bitstream
     lines differ — while changing BAUD_DIV alone moves it. So the hung
     b8a/p7b placement (DLINE+WBUF+NOBYP+FM, OC 16.1, reported 61.14):
     | clock | result |
     |---|---|
     | 57.86 | hangs in the boot loader, 3/3 |
     | 57.0 (27 x 19 / 9) | passes `Loaded OK`, then stops, 3/3 |
     | 54.0 | boots; demo1 `-fsum 100` 50/50 |
     At 54 the console runs at 57600 x 54/57.86 = 53760 baud: the host
     sets it with termios2 BOTHER, which the 20K's BL616 bridge honours.
   - **So:** the failure is frequency-dependent on a fixed placement —
     plain timing. The real Fmax of b8a is about 56-57 MHz against a
     reported 61.14: the model is off by more than 4 MHz here and by more
     than 6 MHz for wb_54_166 (reported 60.25, fails at 54), against
     2-3 MHz for the base core. A uniform BSRAM clock-to-out penalty does
     not separate good from bad in the 400-path reports (b0 vs b8a); the
     mis-modelled paths may lie below the reports' cut. **The margin rule
     is netlist-dependent: DLINE+WBUF needs more than +4.**
   - Tools (in ~/dev/kronos-backups/2026-12-03-dir8-dline/hang/):
     build_pll.sh (an image's placement at another PLL setting = a real-
     Fmax bracket), pokeboot.sh/poke.py (Ctrl-] during a boot, BAUD= for a
     moved clock), doomboard.sh/doomrun.py (login + demo1 fsum, Ctrl-]
     after silence), hrdec.py (the HNG line).

14. **REAL Fmax MEASURED, SEVEN IMAGES (2026-12-04).** Each image rebuilt with
   only the PLL changed (same placement; the console at MHZ x 1e6 / 1004
   baud via termios2), demo1 `-fsum 100` 50/50 = pass:
   | image | design | reported | passes | fails | report error |
   |---|---|---|---|---|---|
   | A | base + FM (the flash) | 61.35 | 60.0 | 60.75 | 0.6-1.35 |
   | d4f | DLINE+WBUF+FM | 60.42 | **58.5** | 59.4 | 1.0-1.9 |
   | c9a | base+FM+NOBYP | 57.49 | 54.0 | 57.0 | 0.5-3.5 |
   | b8c / b8d / b8b / b8a | DLINE+WBUF+FM+NOBYP | 59.08 / 60.50 / 61.00 / 61.14 | 54.0 | 57.0 | 2.1-7.1 |
   - **d4f (OC 16.3, no NOBYP) is the first write-buffer image that runs
     at 57.86**: 50/50, 7165 realtics (one run). (The ~7945 compared here
     first was another mode; like for like the flash image does 7667 —
     §15: +7.0 %, not 10 %.) The WBUF images that hung (r1a, wb_54_166) were bad
     placements of the same kind of netlist, not a broken design.
   - Without NOBYP the report is 0.6-1.9 MHz optimistic (the old margin
     rule holds). Every NOBYP image is real-limited to 54-57 whatever it
     reports — NOBYP does not pay on silicon.
   - **The fit** (RPT_PATHS=3000 reports of the same placements, one extra
     delay per path class that explains all 14 runs): 3 of 3935 classes
     fit; the best = paths through the port-1 refill FSM's `rg1_vld`
     logic, +1.34..1.48 ns. In the NOBYP images its worst path is the
     D-tag compare (keys_d BSRAM -> hit_sel0) -> the rd1/refill logic ->
     adr_o / do1_rg_data (16.2-16.9 ns needed); in A and d4f that logic
     is reached only from registers (15.2-15.5). A candidate, not proven:
     3 fits in 3935 can be chance — test it by prediction on new draws.
   - Data, scripts, reports: ~/dev/kronos-backups/2026-12-04-real-fmax/.
     The BL616 bridge re-enumerates now and then (its ttyUSB number
     moves): conport.sh finds the console by interface; a run that loses
     the port is VOID, not FAIL.

15. **d4f SOAKED AT 57.86 (2026-12-04) — clean, +7 % DOOM, a flash
   candidate.** d4f = `CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1
   WBUF=1` from the tree (reported 60.42; real 58.5 passes, 59.4 fails,
   §14), md5 4934e04f. One boot: 8 x dry, then 13 x demo1 `-fsum 100`:
   **13/13 x 50/50**, realtics 7161-7226. The flash image measured the
   same way, and both in the played mode (`-gpu`: the panel, 8-voice
   effects, FM music; its frame sums equal between the two images):
   | | dry | DOOM headless | DOOM -gpu + music |
   |---|---|---|---|
   | flash (base + FM) | 51,416 | 22.94 fps (7667) | 17.50 fps (10054) |
   | d4f (DLINE+WBUF+FM) | 51,417 | **24.55 fps** (7166) | **18.84 fps** (9336) |
   | | +0.0 % | **+7.0 %** | **+7.7 %** |
   dry lives in the cache — the lines and the buffer do not touch it;
   DOOM gets the -6.3 % cycles/frame measured at 51 (§8). NOT flashed:
   the user's call — **FLASHED the same evening on the user's request
   (openFPGALoader -f --verify), COLD START PROVEN after a power cycle:
   login, dry 51.0-51.5K, demo1 -fsum 100 50/50 in 7221 realtics, -gpu
   50/50 in 9313, the host's kbusd 0 given up / 0 errors.** Margin: real 58.5-59.4 at 57.86 = +0.6..1.5 MHz,
   the flash image's own is +2.1..2.9 (60.0-60.75) — thinner. Logs,
   image: ~/dev/kronos-backups/2026-12-04-d4f-soak/.

16. **THE CLOCK PROBED (2026-12-05) — the ceiling is real, the cheap cuts
   are not.** Ceiling probes = the d4f config with `set_false_path -from
   [get_pins {cpu/cache/d_cache/<ram>/ram_ram*/CLK*}]` (the start points
   vanish from the report; the tool must be OVERCONSTRAINED or it stops at
   the target):
   | false-pathed | OC 16.3 | tight OC |
   |---|---|---|
   | nothing (d4f) | 60.42 | 59.46 (15.5) |
   | I side (keys_i, data_i) | 60.48 | — |
   | D side (mru_d, keys_d0/1, data_d*) | 61.54 | **64.19** (15.5) |
   | both | 61.71 | **65.54** (15.3) |
   **The D-cache RAM outputs are the wall: without them +4 MHz.** Behind
   them: the I side (data_i -> decoder, keys_i -> fetcher, ~64.2) and
   mem/ready -> the fetcher (~65.5). The D families: mru_d -> the read
   word's way mux -> d0_out -> z_bus -> the ALU compare / x_bus -> a0_bus
   -> the RAM address / pc_red -> the I-tag address (load data used in its
   own cycle); keys_d1 -> hit_sel0 -> port 0's issue -> the arbitration ->
   adr_o / dat_o (the §14 fit candidate); mru_d -> st1_we -> the RAMs'
   write enables and fwd_to.
   - **Two "neutral" cuts tried, both LOSE** (same logic, sim-clean):
     MRUX (the MRU bit x5 in its BSRAM word, the way mux moved behind
     d0_out; FULLIMG GOWINRAM CLK=58 HALT(85h) at 301 ms) and BlockRam's
     fwd_to split into registered eq/we flags (alone: 53.95 at OC 16.3).
   - **THE DRAW NOISE, measured** (reported Fmax over OC_PER 15.9-16.7):
     d4f's netlist 57.3 / 58.0 / 59.2 / 59.4 / **60.42** (mean 58.9 — the
     flash image is the best of five draws); MRUX 55.0-60.1 (mean 57.3).
     The scatter (±1.2 MHz, and the whole wall moves, I side included) is
     larger than any one-LUT cut, so a cut must be judged on >= 5 draws,
     and only a cut that REMOVES a family (the probe's +4) shows through.
   - What would remove the D families: the read word registered before
     use (a load-use bubble — the cycles §1 counts) and port 0's issue a
     cycle after the compare (a new state that waits on port 1 and the
     drain; +1 cycle a D miss). Both cost cycles against a +3..6 % clock
     (60.0 / 60.75 at real margin), and each lands under the same noise.
   - Tools: ~/dev/kronos-backups/2026-12-05-clock-probe/ (probe.sh, wb.sh,
     top.py = the report's worst path per start->end class, results.txt).
   - **MRUX IS A NOISE TWIN:** its builds have EXACTLY d4f's LUT and FF
     counts (18935 / 7554) — synthesis folds the five copies and the moved
     mux back into the same logic. Its draws (mean 57.3 vs 58.9) are what
     renamed signals alone do to the placement: **the means of five draws
     differ by ~1.6 MHz from noise alone.**
   - **DLYISS = the delayed miss issue, tried and LOST.** Port 0's CACHE
     cycle only records its bus cycle (iss_k: read / write / line fill, the
     victim's key + dirty bit); a new ISSUE state puts it on the bus from
     registers and does the miss's tag write and the buffer copy there; a
     fetch refill started in the deciding cycle sends ISSUE back to CACHE
     (nothing committed, the snoop re-decided). Sim-clean: FULLIMG CLK=58
     HALT(85h) at 302.9 ms on both RAM models, no assert. The keys_d ->
     adr_o family left the top — and the wall did not move: five draws
     **52.8 / 55.0 / 55.3 / 56.3 / 57.8 (mean 55.3)**, the top again
     mru_d -> z_bus (18.1 ns), keys_d1 -> the fetcher, adr_o -> the FM
     trigger / io_q. +77 LUTs on a 92 % chip. Taking ONE family out does
     not show through; the probe's +4 needs every D family out, and the
     biggest is the load word used in its own cycle (a bubble on every
     load). **Verdict: the clock lever is closed at 57.86 on this chip.**
     The code (MRUX, DLYISS, the sim names) is in the backup's
     mrux_dlyiss_sim.diff, not in the tree.

Benches at every step: boot sim, run_cache_checks, run_strap, sim/quot,
dhrystone cycle count vs this file's budget; silicon: dry ×8, demo1
checksums + `-perf` splits, the 95-minute soak before any adoption.
