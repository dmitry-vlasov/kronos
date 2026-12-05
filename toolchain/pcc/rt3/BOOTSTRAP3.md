# rt3 -- the ANSI C native toolchain (the /c3 world)

Third generation of the self-hosted Kronos C toolchain: the ANSI C89
front end (`../ANSI-FRONTEND.md`) cross-built for Kronos, plus the ANSI
runtime (`../crts/build3`: clib + `ansi.c`) and the ANSI headers
(`../include3`).  Lives beside the two older worlds, never mixed with
them in one directory:

    /c    the July K&R toolchain (ktool/, old ABI, old clib)
    /c2   the optimized K&R toolchain (rt2/, campaign codegen + aopt)
    /c3   this world: ANSI front end, same campaign codegen, aopt, the
          ANSI clib, include/ (ANSI headers) + knr/ (the 1988 headers,
          used only to rebuild the toolchain itself)

## Source set (all refreshed from the host tree by build_native3.sh)

| module | source | notes |
|---|---|---|
| cpp, cpy | `docpp/cpp.c` (ansi: `#elif #error #pragma`, `#`, `##`, `__STDC__`, actual pre-expansion, bigger pools), pristine `cpy.c` | |
| p_cparse .. p_trees | `dopcc/*.c` VERBATIM -- `cparse.c` (recursive descent) replaces `cgram.c`; pftn/trees/scan/code/local2/match/common carry the ansi extensions; the rt2 native-port patches (E-stack call-depth splits) are folded in | `mfile1.h` native table sizes: SYMTSZ 6000, DIMTABSZ 12000 (prototypes live in dimtab) |
| a_asm* | `doasm/*.c` verbatim (host-only fix: float literals no longer rebased by KRONOS_BIT) | |
| lnk, aopt | `rt2/lnk.c`, `rt2/aopt.c` | unchanged |
| clib | `crts/build_ansi.sh` -> `crts/build3/` : crts/*.c + `ansi.c` (`-DANSICLIB`) with the K&R headers | the toolchain sources are K&R and MUST see the K&R headers (`char *malloc()` vs `void *malloc(size_t)` would clash) |

The ANSI compiler compiles its own (K&R) sources: the corpus gate
(`tests/corpus_gate.sh`) proves it emits byte-identical `.a` for every
K&R source we have (85 files incl. clib, kmm, dhrystone, the toolchain).

## Build & verify

    ./build_native3.sh                 # cross-build the 17 modules -> build/
    ./mkvol3.py --out ctool3.dsk       # stage /c3 (+ tests/ansi sources & binaries)
    ./closure.sh                       # VM: ct every module natively, linkc3,
                                       # cc anstest / cc cpptest natively and run
                                       # them, then byte-compare .o/.cod with
                                       # build/ (cmpobj.py, timestamp word ignored)

On the machine (`cd /usr1/c3`):

    cc  prog     # cpp -Iinclude -> p_code (main is in code.c) -> aopt -> a_asm -> lnk   (ANSI headers)
    co  prog     # compile only
    cw  prog     # whole-program aopt -w (single-file programs only)
    ct  module   # p_* toolchain module: cpp -Iknr -DKRONOS2 -DBUG4 ...
    ck  module   # the other toolchain modules (cpp cpy a_asm* lnk aopt): cpp -Iknr
    linkc3       # relink the toolchain from natively built .o

Rules learned the hard way: run the compiler as `p_code` (the module with
main); `ct` (KRONOS2/BUG4) only for the p_* modules, `ck` for the rest;
`PER=3` is fine (chunking was only ever a workaround for the crash that
was root-caused and fixed on 2026-08-29 -- an aopt R10 expression-stack
leak, see OPTIMIZATION.md; the OS was never at fault).  A fractional float literal only assembles
correctly natively since the ANSI clib's `strtod` (the 1988 one returned
0) and the `%.9e` FCON format.

Gate programs: `anstest` (prototypes, void*, qualifiers, literals, auto
aggregates, stdarg, structs by value) and `cpptest` (#elif, #/##,
__STDC__, headers, the new library functions).  Both must print ALL PASS.

## Closure verdict (2026-08-26)

Per-module sweep (`PER=1`): every toolchain module compiled natively by
the native ANSI compiler; the natively relinked toolchain then compiled
and ran anstest, cpptest and fpnat natively -- ALL PASS.  Objects: 30/34
byte-identical (mod timestamps) with the four `KRONOS2`-recipe objects
(a_asm, lnk .o/.cod) differing only in two table sizes; the `ck` script
fixes the recipe -- see the final sweep line appended below.

**FINAL (2026-08-26, PER=1, ct/ck recipe): CLOSED -- 34/34 .o and .cod
byte-identical (mod timestamps); natively relinked toolchain compiled
anstest, cpptest, fpnat natively: ALL PASS.**

**2026-08-26 evening (after the Metamath-driven changes: two-phase module
init, MAXIDENT 31, bigger asm tables, block-static decoration, `&c`
masking, enum retry): CLOSED again -- 34/34 .o and .cod byte-identical;
the natively relinked toolchain compiled and ran anstest, cpptest and
fpnat natively: ALL PASS (one command per VM boot).**
(At the time, one module per boot was mandatory: a session that chained
several native compiles tended to end at the OS login prompt.  That was the
aopt R10 leak, fixed 2026-08-29; since then closure.sh's default PER=3 is
fine -- see "Rules learned" above.)

**2026-08-29 (after the R10 fix):** 4 sweeps, ~28 boots: 34 identical,
0 differ, 0 OS deaths.  **On the board:** all 17 modules were also compiled
and linked natively on the OneChipBook, byte-identical to `build/`
(`board/README.md`).

**Not re-run since** the November DOOM changes to dopcc/ and doasm/ (`-q`,
the string-fill and char-matrix fixes, the asm/clink opcode table:
627493f c9d935f 5391fec 36f12de 4613738 dbbc46b), nor against the
December-keyed bridge (`bridge/bin`, 7ddbb24).  The VM boots copies of the
December world (`vm/int/tools/vmdrive.py`'s default disks).
