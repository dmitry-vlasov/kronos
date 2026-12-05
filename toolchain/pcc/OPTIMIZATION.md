# pcc code-quality plan: closing the C-vs-Modula gap on Kronos

2026-08-25. Status as of 2026-08-26 (post-ABI-correction): **CAMPAIGN
COMPLETE ON THE SOUND ABI.** Board dhrystone 7,408 -> 12,951 (Modula
14,925: **gap 1.16x**, was 2.01x); VM 1025.8 -> 538.7 instr/iter
(**1.15x**, was 2.19x); kmm set-100000 228.8 -> 136.3 s.  The T2 E-stack
convention proved UNSOUND for K&R arity mismatches and is opt-in `-f`
only; its 1.07x/14,079 stands as the -f benchmark number for arity-clean
programs.  Eleven correctness gates green on VM AND hardware; the
toolchain itself now SELF-HOSTS on the machine (toolchain/pcc/rt2/ = /usr1/c2;
the ANSI world rt3/ = /usr1/c3 too).  Full history in the entries below.

**2026-11-26 ADDENDUM: `pcc -q`** emits `quot 1` / `quot 3` for signed `/`
and `%` (ANSI truncation) and compares unsigned values unsigned; the default
stays the 1988 flooring DIV/MOD.  DOOM is built with it.  This supersedes
the "emission NOT switched" notes below (ANSI-FRONTEND.md, last section).

**2026-08-29 CORRECTION: R10 shipped with a correctness bug** -- for
string literals under 4 bytes its inline fast path leaked two words onto
the expression stack, and `store` (= SaveAStack) then flushed them into
the next call's frame, shifting every argument.  That is the whole of the
`osScheduler: illegal process` / TRAP 4Ch memory corruption that had been
blamed on a_asm/lnk and on the OS since July.  Fixed; see the 2026-08-29
entry under Tiers.  Performance numbers above are unaffected (the leak
only ever occurred on the W == 0 path, which emits no `move`).

## The measured problem

Dhrystone 1.1, same algorithm in both languages, same machine:

| where                        | Modula-2 (`dry`) | C (`dry3`)  | ratio |
|------------------------------|------------------|-------------|-------|
| OneChipBook board, wall clock| 14,925 dhry/s    | 7,408 dhry/s| 2.01x |
| VM, instructions/iteration   | 468              | 1026        | 2.19x |
| VM, data reads/iter          | 226              | 463         | 2.05x |
| VM, data writes/iter         | 159              | 293         | 1.85x |

The VM executes one instruction per step -- no cache, no clock. The 2.19x
instruction ratio matching the 2.01x board wall-clock proves the whole gap is
**codegen**, not hardware. The wall-clock being slightly better than the
instruction ratio means C's extra instructions are cheap ones; removing
instructions converts ~1:1 into speed.

## Where C's extra 558 instr/iter go (opcode-histogram diff)

| bucket                                  | C     | M2   | delta | cause |
|-----------------------------------------|-------|------|-------|-------|
| byte/string LXB,SXB,STOT,LODT,COPT      | 173   | 23   | +150  | char-at-a-time strcpy etc. |
| LI0 + INC1 + LLA (byte-access template) | 226   | 15   | +211  | ~14-instr per-byte copy idiom |
| call machinery ENTR,RTN,STORE,DECS,DROP | 98    | 47   | +51   | C activation records + E-stack spills |
| NOT (boolean materialization)           | 38    | 5    | +33   | `cmp; jcnd; li 1/li 0` instead of using cmp's value |

Modula copies the 30-char string with one block `MOVE`; C's `strcpy` runs a
~14-instruction template per byte (roughly 420 vs 2 instr/iter on that line
alone). pcc itself compiles *struct* assignment to `li n; move` -- only the
clib byte loops are the problem. clib's `strcmp` already uses inline-asm
`comp`; `strcpy`/`strlen`/`memcpy` do not.

## Tiers

### Tier 1 -- library + peephole (days; expect dhrystone 2.2x -> ~1.5x)
1a. **clib word-wise string ops** (`crts/clib.c`): rewrite `strcpy`, `strlen`,
    `memcpy`, `strcat` with the block `move` opcode / word-at-a-time zero-byte
    scan on the aligned fast path (same inline-`asm` idiom `strcmp` already
    uses); byte loop stays as the unaligned fallback. Pure library change; no
    compiler risk; benefits every program via relink/redeploy of clib.
1b. **Byte-access peephole** (dopcc `match.c`/`local2.c`): fuse the
    `lla; inc1` post-increment, drop the redundant `li 0` base word.
1c. **Boolean values without branches** (dopcc): relational ops (EQU/NEQ/...)
    already leave 0/1 on the stack; in value context emit them directly
    instead of the CCODES branch template `jcnd; li 1; jump; li 0`.

### Tier 2 -- finish the Modula calling convention (weeks; general win)
The `-f`/`m2calls` E-stack convention exists since 1988 but is HALF-wired:
callee side emits `li 0; store` / `slw 5` (code.c ~186), caller side still
emits `entr 5; ...; store; li n; decs` unless the callee is declared
`modula` (gencall in local2.c, FORTCALL path). Finish the caller side, make
`-f` the default, keep the memory convention for varargs (printf!) and
too-deep E-stack cases. NOTE: changes arg order/frame offsets -- clib inline
asm (`llw 5/6`) must be revisited; everything must be rebuilt together.
Add inlining for single-expression leaf functions if time allows.

### Tier 3 -- real optimizer (months)
CSE (Proc1 reloads `PtrParIn->PtrComp` 14x), keep pointers/array bases live
on the E-stack across statements, use the fast local slot 4 (Modula leans on
LLW4/SLW4; C never touches slot 4).

Tier-3 ROUND 1 (2026-08-25): `bin/aopt.py`, a peephole pass over the emitted
.a text (pcc | aopt | asm) -- deliberately OUTSIDE the compiler: optional,
diffable, zero compiler risk. Rules, all stack-safe by construction (a window
must be pure ops and may never consume stack items that predate it):
  R1 adjacent duplicate pure unit (net +1): second copy -> `copt`
     (catches `llw 5; lsw 0; llw 5; lsw 0` -- the Proc1 shape)
  R2 store-then-reload `slw N; llw N` -> `copt; slw N` (same for sw/lw)
  R3 `jump Mx` directly before `Mx:` -> deleted
Full protocol applies: rebuild world, VM gates + histogram, board gates +
timings + kmm. Native (on-board) port of aopt = later, once proven.
- 2026-08-25: aopt hit counts on the Tier-2 code: dry3 3xR1+10xR2, kmm
  4xR1+43xR2, clib 34xR1+84xR2+1xR3 -- modest (R1 only sees ADJACENT
  duplicates), but every hit removes a memory access, most in hot paths.
  Optimized dry3 assembles + links (996 -> 992 B). Integrated into
  build_host.sh as `pcc | aopt.py` (with pipefail).
- 2026-08-25: T3-round-1 MEASURED (VM): dry3 800.7 -> 797.7 instr/iter,
  reads 343.4 -> 339.4, gap 1.70x. VM gates ALL PASS (strtest/btest/
  fltest/dry3). Small on dhrystone as predicted by the 13 hit sites;
  board + kmm verdict pending. Round-2 candidates for real CSE weight:
  non-adjacent windows with store-barrier analysis, and cross-statement
  pointer-chain caching in pass 2 (the Proc1 14x reload needs BOTH).
- 2026-08-25: **MX ADOPTIONS ROUND 1 IMPLEMENTED (P1/P2/P3-lite/P6):**
  P1 = reader.c case NOT split out: `!x` as value emits child + one `not`
  (Kronos NOT is boolean-ize) -- verified: `c=!a` is 3 ops, the M999 branch
  dance is gone; plus aopt R4 (cmp+not -> inverted cmp; `!(a<b)` -> geq)
  and R5 (not-not -> nothing).  P3-lite = aopt R6 (`add; lsw 0` -> `lxw`)
  and R7 (`add; <pure window>; ssw 0` -> `<window>; sxw`) -- one-op indexed
  access without touching the compiler.  P2 = code.c optim: unsigned MOD
  2^n -> AND mask (new case MOD); unsigned DIV 2^n -> shr DEFERRED: Kronos
  SHR is ARITHMETIC (VM 0x8D), the existing unsigned-shift path
  (`li -mask; and; li n; ror` -- verified CORRECT) costs 4 ops vs div's 2,
  so it's an instruction-count pessimization with unknown cycle payoff.
  P6 = ALREADY EXISTED: declared-void functions emit bare `rtn` (efcode
  guards li 0 on BTYPE!=UNDEF) and their call sites emit no `drop`
  (verified with voidtest.c) -- it's opt-in via `void` declarations, which
  our K&R sources simply never used.  umtest.c added to the gate set for
  the MOD reduction (incl. top-bit-set unsigned + signed non-reduction).
- 2026-08-25: mx-adoption round MEASURED (VM): dry3 797.7 -> 792.7
  instr/iter, gap 1.69x; ALL gates green incl. the corrected umtest.
  aopt hits this round: kmm 99xR6(lxw) + 53xR7(sxw) -- the verifier's
  symbol/proof tables are exactly the indexed-access pattern; dry3 only
  1xR6+2xR7 (few array sites). Board verdict pending.
- 2026-08-25: TOOLCHAIN TRAP (cost two build failures): the opcode defines
  exist in THREE places -- include/instr.h, include/mkinstr.h, and LOCAL
  COPIES in doasm/ (build.sh does `cp -f ../include/*.h .`). asm1.c
  includes **mkinstr.h**, not instr.h. Adding an opcode mnemonic means:
  define in BOTH include/ headers, re-copy into doasm/, then rebuild asm.
- 2026-08-25: mx-adoption FINAL round: aopt R8 (`li 0; equ` -> `not`, the
  mx comp0 idiom) + R9 (`li 0` + add/sub/or/xor identity -> deleted);
  `quot` mnemonic added to the assembler ("quot", O_NUM, table END 94->95,
  QUOT=0xE3 in instr.h) + qtest.c probes whether the FPGA microcode
  implements it (ANSI truncating division) -- emission NOT switched either
  way (semantics change = its own decision). P4/P5/P7 formally closed as
  DEFERRED/SKIPPED with blockers documented in MX-STUDY.md's "Adoption
  status" section (P4: no label-address-in-data in the asm; P5: 1-byte
  forward-only displacement vs the O_JLAB machinery; P7: ~zero yield vs
  clib-asm churn).
- 2026-08-25: FINAL-round VM histogram: 791.7 instr/iter (gap 1.69x) --
  the complete campaign progression: 1025.8 -> 835.7 -> 832.8 -> 800.7 ->
  797.7 -> 792.7 -> 791.7. All six VM gates green incl. qtest (VM quot).
  Board round (hardware quot probe + timings) pending.
- 2026-08-26: **BOOTSTRAP CLOSED: 17/17 .o AND 17/17 .cod BYTE-IDENTICAL.**
  The native toolchain compiled its own complete source set ON KRONOS
  (ct/co over all 17 modules, linkc2 relink) and reproduced itself
  exactly, modulo only the 4-byte build-timestamp words -- aopt.cod
  included (the ported optimizer reproduces itself).  The SECOND-
  generation (natively-relinked) toolchain then compiled qtest, which
  passed.  Two pitfalls en route, both now encoded in the scripts:
  (1) the native co.@ must preprocess with the SAME defines as the host
  build (-Dkronos -DexcII everywhere; +-DKRONOS2 -DBUG4 for the pcc
  modules via ct.@) -- without them BUG4's debug code compiles back in
  and the .o balloons 10-30%; (2) angle includes need -I. with the
  headers staged flat.  vmdrive.py now detects a dead VM instead of
  spinning (an OS-session 4Ch cascade killed one sweep mid-run --
  chunked per-session sweeps are the robust pattern).
- 2026-08-26: **SOUND-ABI RE-MEASUREMENT + SECOND BOOTSTRAP DEPLOYED.**
  VM: dry3 538.7 instr/iter (rd 246.3, wr 172.2) = 1.15x vs mx; board:
  12951/12826/12943 = 1.16x vs Modula's 14925; kmm (the kmm.c slurp
  verifier, then at the repo root, now `mmbuild/kmm.c`; `asm -h 24000` -- the -h flag replaces the ad-hoc asm24k
  binary) 136.3 s / 0 FAILED.  The soundness tax vs T2 is ~6%.  All 11
  gates green on VM and hardware, and the sound-ABI world is DEPLOYED to
  the board at /usr1/c2 (legacy /usr1/c untouched): 17 toolchain .cod +
  clib + headers + cc.@/co.@/cw.@ -- **`cc qtest` compiled natively ON
  THE FPGA and passed.**  Native closure sweep (all 17 modules
  recompiled by the native toolchain, byte-compared) running in the VM;
  criterion: .o/.cod identical mod the 4-byte timestamp (.a text differs
  benignly in negative-constant spelling, .i in # line markers).
- 2026-08-26: **THE T2 E-STACK CALLING CONVENTION IS UNSOUND FOR K&R C --
  DEFAULT REVERTED to the memory convention** (discovered by the native
  bootstrap: the cross-built toolchain .cods all died with TRAP(4Ch)
  E-stack over/underflow).  Root cause, proven by tests/amtest.c: a call
  passing FEWER args than the callee's arity -- `uerror(109)` vs
  `uerror(131,n)`, routine 1988 practice and legal K&R -- leaves the
  T2 callee popping values the caller never pushed; enough such calls
  and the E-stack over/underflows.  The memory convention tolerates
  arity mismatch by construction.  (Function POINTERS, the first
  suspect, are actually FINE under T2 -- tests/fptest.c proves it; the
  campaign corpus simply never contained either construct.)  Changes:
  pcc default m2calls=0 (`-f` re-enables per file, arity-clean code
  only); asm's _main template is now DUAL (memory default, `asm -f` for
  the E-stack one -- programs hang at startup when _main's protocol
  doesn't match main()'s ABI); aopt R10 got a second matcher for the
  memory-convention call shape (`entr/lsta/shl2/<dst>/store/li/decs/cx
  strcpy/drop`), R11's pattern is convention-independent.  fptest +
  amtest are now durable gates; tests/build_tests.sh builds the whole
  gate suite reproducibly.  Cost of the revert per the T2 round's own
  measurements: ~4% VM instructions, ~0 board wall-clock (T2's board
  delta was NEGATIVE).  Re-verified: all 9 gates + dry3 green in the VM
  on the sound ABI; corpus identity gate 50/50 for the aopt C port.
- 2026-08-29: **R10 HAD A CORRECTNESS BUG AND IT WAS THE `illegal
  process` / TRAP 4Ch MEMORY CORRUPTION.**  The inline fast path pushed
  the word move's two operands (`dst;shr2` and `lsta Mlit`) *before* the
  `if (W > 0)` that emits `li W; move`.  A literal under 4 bytes ("",
  "x", "xy") has W == 0, so nothing consumed them and **two words were
  left on the expression stack**.  `store` is SaveAStack -- it flushes
  the WHOLE stack into the callee's frame -- so the next call's frame
  ended two words high and the callee read the leftovers as its
  arguments.  In clib that call is `strcat(p, seed2)` inside `tmpnam`
  (after `strcpy(p, P_tmpdir)`, and P_tmpdir is ""), which therefore got
  **the string pool's WORD address as its destination**; `sxb` divides a
  byte address by 4, so it wrote at ~G/4 -- straight into whatever module
  was loaded down there -- clobbering a procedure table, then a wild `CL`,
  then the timer trap vector, then `osScheduler: illegal process`.
  `tmpfile()` is what a_asm uses for its Pass1 scratch files, which is
  why a_asm/lnk looked guilty for weeks.  FIX: emit the two operands only
  together with the `move` (rt3/aopt.c + rt2/aopt.c + bin/aopt.py, both
  the memory-convention and the `-f` E-stack shape).  Only clib was
  affected in this tree (tmpnam and strftime); all 17 toolchain modules
  re-cross-build byte-identical, only aopt.o changes.  littest.c grew
  `argck` checks -- it had the "" and "xy" cases already but its own
  `ck()` calls right after them were the ones being fed garbage, and a
  nonzero garbage `cond` reads as "true", so the gate passed while
  testing nothing.
- 2026-08-26: **R11 CLOSED ON HARDWARE -- NEAR-PARITY: dry3 =
  14079/13957/13955 (mean ~13997), i.e. C at 1.066x of Modula's 14925
  (best-vs-best 1.060x)** -- from 2.01x at campaign start. wptest +
  littest PASS on silicon. kmm/clib binaries unchanged from the R10
  deployment (R11 is opt-in and never applied to libraries), so their
  R10 numbers stand. CAMPAIGN GRAND TOTALS: dhrystone 7408 -> 14079
  best (+90%), hardware gap 2.01x -> 1.07x, VM 1025.8 -> 511.6
  instr/iter (2.19x -> 1.09x), kmm 228.8 -> ~132-136 s. The remaining
  ~43 instr/iter vs mx is the no-CSE tail (LLW5 reload spread) -- the
  true months-scale Tier 3.
- 2026-08-26: **R11 MEASURED (VM): dry3 531.6 -> 511.6 instr/iter, gap
  1.14x -> 1.093x** -- within 1 instr/iter of the ~510 projection (the
  ~22/iter void-call ABI tax: 11 caller `drop`s + 11 callee `li 0`s).
  Data traffic now at parity-class levels: rd 242.3 vs mx 226.0, wr
  162.1 vs 158.8. All EIGHT VM gates green (strtest/btest/fltest/
  umtest/qtest/littest/wptest/dry3).
- 2026-08-26: **R11: whole-program void elision in aopt**
  (`wholeprog_void`, opt-in via AOPT_WHOLEPROG=1 -- NEVER for
  libraries, single-program builds only; clib keeps the value ABI).
  dry3's K&R typeless functions all return a value nobody reads;
  eligibility per function: not address-taken (no `lpc`), >=1 in-file
  call site, EVERY call site is `cx F` + `drop`, EVERY `rtn` preceded
  by `li 0`. Then both halves are deleted: the `li 0` before each
  `rtn` and the `drop` after each call. main() is excluded by the
  >=1-site rule. New durable gate toolchain/pcc/tests/wptest.c
  (side-effect-only + early-return eligible; used/mixed-use functions
  must keep the ABI) -- must be BUILT with AOPT_WHOLEPROG=1. Default
  aopt flags produce byte-identical output (verified on all 6 prior
  tests). Spot-check: Proc7 epilogue `ssw 0; rtn` (li 0 gone), call
  sites `cx Proc7` with no drop.
- 2026-08-26: **R10 CLOSED ON HARDWARE -- THE HEADLINE RESULT OF THE
  CAMPAIGN: dry3 = 13419/13473/13417 (mean ~13436, +42% in one round),
  i.e. C at 1.11x of Modula's 14925 ON THE SAME SILICON, matching the
  VM's 1.14x instruction ratio.** The instr->wall-clock correspondence
  held because R10 REMOVES memory traffic (rd -97, wr -47 per iter)
  rather than reshaping it. All six gates PASS on hardware incl.
  littest; kmm 136.5 s / 0 FAILED (flat, as predicted -- no literal
  strcpy in its hot path). CAMPAIGN GRAND TOTALS: dhrystone 7408 ->
  13436 (+81%), hardware gap 2.01x -> 1.11x, VM 1025.8 -> 531.6
  instr/iter (2.19x -> 1.14x), kmm 228.8 -> ~132-136 s.
- 2026-08-26: **R10 MEASURED (VM): dry3 791.7 -> 531.6 instr/iter, gap
  1.69x -> 1.14x** -- far beyond the ~610 projection (the full per-site
  cost of the replaced call chain was larger than estimated). Data
  accesses now nearly IDENTICAL to mx: rd 242.3 vs 226.0, wr 162.1 vs
  158.8. All seven VM gates green incl. littest. C is within 14% of the
  native Modula compiler on Modula's most favorable benchmark. Board
  verdict pending.
- 2026-08-26: **R10: strcpy-of-LITERAL intrinsic in aopt** (user-requested
  "compile fixed-size string cases like Modula"). Pattern `lsta Mx; shl2;
  <pure dst window>; cx strcpy; drop` (statement context only) rewrites to
  an alignment-GUARDED inline: fast path = `dst;shr2; lsta; li W; move` +
  up to 3 sxb tail stores whose byte VALUES are static (read from the
  literal's own .dat line, octal escapes decoded); slow path = the
  original call. dst window is pure so it's duplicated, not stack-juggled;
  fresh labels allocated above the file's max. Host-verified: both dry3
  sites fire (guard/move/tail exactly as designed, tail bytes correct);
  littest's 6 statement sites fire, its value-context site correctly
  skipped. Tests now DURABLE in toolchain/pcc/tests/ (the scratchpad wipe
  ate the originals -- lesson learned). Expected: dry3 ~792 -> ~610
  instr/iter (gap ~1.30x); kmm unaffected (no literal strcpy in hot code).
- 2026-08-25: **MX ADOPTION COMPLETE -- FINAL ROUND CLOSED ON HARDWARE.**
  All 5 gates PASS on silicon, headlined by **QTEST: the FPGA microcode
  implements `quot` with ANSI truncating semantics** (-77/4 = -19,
  -77 rem 8 = -5 verified on the board). ANSI signed division is now a
  hardware-verified OPTION (asm mnemonic in place; pcc emission remains a
  deliberate future decision). dry3 9439/9446/8872 (best 9446 -- flat vs
  the mx round's 9436, as the -1 instr/iter predicted; the 8872 dip is
  the known conflict-level lottery). kmm 134.7 s, 0 FAILED (131-135 s
  band). CAMPAIGN CLOSED: everything adoptable from mx is adopted or
  formally dispositioned; dhrystone 7408 -> ~9440 best (+27%), kmm
  228.8 -> ~132 s (1.73x), VM gap 2.19x -> 1.69x, six correctness gates
  green at every stage on both VM and hardware.
- 2026-08-25: **MX-ADOPTION ROUND CLOSED ON HARDWARE.** All 4 gates PASS;
  dry3 = 9330/9368/9436 (mean ~9378 -- a NEW LEVEL, +6% over the T3
  round's ~8750 mean; the VM instruction delta is only -5/iter, so part
  of this is a favorable cache-layout roll -- but three same-boot runs
  all >9300 is solid). kmm set-100000 = 132.4 s, 0 FAILED -- flat vs
  131.0 (the 152 lxw/sxw sites don't dominate the verifier's cycle
  budget). CAMPAIGN TOTALS: dhrystone 7408 -> ~9378 (+27%), VM gap
  2.19x -> 1.69x, kmm 228.8 -> 132.4 s. Remaining mx adoptions: P4
  (switch tables, needs asm label-data), P5 (orjp/andjp), P7 (L+4
  params); plus the quot hardware probe for ANSI division.
- 2026-08-25: PLATFORM SEMANTICS DOCUMENTED (surfaced by umtest, NOT a
  regression): Kronos `div`/`mod` are FLOOR-division ops (Modula
  semantics): -77/4 = -20, -77%8 = 3, where ANSI C wants truncation
  (-19/-5). pcc has emitted them since 1988; K&R left negative division
  machine-dependent, so this is a conforming K&R platform quirk -- but a
  PORTING HAZARD for ANSI-assuming code (e.g. DOOM's negative division).
  ANSI semantics are available via the `quot` op (CPU>=2) if ever needed:
  needs an asm mnemonic + FPGA-microcode verification. umtest now asserts
  the platform's actual floor behavior.
- 2026-08-25: P1 BUG FOUND+FIXED before it shipped: order()'s `case NOT:`
  is reached not only by true NOT nodes but by ANYTHING the match table
  rewrites with `REWRITE, NOT` -- i.e. our 1c float-relational rows! The
  unguarded inline handler treated an EQ/LSS node as unary: dropped its
  right operand (cerror 209 "wasted space" leak audit at function end --
  which fires FAR from the culprit expression) and silently emitted wrong
  code (fn2.c's float compare vanished). Fix: inline path only when
  `p->in.op == NOT && !ISFLOAT(child)`; everything else falls through to
  the CCODES branch path. LESSON for this switch: case labels here match
  the REWRITE code, not the node's own op.
- 2026-08-25: **MX STUDIED — see MX-STUDY.md** (the Modula compiler's full
  optimization inventory, verified against a disassembly of its dry.cod;
  tool = a scratchpad mxdis.py, NOT kept in the repo). Headlines: mx has NO real CSE either (its
  Proc1 reloads pointers 9x); its wins are lazy address folding, a one-deep
  access cache (≈ our aopt), compare-inversion instead of `not`, power-of-2
  div/mod, one-op indexed access (lxa/lxw/sxw), CASE jump tables, orjp/andjp,
  and no-value procedure returns. Prioritized pcc adoptions P1-P7 in the
  study; pcc already matches mx on calls, spills, loops (ours better), and
  block struct moves.
- 2026-08-25: **T3-ROUND-1 CLOSED ON HARDWARE.** Gates ALL PASS in
  /usr1/c2; dry3 8868/8561/8832 (best board config yet -- T1c was 8720,
  T2 8562 -- though the ~3.5% spread is the layout lottery again after
  fresh pushes); kmm set-100000 = 131.0 s, 9135 proofs 0 FAILED (flat vs
  T2's 131.3 -- 47 peephole sites are noise against 9135 proofs of work).
  VERDICT: adjacent-only peepholing is correctness-cheap but yield-poor
  (~0.4% instr). The remaining 1.70x vs Modula is spread thin across
  hundreds of small reload sites -- closing it needs the round-2 dataflow
  work (store-barrier windows + cross-statement pointer caching), a
  genuinely larger project. Board /usr1/c2 now runs the full T1+T2+T3
  stack; /usr1/c remains the old-ABI native-toolchain world.

## Measurement protocol (do this after every change)

- VM opcode histogram: `KRONOS_OPHIST=<file>` (vm/int/src/Memory.{h,cpp},
  VM.cpp; SIGUSR1 = dump+reset section). Driver:
  `vm/int/tools/ophist_run.py`; report: `vm/int/tools/histrep.py <file> 1
  <loops>`.  Reference histograms are kept in `measurements/`: `dry_m2.hist`
  (Modula `dry`), `dry3_r10.hist`, `dry3_r11.hist` (after aopt R10/R11, on the
  T2 E-stack ABI of the time, now `-f`) and `dry3_soundabi.hist` (the default memory convention).
  dry3 disk: xd2 copy + `bench/` dir with dry3.cod, c_run.cod, clib.cod,
  env.cod, **k_run.cod** (forget k_run and the loader says
  `#run "dry3"(get("k_run")): no such entry`).
- Board: push changed files over UART (`tools/uart/README.md`), rebuild if
  needed, run `dry3` (1M loops) via `tools/uart/dhrytime.py`; Modula baseline
  via `dry` (100k loops, self-reports).
- Correctness before speed: string-function test program across alignments +
  lengths in the VM; then kmm on set-*.mm as the big-program regression.

## Expected end state
Tier 1: dhrystone ~1.5x. Tier 1+2: ~1.2-1.3x vs Modula; typical non-string C
should land near ~1.2x. Exact 1.0x is not reachable -- mx is an optimizing
native compiler, pcc is a portable 1980s one -- but the practical porting
penalty disappears.

## Status log
- 2026-08-25: plan recorded. Baselines above measured (board + VM histograms).
- 2026-08-25: Tier 1a started. `crts/clib.c`: strlen (word-scan zero-byte
  detect), strcpy (fast strlen + ONE `move` + 0..3 tail bytes), memcpy
  (`move` + tail) -- aligned fast paths, byte-loop fallbacks kept. Generated
  .a verified: local slots match the inline `llw 9`, casts emit shr2/shl2,
  0x01010101/0x80808080 constants correct. New `crts/build_host.sh`
  cross-builds the runtime (mirrors make.@; also links c_run.cod/env.cod
  standalone). LEARNED: clib.lib (4164 B) is only a symbol INDEX -- programs
  call clib via CX at runtime, so deploying = replacing clib.cod; .lib only
  matters for future links. GOTCHA: mkxd.py `import` called twice on one
  volume loses the first import's root entry -- stage everything as ONE
  import with subdirs. GOTCHA 2: the deployed c_run.cod / k_run.cod are
  MODULA modules (bridge/*.m built by mx), NOT products of crts/c_run.c --
  never "rebuild" them with clink (a first attempt did, got an empty shell
  and TRAP(4Ch) at startup). Deploy = new clib.cod + untouched runtime trio.
- 2026-08-25: Tier 1a CORRECTNESS VERIFIED in the VM: strtest (16 alignment
  combos x 70 lengths, canaried) = ALL PASS against the new clib.cod, on the
  proven old runtime trio. Key-compat proven too: OLD-linked binaries load
  and run against the NEW clib.cod -- on-disk .cod need no relink.
- 2026-08-25: **Tier 1a MEASURED (VM)**: dry3 1025.8 -> 835.7 instr/iter
  (-19%); gap vs Modula 2.19x -> **1.78x**. Data rd 463->348, wr 293->220
  per iter. The byte-template opcodes collapsed as designed: LI0 82->33,
  INC1 71->26, LLA 73->34, LXB 33->8, SXB 31->3, STOT 35->5, LODT 31->0;
  the word-scan shows up as AND 2->21, XOR 0->8. Board measurement
  next (deploy = push clib.cod via the new hex receiver tools/uart/rx2.m +
  rx2send.py; binary-safe, since 0x1C would be eaten by the keyboard layer).
- 2026-08-25: **Tier 1a CLOSED ON HARDWARE: dry3 7408 -> 8372 dhry/s (+13%)**,
  gap vs Modula 2.01x -> 1.78x == exactly the VM instruction ratio, so
  instruction count converts ~1:1 to wall clock. Deployed over UART: rx2
  hex-push of clib.cod (19384 B, checksum-verified), prompt-aware cp swap
  (Excelsior cp asks "<name> ?" for EVERY copy -- answer y, or the next
  command's first chars get eaten as the answer), strtest ALL PASS on
  hardware, old clib kept as /usr1/c/clibold.cod. Board deploy lesson: ex
  typing corrupts >1.5KB files; push text via rx, binaries via rx2.
- 2026-08-25: Tier 1c started (relationals-as-values): routing understood --
  bare relationals default through match.c `OPLOG, DF(NOT)` into the
  cbranch+CCODES branch dance; NOT/ANDAND/OROR bypass the match table (the
  "don't go near the table" list in reader.c order()), so round 1 = a new
  OPLOG INTAREG template emitting the bare comparison (Kronos equ/neq/lss/
  leq/gtr/geq leave 0/1 on the stack; VM NOT is Push(Pop()==0)) + ioptab
  entries for the relational mnemonics. NOT-as-value left for round 2.
- 2026-08-25: **Tier 1c WORKS**. Three edits: (1) local2.c ioptab += EQ..UGE
  -> equ/neq/lss/leq/gtr/geq (unsigned rows mirror ccbranches); (2) match.c
  new `OPLOG, INTAREG` STAREG/STAREG template emitting "O"; (3) match.c the
  KEY one -- the `OPLOG ... REWRITE BITYPE` row's visit mask FORCC ->
  FORCC|INTAREG, so a value-context relational gets its children evaluated
  and RETRIED (match() sweeps forward from opptr[op]; without this the
  MNOPE->FORREW path hit DF(NOT) first; found via a debug pcc built WITHOUT
  -DBUG4 and its -m match trace). `c=(a==b)` now = `llw;llw;equ;slw` -- no
  branch dance; dry3.a M999 labels 8 -> 4 (rest = NOT/ANDAND, round 2).
  VM gates GREEN: btest (relationals-as-values, 30 checks) ALL PASS +
  strtest ALL PASS with 1c-compiled binaries on the new clib.
- 2026-08-25: 1c MEASURED (VM): dry3 835.7 -> 832.8 instr/iter -- tiny on
  dhrystone, as expected (only ~1 value-context relational per iteration:
  Proc4's `BoolLoc = Char1Glob=='A'`; the one remaining M999 site is
  `!Func2(...)` = NOT-as-value, round 2). The value of 1c is generality:
  every `flag = (a<b)`-style expression in real C code drops 5 instructions
  and a pipeline of 2 jumps to 1. Round-2 candidates, by remaining weight in
  dry3: byte-access peephole (Tier 1b, LLA+INC1+LI0 still ~93/iter), call
  convention (Tier 2, ~50/iter), NOT-as-value (~6/iter).
- 2026-08-25: **1c ON HARDWARE: 8372 -> 8512 dhry/s (+1.7%)**, matching the
  VM delta. Running total for the day: dhrystone 7408 -> 8512 (+15%), gap
  vs Modula 2.01x -> 1.75x. Deployed 1c dry3.cod via rx2 (1100 B, 12 s).
- 2026-08-25: **Tier 1b REASSESSED -- demoted.** After 1a, the remaining
  LLA+INC1 (34+26/iter) is mostly `++i` on locals = the 2-instruction
  optimum on this ISA, and roughly half the LI0s (33/iter) are the
  `li 0; rtn` void-return convention -- i.e. call machinery, not byte
  addressing. The byte-template waste 1b targeted lived overwhelmingly
  inside the clib loops that 1a already replaced. **Next lever = Tier 2
  (E-stack calling convention), worth ~50-90 instr/iter.**
- 2026-08-25: **big-program regression PASSED on hardware**: kmm rebuilt with
  the 1c pcc (24MB heap via the new bin/asm24k variant), pushed via rx2,
  verified demo.mm (hand-written prop-calc .mm; cross-checked by compiling
  mmverify.c with plain gcc on the host) = 2 proofs 0 FAILED. NOTE: the card
  re-image wiped set-*.mm from the FAT, so the 139s set-100000 timing can't
  be re-run until the files are restored (SD swap, or a future fast bulk
  receiver -- 5.2MB needs line-rate UART, ~15 min at 57600 baud).
  **TIER 1 COMPLETE. Awaiting go-ahead for Tier 2.**
- 2026-08-25: **Tier 2 BUILT (E-stack call convention, default-on).** Edits:
  reader.c m2calls=1 (+`-F` = old convention); local2.c gencall -- m2calls
  callers push args RIGHT-to-left on the E-stack (genargs optcall path) and
  skip entr/store;$args/li/decs (ALL THREE old-convention emissions must be
  guarded -- missing the li/decs one corrupts S; caught by .a inspection);
  code.c prologue -- `li 0; store` for EVERY n>=1 function (store spills the
  whole E-stack, so varargs callers' extra actuals land contiguously =
  byte-identical frame layout to the old convention; also fixes the 1988
  n==1 slw-5 path that left S below the param); asm1.c _main template --
  E-stack calls to _getargs (C, clib.c:485 -- NOT the Modula bridge!),
  main, exit; the _stargs site stays old-style (bridge/c_run.m). ABI NOTE:
  old-convention .cod cannot call a new-convention clib -- deploy to
  isolated dirs; native on-board toolchain stays old-ABI. FOUND+FIXED a 1c
  latent bug: FLOAT relationals-as-values looped to cerror 255 (ANYFIXED
  template + the INTAREG BITYPE-rewrite row); fix = two REWRITE-NOT float
  rows so floats keep the fcmp branch path. New clib.cod is 1KB smaller
  (18356 vs 19384). eobl2 over-allocates frames by ~n+2 words under
  m2calls (maxoff includes params; paramoff saved but unused) -- safe,
  refine later.
- 2026-08-25: **Tier 2 VM GATES GREEN**: strtest + btest ALL PASS, dry3 runs
  to DHRY-DONE, all on the new convention end-to-end (new _main, new clib,
  new binaries). Code density bonus: every binary shrank -- clib -5%,
  dry3 -10%, kmm -11%. fltest.cod built for the float/fcmp runtime check.
- 2026-08-25: **Tier 2 MEASURED (VM): dry3 832.8 -> 798.7 instr/iter, gap
  1.78x -> 1.71x.** Less than the ~50-90 hoped: the caller side shed
  entr/li/decs/store-count, but the callee-side universal `li 0; store`
  costs one instr + writes n+2 words per call (data writes rose 220->240;
  n==1 functions went from one slw to a 3-word spill). Refinement ideas,
  descending value: (1) drop the `li 0` and put param 1 at L+4 -- saves an
  instr + a word per call but shifts EVERY param offset (big, mechanical);
  (2) restore the slw-per-param prologue for small fixed-arity functions
  (needs S fixed up so nested frames don't clobber params: entr must then
  cover params too -- i.e. use paramoff in eobl2); (3) void functions:
  drop the li 0/rtn + caller drop pair (ABI change on return values).
- 2026-08-25: FLTEST ALL PASS in the VM -- float relationals (values AND
  branches, fcmp path) verified at runtime on the Tier-2 stack; the 1c
  float regression is definitively closed.
- 2026-08-25: **Tier 2 ON HARDWARE: correctness fully green (strtest,
  btest, fltest, kmm demo ALL PASS in /usr1/c2) but the first timing run
  REGRESSED: 7751 dhry/s vs 8512.** The VM counts fewer instructions
  (798.7 vs 832.8) but hardware disagrees. Opcode diff T1c->T2: DECS 16->0,
  ENTR 34->18, STOT 5->0 (good), BUT STORE 14->19 -- and hardware STORE
  (SaveAStack) is a microcoded multi-word burst the VM models as one step;
  plus eobl2's fat frames (+n+2 words each) grow the stack working set ->
  D-cache pressure. Rerunning 3x first (perf-variance memory: dry floats
  between discrete conflict levels, never trust one run). If real, the fix
  is the slw-per-param callee prologue for fixed-arity functions (no STORE,
  no count word, no li 0; entr already covers params -- the mx shape),
  keeping the store prologue ONLY for va_alist functions (K&R caveat:
  callers passing more args than declared would break; require discipline).
- 2026-08-25: rerun verdict: T2 store-all spans 7475-7757-8361 across 4 runs
  (conflict-level variance is real) but even the BEST run trails T1c's 8512.
  IMPLEMENTED the refinement: code.c prologue = slw chain for 1<=n<=7
  (params popped into L+5.. in declaration order; caller already pushes
  right-to-left; entr covers the slots; frames back to the old size),
  li 0/store kept for n>=8 -- which is exactly the va_dcl case, since
  Kronos varargs.h declares va_alist as 31 int params (a0..a30).  NOTE:
  m2calls callers cap actuals at stacksize(15)-ish; >13-arg printf calls
  now error with 131 where the old convention allowed any count.
- 2026-08-25: slw-chain refinement MEASURED (VM): 800.7 instr/iter (+2 vs
  store-all -- chains cost one extra instr for n>=3) but **data writes
  209.2/iter, down from 240.2 and below even T1a's 220.2** (no count words,
  no li-0 slots, no spill bursts) and reads 343.4. Frames back to the old
  size. VM gates + fltest ALL PASS. This is the write-lean shape that
  should recover the hardware regression -- board verdict pending.
- 2026-08-25: **TIER 2 CLOSED -- board verdict.** All gates + kmm ALL PASS
  on hardware in /usr1/c2. Timings finally STABLE (+-3 dhry/s across 3
  runs each): **refined T2 = 8562, T1c = 8720** (same session, same boot).
  So Tier 2 = -4% instructions, -1.5% reads, -5% writes, -10% code size,
  but **-1.8% dhrystone wall-clock**. LESSON: the VM-instruction <->
  wall-clock correspondence that held exactly through Tier 1 BREAKS when a
  change trades instruction count for a different memory-access pattern --
  the 25MHz SDRAM + write-back cache prices slw-chain writes and shifted
  code layout differently than the VM's 1-step model. (Session-to-session
  drift is also real: the same T1c binary measured 8512 earlier and 8720
  now -- +-2.4% from load-address/cache-mapping lottery. The store-all T2's
  7475-8361 spread was partly THAT.) STATUS: Tier 2 kept as the default
  convention (denser code, fewer instructions, cleaner ABI, flat-to-
  marginal wall-clock on THIS memory system; -F restores the old
  convention per file).  [SUPERSEDED 2026-08-26: the E-stack convention is
  unsound for K&R arity mismatches; the memory convention is the default
  again and `-f` is opt-in -- see the Tiers entry of that date.] The remaining C-vs-Modula gap (VM 1.71x, board
  14925/8562 = 1.74x) is Tier-3 territory: no CSE (Proc1's 14 reloads),
  redundant local traffic -- real optimizer work.
- Board state (as of 2026-08-25): /usr1/c = Tier-1 (old ABI, native toolchain intact);
  /usr1/c2 = Tier-2 world (clib + gates + dry3 + kmm). The two coexist by
  directory; never mix .cod across them (the loader resolves clib from cwd
  first).  [SUPERSEDED: /usr1/c2 became the self-hosted optimized K&R
  toolchain on the sound ABI (rt2/BOOTSTRAP.md), /usr1/c3 the ANSI one
  (rt3/BOOTSTRAP3.md).]
- 2026-08-25: **REAL-WORKLOAD VERDICT (kmm on set-100000, 5.2MB, 9135
  proofs, restored over UART): Tier-2 131.3 s vs Tier-1c 136.0 s -- the new
  convention is +3.5% on a call-heavy program, REVERSING dhrystone's -1.8%.**
  Both verify 0 FAILED. vs history: 139.1 s pre-Tier-1 (FAT reads) and
  228.8 s original -- kmm ~1.75x faster overall. Lesson: judge conventions
  on real workloads; dhrystone over-weights string ops and under-weights
  deep call chains. Tier 2 stays the default with added confidence.
