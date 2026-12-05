# pcc-host — the Kronos C compiler (1988 K&R pcc + an ANSI C89 front end)

This resurrects the 1986-88 Kronos port of the AT&T Portable C Compiler
(`excelsior/src/users/misc/pcc/`, pristine) as **host (Linux) binaries**. They
cross-compile C to Kronos M-code `.cod` files that run under Excelsior, in the
VM (`vm/int`) and on the FPGA boards. The same sources, cross-built for
Kronos, form the self-hosting native toolchains on the board: `/usr1/c`,
`/usr1/c2` and `/usr1/c3` (see "Worlds" below). Metamath and DOOM are built
with it.

## Build

    ./build.sh          # -> bin/{cpp,pcc,asm,clink,libr,c}

Requires gcc. Flags: `-Dunix=1 -std=gnu89 -fpermissive -w` (the passes are K&R C
with `#if unix` host paths; `-fpermissive` demotes modern hard errors like
implicit int back to warnings). The passes build against the **host** system
headers. `include/` (the Kronos target libc) is deliberately NOT on the include
path, except for the pure-data opcode tables `instr.h`/`mkinstr.h`, which are
copied into `doasm/`.

`bin/` from build.sh is the **ANSI** tool set (MAXIDENT 31, 32-byte `.o` names).
The K&R world (`crts/build_host.sh`, `tests/build_tests.sh`, the reference side
of `tests/corpus_gate.sh`, the `/usr1/c` and `/usr1/c2` volumes) needs the
**K&R** tools `bin/{cpp,pcc,asm,clink,libr}.knr` (MAXIDENT 15). They are
git-ignored: run build.sh at the pre-ANSI commit 7369632 and rename its five
outputs to `*.knr`.

## Cross-compile a C file

    bin/cpp -Dkronos -DexcII -Iinclude3 foo.c > foo.i   # include3/ = ANSI headers, include/ = K&R
    bin/pcc [-q] foo.i > foo.a           # -q: ANSI truncating signed / and % (QUOT), unsigned compares
    python3 bin/aopt.py < foo.a > foo.opt.a  # the peephole optimizer (AOPT_WHOLEPROG=1: single-file programs only)
    bin/asm foo.opt.a [-h KB] -o foo.o   # -h: C heap of the main module (default 512 KB)
    bin/clink foo.o                      # -> foo.cod; resolves clib from ./clib.lib

The runtime library is built by `crts/build_ansi.sh` into `crts/build3/`
(`clib.cod`, `clib.lib`, plus the bridge copied from `bridge/bin`). The K&R
world's runtime is built by `crts/build_host.sh` (with the `.knr` tools) into
`crts/build/`. A program needs `clib.cod`, `c_run.cod`, `k_run.cod` and
`env.cod` beside it. `c_run`/`k_run` are the Modula-2 bridge
(`bridge/*.m`, built with the native `mx`). The copies in `bridge/bin` are
keyed to the December world, `excelsior/xd/xd1.dsk` (see `vm/int/README.md`).
`tests/ansi/mkvol.py` stages a volume for the VM. `tests/ansi/build.sh` is a
complete worked example.

Other pcc flags: `-f` (the E-stack calling convention; arity-clean programs
only, link with `asm -f`), `-F` (the memory convention, which is the default).
See OPTIMIZATION.md.

## Documents

| file | what |
|---|---|
| `OPTIMIZATION.md` | the codegen campaign: dhrystone gap vs Modula 2.19x -> 1.15x (VM) / 2.01x -> 1.16x (board); aopt R1-R11; the gates |
| `MX-STUDY.md` | the Modula compiler `mx` studied; what pcc adopted |
| `ANSI-FRONTEND.md` | the C89 front end (recursive-descent `dopcc/cparse.c`, prototypes, `void *`, ANSI cpp), Metamath, the later DOOM-driven changes |
| `ktool/README.md` | `/usr1/c`: the July K&R toolchain (historical) |
| `rt2/BOOTSTRAP.md` | `/usr1/c2`: the optimized K&R toolchain, closed 17/17 (frozen) |
| `rt3/BOOTSTRAP3.md`, `rt3/board/README.md` | `/usr1/c3`: the ANSI toolchain, the live one; its bootstrap on the OneChipBook |
| `../../apps/doom/README.md` | DOOM, built with `pcc -q` |

## Directories

| dir | what |
|---|---|
| `docpp/ dopcc/ doasm/` | the host sources of cpp, pcc and asm/clink/libr/c (patched, see below) |
| `include/`, `include3/` | the K&R headers (the toolchain's own sources and the K&R world) and the ANSI headers (user programs) |
| `crts/` | the C runtime (`clib.c`, `ansi.c`, ...) and its two build scripts |
| `bridge/` | the Modula-2 bridge to the OS (`c_run.m`, `k_run.m`) + the built `bin/` |
| `m2/` | the original 1988 bridge sources from the archive |
| `rt/` | the July native bootstrap (historical; `build_native.sh` predates the ANSI tools) |
| `rt2/`, `rt3/` | the `/c2` and `/c3` native worlds (BOOTSTRAP*.md) |
| `ktool/` | the `/c` toolchain volume builder and its binaries |
| `tests/` | the gate suite: `build_tests.sh` (K&R gates), `corpus_gate.sh` + `corpus/` (front-end identity), `ansi/` (ANSI gates, `mm/` = Metamath) |
| `test/` | the July first-light probes (`hello.c`, `test2.c`, ...); corpus inputs |
| `mmbuild/` | the K&R Metamath verifiers: `kmm.c` (the slurp one, timed in OPTIMIZATION.md) and `mmverify.c` (the older streaming one, a corpus input) |
| `measurements/` | reference opcode histograms of dry/dry3 (OPTIMIZATION.md) |
| `cutil/`, `ccx/` | pristine Kronos C utilities and a probe, used as corpus inputs |

## History: the first C program on the Excelsior OS (2026-07)

`rt/khello.c` (`puts("Hello from resurrected Kronos C!")`) was the first program
that this toolchain compiled and that ran on the real OS through the ported
Modula-2 bridge. The native bootstrap followed in July (`ktool/`), then the
optimized and ANSI worlds.

## Host-port patches (all marked `host-port:` in the source)

These are the changes vs the pristine archive; keep them as a patch set so they
can be fed back so the board can self-host too:

1. **deyacc.py** — the yacc parsers `docpp/cpy.c` and `dopcc/cgram.c` emit their
   tables as Kronos `asm("...")` blocks (inline assembly); rewritten to standard
   C arrays (`yytabelem NAME[] = {...}`). Run automatically? No — already applied
   in place; re-run `python3 deyacc.py docpp/cpy.c dopcc/cgram.c` if you re-copy.
2. **doasm/**: `ln -s asm.h Asm.h` (case-sensitive `#include "Asm.h"`); `error()`
   made non-static in `clink.c`/`libr.c` (K&R fwd-decl conflict).
3. **docpp/cpp.c**: `#define STATIC` emptied (was `static`, clashed with K&R
   non-static forward decls); `#undef BUFSIZ` so cpp's intended `BUFSIZ 512` wins
   over host `<stdio.h>`'s 8192 (which overflowed the macro pool -> "too much
   defining", and segfaulted).
4. **dopcc/**: `cflag`/`paramstk`/`argoff` made non-static (extern in mfile1.h);
   `paintcast` de-static'd; `manifest.h` forces `NULL 0` (pcc uses NULL as its
   type-code 0, not host `(void*)0`); `mfile1.h` symbol/dim/param tables raised
   (SYMTSZ 1300->20000 etc.) — clib.c overflowed them (no guard) -> `cerror(214)`.
5. **include/sys_errno.h** — provided (the archive had the 8.3-truncated
   `sys_errn.h`; the source `#include "sys_errno.h"` couldn't find it, and cpp
   **segfaults on a missing include** — a latent cpp robustness bug worth fixing).

The pristine sources remain untouched at `excelsior/src/users/misc/pcc/` (and on
the board at `/usr1/users/misc/pcc`); this workspace is a build copy.
