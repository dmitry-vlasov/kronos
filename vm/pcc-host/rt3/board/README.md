# Bootstrapping the ANSI toolchain ON the OneChipBook (2026-08-28)

> **2026-08-29 -- THE `illegal process` / TRAP 4Ch CORRUPTION IS FIXED, BUT
> TWO SEPARATE BOARD HANGS REMAIN.**
>
> The corruption was an aopt R10 code-generation bug (two words leaked onto
> the expression stack for string literals under 4 bytes; `store` flushed
> them into the next call's frame, so clib's `tmpnam` handed `strcat` the
> string pool's WORD address -- see OPTIMIZATION.md, 2026-08-29).
> **Confirmed on this board**: `aleakold` fails / `aleaknew` passes,
> `tmpnam` builds correct 9-char names again, and **8 modules (32 programs)
> compiled back-to-back in one session with no reboot and no slowdown**, all
> `.o` matching `rt3/build`.  The "reboot every 4-6 modules" rule is dead.
>
> **But the two instrumented binaries below are STILL REQUIRED**, because
> they work around two DIFFERENT bugs that are not fixed:
> - `a_asm2_splitfclose.cod` -- with the stock `a_asm2`, `a_asm` hangs at the
>   object-file close.  One-variable A/B on 2026-08-29: old clib + stock
>   a_asm2 -> hang; FIXED clib + stock a_asm2 -> *identical* hang; FIXED clib
>   + split-fclose -> a_asm completes.  So it is independent of clib.
> - `lnk_addlibdbg.cod` -- **REQUIRED, proved by a clean control.**  On a
>   fresh boot, with `lnk anstest.o` as the VERY FIRST program run (no
>   a_asm, nothing else, /usr1/c3 at 95 entries), the stock lnk hangs after
>   its banner.  Its failure therefore depends on nothing about session
>   history or directory size -- the binary itself is broken.  The
>   instrumented build links the same object in 2.0 s.  Why they differ is
>   still open.
>
> Both hangs take the console with them and need a power cycle.
>
> **WHERE `lnk` HANGS:** inside `addlib`, on the single statement between
> markers A3 and A4 -- `open(s, O_RDONLY)` never returns.  So it is a BIO
> `open()` hang, the same layer as `a_asm`'s close hang.
>
> **DIRECTORY SIZE IS *NOT* THE CAUSE -- REFUTED 2026-08-29.**  It looked
> like it (`/usr1/c3` was at 136 files when lnk hung; `rm -q *.i` + `rm -q
> *.a` took it to 95 and lnk then linked in 2.0 s), but the VM control kills
> it: a `/c3` padded to **80, 140 and 180** files runs `cc anstest` --
> cpp, p_code, aopt, a_asm AND lnk -- and `anstest` ALL PASS at every size.
> There is no entry-count threshold.  Do not repeat this theory.
>
> The follow-up "a_asm ran earlier in the same boot" lead is ALSO refuted
> for the stock lnk: it hangs as the first program of a fresh boot.  What
> remains open is only the INSTRUMENTED lnk, which linked once in a clean
> boot and hung once after a_asm at 136 entries.  Next control: fresh boot
> -> instrumented lnk FIRST (expect OK); then reboot, exactly one a_asm,
> then lnk -- nothing else varied.
> `native_o/` and `native_cod/` are the 2026-08-28 record and are NOT
> rebuilt -- `aopt.o`/`aopt.cod` there predate the fix.

All 17 modules were preprocessed, compiled, assembled AND linked on the board;
17/17 `.o` and 17/17 board-linked `.cod` are byte-identical to `rt3/build`
(only def_time/imp_time differ; 10 modules match even those).  Verified copies
are in `native_o/` and `native_cod/`.

## Board prerequisites (/usr1/c3)
- **clib with `GROWMIN=65536`** -- build with
  `DEFS="-DGROWMIN=65536" BUILD=build3_65536 crts/build_ansi.sh`.
  HEAD's `crts/build3` ships 128 KB which **corrupts a_asm's label tables**;
  512 (the 1988 value) is correct but quadratic (197 s vs 4.0 s on p_code.a).
- **`a_asm2_splitfclose.cod`** (4772/13520) -- a_asm2 with `fclose(fpobj)`
  expanded into `close()` + `free()` plus markers.  **STILL REQUIRED**: the
  stock a_asm2 hangs `a_asm` at the object close, with the fixed clib too.
- **`lnk_addlibdbg.cod`** (7552/7114) -- lnk with 9 markers inside `addlib`.
  **STILL REQUIRED**: the stock lnk hangs after its banner, 3/3.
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

## Open (ANSWERED 2026-08-29 -- kept for the record)
Why the instrumented lnk works is **not** established.  The markers proved the
data was always sane (hd0=LIB_VERSION, num=6, every files[i].name non-null), so
the "unnamed lib slot / strcmp(NULL)" theory is wrong and the null guard is not
the fix -- most likely the 9 fprintf calls displace a layout-sensitive fault.
Next experiment: a guard-only build with no markers, to separate the two.
Stack patching is a DEAD END: header[5]/[6] size the FRAME stack, but `4Ch` is
the **E-stack** (expression nesting) -- 2584 and 8192 both give 4Ch, 65536
gives 40h (ALLOC).

**Partial answer (2026-08-29):** it is NOT the R10 corruption -- that is
fixed and confirmed on this board, and the stock lnk still hangs 3/3 with
the fixed clib.  So `lnk`'s hang (and `a_asm2`'s) is a real, separate,
still-unexplained bug, and the markers genuinely change something rather
than merely displacing the corruption.  Whatever the mechanism, it is not
the expression-stack leak.  Next: a guard-only lnk build with no fprintf
markers, to separate "the null guard matters" from "the fprintf calls
matter" -- now that the corruption no longer confounds the experiment.
