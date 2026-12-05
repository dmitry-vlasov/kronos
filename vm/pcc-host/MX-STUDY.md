# The mx (Modula X v0.993) code generator, studied — and what pcc should adopt

2026-08-25. Sources: `excelsior/src/sys/util/mx/` (mxGen.m 2284 lines, mxCmd.m
1787 lines); ground truth: disassembly of mx-compiled `bin/dry.cod` from
xd1.dsk (tool: a scratchpad `mxdis.py`, not kept in the repo — extractor via mkxd.py + opcode table
from defCodes.d + instruction lengths from mxCmd.m's own `cmd_len`).

## How mx is built

Single pass, syntax-directed, NO IR: the parser drives mxGen, which drives
mxCmd (the byte emitter). All optimization is LOCAL and structural:

1. **Designator objects with lazy address materialization** (mxGen ObjPtr,
   modes inv/cons/vari/inx/field/adr/stk/dpair + a `direct` tag).
   `R.F1.F2` folds to one field offset (`access`: addr accumulates while
   `direct`); constant array indices fold into field offsets (`index1`);
   constant indexing of constant arrays folds to a compile-time VALUE
   (`cmd.get_word`). Addresses are emitted once, as late as possible.
2. **A one-deep access cache** (mxCmd loadword/loadadr, `action`/`last_l`/
   `last_n`): loading the variable just loaded -> `copt`; loading the
   variable just STORED -> `undo` the store, `copt`, re-store. This is the
   whole "CSE" — it only sees CONSECUTIVE accesses.
3. **undo-based peephole** (`undo` + `cmd_len` per-opcode length table):
   `logical_not` INVERTS a just-emitted comparison (lss<->geq etc.) instead
   of appending `not`, and cancels `not not`.
4. **Constant machinery**: `pop_const` (retract a just-emitted constant),
   `li` with all short forms + tricks (MAX(INT) = 2;neg;1;ror), `cADD`
   (0 -> nothing, small -> lsa), `cMUL/cDIV/cMOD` power-of-2 -> shl/shr/and
   (x*2 -> copt;add; signed via the `quot` op on CPU>=2).
5. **Full ISA usage**: `lxa` (addr := base+i*size, one op), `lxw/sxw`
   (indexed load/store, one op), `move` (block copy), `comp` (string
   compare), `orjp/andjp` (short-circuit AND/OR producing values),
   `rchkz` (range check), computed `jump`, `gb/gb1` for uplevel access.
6. **CASE = real jump tables**: `copt; rchkz; jfsc else; <table adr>; lxw;
   jump` — table of code addresses in the string pool (verified in dry.cod
   proc 8). Range must fit 256; else-checked.
7. **Jump sizing** (`save_jump`): short/long, forward/back conditional forms
   chosen by displacement.
8. **Calls**: args pushed on the E-stack, `cl<n>` one byte; procedures
   return NOTHING (no push, no drop). 1-param leaf prologue is a single
   `stot`; params start at L+4 (no hole slot). E-stack depth accounted
   statically (eStackDepth=7), spills via store/lodfv exactly like pcc.

## Verified side-by-side (dry.cod vs our pcc-T3 output)

- `String2Loc := "..."` -> `llw10; lsta 9; li8; move` = **4 instructions**
  for a 30-char copy. C's null-terminated strcpy must SCAN for length —
  the clib word-scan (T1a) costs ~100 instr per copy. Structural C-vs-
  Modula difference, not a compiler defect; nothing more to harvest here.
- `BoolGlob := NOT Func2(...)` -> `cl2; not; sgw3` — 3 ops. pcc then still
  materialized NOT-as-value through branches (M999 pattern, ~6 instr) --
  fixed by P1 (see "Adoption status").
- `BoolLoc := BoolLoc OR BoolGlob` -> `orjp` — short-circuit as value.
- Array init loop -> `lgw6; lgw10; li0; sxw` — indexed store in ONE op
  where pcc emits add + ssw0; 2-D via `lxa`.
- **mx does NOT CSE pointer chains**: its Proc1 reloads `llw4; lsw0`
  NINE times — same shape as pcc. The mythical "real CSE" doesn't exist
  in mx either; dhrystone's Proc1 cost is shared by both compilers.
- Loops: mx = top-test jfsc + unconditional jbs back (2 jumps/iter);
  pcc = bottom-test single jcnd (1 jump/iter). **pcc is BETTER here.**
- Calls: post-Tier-2 pcc matches mx's shape (E-stack args, slw-chain or
  stot prologues) -- but only under `pcc -f` since 2026-08-26: the E-stack
  convention is unsound for K&R arity mismatches, so the default is the
  memory convention again (OPTIMIZATION.md). Remaining call deltas: mx has no li0/rtn-value +
  caller-drop for proper procedures (C: +2-3 instr per void-ish call);
  mx params at L+4 vs pcc L+5 (hole slot).

## What pcc already matches (after Tiers 1-3)

E-stack calling convention (opt-in `-f` since 2026-08-26); store/lodfv spill discipline; mul-by-2^n
strength reduction; short-form encodings + jump sizing (done by asm);
adjacent-duplicate -> copt (aopt R1/R2 = the loadword cache's reach);
block moves for struct assign; `comp` for aligned strcmp; bottom-test loops.

## Prioritized adjustments for pcc

| # | change | where | effort | expected yield |
|---|--------|-------|--------|----------------|
| P1 | NOT-as-value -> plain `not`; `x==0` -> `not`, `x!=0` value -> nothing/neq0; invert just-emitted compares instead of not | reader.c case NOT (inline), match.c | S | dry ~6/iter; general boolean code |
| P2 | unsigned `/`,`%` by 2^n -> shr/and; signed via `quot` (VERIFY the op exists in the FPGA microcode first — VM has it) | optim2/hopcode | S | general |
| P3 | `lxa`/`lxw`/`sxw` templates for a[i] loads/stores and address-of-element | match.c + ioptab | M | all array code; dry Proc8/Func2-ish sites |
| P4 | switch -> rchkz+lxw+jump table (needs asm support for label-address words in .dat) | reader.c swtch + doasm | M | switch-heavy code (DOOM) |
| P5 | `orjp/andjp` for &&/|| as values | reader.c ANDAND/OROR | M | boolean-heavy code |
| P6 | declared-void functions: bare rtn + no caller drop | code.c/local2.c | M | ~12 drop+li0 pairs/iter in dry; needs void discipline in sources |
| P7 | params at L+4 (drop the hole) + stot prologue for 1-param leaves | code.c + clib asm review | S-M | ~1-2/call; ABI break — bundle with the next full rebuild |

NOT worth porting: mx's loadword cache (aopt already covers its reach);
mx's loop shape (ours is better); anything aiming at "real CSE" (mx has
none; a dataflow pass would out-optimize mx, but that is the separate
Tier-3 round-2 project, not an mx adoption).

## Adoption status (final, 2026-08-25)

- P1, P2(unsigned MOD), P3(via aopt lxw/sxw), P6: DONE, verified, measured.
- comp0 (`x==0` -> not) + identity-op removal: DONE as aopt R8/R9.
- quot: asm mnemonic added ("quot", O_NUM); hardware probe qtest.c decides
  whether ANSI signed division is available; EMISSION deliberately not
  switched (changing 1988 floor semantics deserves its own round).
  [2026-11-26: switched per file by `pcc -q` (`quot 1`/`quot 3`), which
  DOOM uses; the default stays floor DIV/MOD.]
- P4 (switch jump tables): DEFERRED -- blocker is the assembler: no
  label-address-in-data support, and the jump-shrink pass would have to
  relocate such words. Real asm surgery; revisit if a switch-heavy
  workload (DOOM) lands.  [2026-12: DOOM was ported without it; still
  deferred.]
- P5 (orjp/andjp): DEFERRED -- the ops take a 1-byte FORWARD-only
  displacement with no long form; the asm's O_JLAB machinery only knows
  short/long pairs. Touching the shrink pass for a rare value-context
  pattern is bad risk/yield.
- P7 (params at L+4, stot prologue): SKIPPED deliberately -- llw4 and
  llw5 are both 1-byte opcodes, so the yield is ~zero instructions (one
  stack word per frame), while every clib inline-asm slot reference and
  the _main template would need coordinated changes. Bad risk/yield.

Honest ceiling: P1-P7 target the measured deltas (NOT/void/indexing);
realistic dry gap after them ~1.5x, with the rest being C's byte-string
semantics and the shared no-CSE property of both compilers.
