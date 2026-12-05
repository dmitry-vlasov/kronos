# rt2 — the OPTIMIZED native C toolchain (second bootstrap)

> **FROZEN 2026-08-26.** dopcc/ became the ANSI front end, so
> `build_native2.sh` now refuses to run (`RT2_FORCE=1` overrides, but it would
> mix the ANSI dopcc/ and doasm/ with rt2's pristine p_*.c and use the
> MAXIDENT-31 `bin/` tools, which the K&R loader cannot read).  `/usr1/c2`
> stays as built.  To rebuild it, check out commit 7369632 (that tree
> predates the aopt R10 fix 126d7c0, which changes only clib).  The live
> toolchain is rt3/ (`../rt3/BOOTSTRAP3.md`).  The recipe below is the record.

The July bootstrap (`rt/`, `ktool/`) proved the pristine pcc self-hosts on
Kronos.  `rt2/` is the second-generation world: the toolchain rebuilt with
the **campaign codegen** (clib word-ops, relationals-as-values, mx
adoptions) and with **aopt in the pipeline** — including `aopt.c`, a K&R C
port of `bin/aopt.py` that runs natively on the machine, so the optimizer
is part of the self-hosted toolchain.

The two worlds live side by side on the Kronos drives:

    /c    legacy July toolchain (untouched) + its cc.@/co.@
    /c2   this world: 17 toolchain .cod + aopt.cod + new clib.cod/clib.lib
          + runtime trio + include/ + the toolchain sources + the gate
          suite + cc.@ / co.@ / cw.@ / linkc2.@

## The sound-ABI rule (learned the hard way)

The campaign's T2 E-stack calling convention is **unsound for 1988 K&R
code**: calls with fewer args than the callee's arity (`uerror(109)` vs
`uerror(131,n)` — routine 1988 practice) make the callee pop values the
caller never pushed → TRAP(4Ch).  pcc therefore defaults to the memory
convention again; `pcc -f` + `asm -f` remain available for arity-clean
single programs.  Everything in /c2 — toolchain, clib, user programs —
is one consistent memory-convention world.  Old /c binaries and /c2
binaries must still never be mixed in one directory (different clibs).

## Source set

| file | provenance |
|---|---|
| p_cgram/p_common/p_order/p_scan.c | pristine (July-proven), CR-stripped |
| p_pftn/p_trees.c | pristine + rt2 native-port patch (E-stack `-f` call-depth splits; harmless by default) |
| p_code/p_local2/p_match/p_reader.c | `../dopcc/` VERBATIM — refreshed by build_native2.sh on every build (until the freeze; today's dopcc/ is the ANSI compiler) |
| a_asm.c / a_asm1.c / a_asm2.c | `../doasm/` VERBATIM — refreshed on every build.  July's putli LIW-for-negatives patch is deliberately gone: today's host asm short-encodes negatives, so pristine putli matches it (the closure gate proves encoding equality) |
| lnk.c, cpp.c, cpy.c | July `rt/` set (lnk.c carries the def_time putc fix, cpp.c the -o patch) |
| aopt.c | the K&R port of bin/aopt.py; gate = byte-identical output over the full .a corpus, both ABIs, with and without -w |
| mfile1.h | pristine + native-sized compiler tables (SYMTSZ 6000 — pristine 1300 can't compile clib.c, host 20000 is 64-bit-RAM thinking) |

## Build & verify

    ./build_native2.sh          # cross-build all 17 modules (host bin/ + aopt.py)
    # clink groups run inside; clib.lib is copied into build/ automatically
    ./mkvol2.py --out ctool2.dsk --size-mb 24 [--flat-src]
    XD2=ctool2.dsk CMDS='cd /usr1/c2;strtest;...;cc qtest;qtest' \
        python3 ../../../vm/int/tools/vmdrive.py

`xdget.py` pulls files back out of a volume for host-side byte-comparison
(the closure gate).  Closure criterion: native `.i` byte-identical;
native `.o`/`.cod` byte-identical after the assembler's LIW
normalization (`.a` TEXT differs benignly: the 64-bit host pcc prints
negative constants as huge unsigned decimals, the native pcc prints them
signed — same encoded words).

## On the machine

    cd /usr1/c2
    cc  prog        # cpp -> p_code -> aopt -> a_asm -> lnk  -> prog.cod
    co  prog        # compile only (multi-module projects; link by hand)
    cw  prog        # cc + aopt -w (whole-program elision; SINGLE-file
                    #   programs only -- never libraries or modules)
    ct  module      # compile a TOOLCHAIN module (-DKRONOS2 -DBUG4 added;
                    #   the defines must match the host build or the
                    #   closure diverges)
    linkc2          # closure helper: relink every toolchain program
                    #   from natively-built .o (run after the ct/co sweep)

Gate suite (all in /c2, host-built references): strtest btest fltest
umtest qtest littest fptest amtest wptest dry3 (+ kmm.c to compile: mkvol2.py
stages the older streaming `mmbuild/mmverify.c` under that name; the timed
kmm of OPTIMIZATION.md is `mmbuild/kmm.c`).

## Closure verdict (2026-08-26)

**CLOSED: 17/17 .o and 17/17 .cod byte-identical** to the cross-built
references, modulo only the 4-byte build-timestamp words -- aopt.cod
included.  The natively-relinked (second-generation) toolchain compiled
qtest and it passed.  The sweep was run CHUNKED (a few modules per VM
boot) because one long session hit an OS 4Ch cascade.  That was later
explained: it was the aopt R10 expression-stack leak in clib's
tmpnam/tmpfile (OPTIMIZATION.md, 2026-08-29), not the OS.  Chunking is no
longer needed.
