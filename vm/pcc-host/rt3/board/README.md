# Bootstrapping the ANSI toolchain ON the OneChipBook (2026-08-28)

All 17 modules were preprocessed, compiled, assembled AND linked on the board;
17/17 `.o` and 17/17 board-linked `.cod` are byte-identical to `rt3/build`
(only def_time/imp_time differ; 10 modules match even those).  Verified copies
are in `native_o/` and `native_cod/`.

## Board prerequisites (/usr1/c3)
- **clib with `GROWMIN=65536`** -- build with
  `DEFS="-DGROWMIN=65536" BUILD=build3_65536 crts/build_ansi.sh`.
  HEAD's `crts/build3` ships 128 KB which **corrupts a_asm's label tables**;
  512 (the 1988 value) is correct but quadratic (197 s vs 4.0 s on p_code.a).
- **`a_asm2_splitfclose.cod`** -- a_asm2 with `fclose(fpobj)` expanded into
  `close()` + `free()` plus markers.  Needed: with stock a_asm2, `a_asm` hangs
  in `fclose` on some modules.
- **`lnk_addlibdbg.cod`** -- lnk with 9 markers inside `addlib`.  **The stock
  lnk crashes the OS** (`osScheduler: illegal process`, cause `4Ch`).  This
  build links fine and its output is byte-identical to the reference.
  NOTE: running `lnk lnk.o` overwrites lnk.cod with the *stock* build, so
  re-push this one before linking again.

## Procedure
Reboot, then `sleeptime 0` (from /usr1/c), then `cd /usr1/c3`:
    ct <module>     # p_* modules  (-DKRONOS2 -DBUG4)
    ck <module>     # cpp cpy a_asm* lnk aopt
    linkc3          # the 5 lnk commands
`comp_board.sh` drives it from the host (`MODS=... LOG=... bash comp_board.sh`),
using `vm/uart/bcmd.py`.  **Reboot every ~4-6 modules**: the OS degrades and
starts hanging at BIO `open()`/`close()`; a reboot fully resets it.  Extraction
with `vm/uart/tohex.c` + `getfile.py` (build tohex once in /usr1/c2: `cc tohex`).
`csum` on this board is broken (ignores its argument), so `pushcod.sh` reports
false BAD verdicts -- verify with `unhex`'s own "N bytes sum M" line instead.

## Open
Why the instrumented lnk works is **not** established.  The markers proved the
data was always sane (hd0=LIB_VERSION, num=6, every files[i].name non-null), so
the "unnamed lib slot / strcmp(NULL)" theory is wrong and the null guard is not
the fix -- most likely the 9 fprintf calls displace a layout-sensitive fault.
Next experiment: a guard-only build with no markers, to separate the two.
Stack patching is a DEAD END: header[5]/[6] size the FRAME stack, but `4Ch` is
the **E-stack** (expression nesting) -- 2584 and 8192 both give 4Ch, 65536
gives 40h (ALLOC).
