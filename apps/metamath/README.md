# apps/metamath — Metamath proof verification on Kronos

Two verifiers run on the machines here.

| program | what | built with |
|---|---|---|
| `metamath` | the ORIGINAL Metamath program (metamath-exe, ~46k lines of C99-flavoured ANSI C), 16 modules | the ANSI toolchain (`toolchain/pcc`, `include3`, `crts/build3`) via `build_mm.sh` |
| `kmm` | `kmm.c`, this fork's minimal K&R verifier (~530 lines: reads a `.mm`, checks every `$p`, prints progress every 200 proofs) | any of the toolchains: `toolchain/pcc/tests/build_tests.sh` cross-builds it; it also compiles natively on the board |

The source of metamath-exe is not in this repository: check out
<https://github.com/metamath/metamath-exe> at commit `50179d3` and pass its `src/`
as `MMSRC`.

## Build

```sh
MMSRC=<metamath-exe>/src apps/metamath/build_mm.sh                  # build, link, verify in the VM
HEAPKB=24000 OUT=$PWD/apps/metamath/build_board NORUN=1 \
  MMSRC=<metamath-exe>/src apps/metamath/build_mm.sh                # the board build (24 MB C heap)
```

`build_mm.sh` applies `kronos_pun.py` (the byte/word pointer split breaks lvalue
punning; the rewrite is documented in `toolchain/pcc/ANSI-FRONTEND.md`, "Metamath,
part 2"). `run_suite.py` runs metamath-exe's own test suite in the VM;
`instrument.py` and `mtrace_check.py` are the debugging kit used for the port.

## Data

The `set-*.mm` databases are truncated slices of `set.mm`. Their
`$( Begin $[ f $] $)` / `End` / `Skip` include markers have no partner in a slice,
and the original Metamath resolves them, so strip them first:

```sh
apps/metamath/mkslice.sh set-100000.mm set100kf.mm     # 5.2 MB, 35,308 statements, 9,135 $p
```

## Deploy and run

On a board (log in as `sys`), with a directory such as `/usr1/mm` (on the OneChipBook)
or `/mm` (on the 20K, whose 8 MB `/usr1` is full; the root volume has room). Check the
space with `du <dir>` first: `rx3`'s MATCH does not prove the file reached the disk
(see `tools/uart/README.md`).

```sh
PORT=/dev/ttyUSB0 tools/uart/pushcod.sh /usr1/mm apps/metamath/build_board/*.cod \
    toolchain/pcc/crts/build3/{clib,c_run,k_run,env}.cod
PORT=/dev/ttyUSB0 CONTENT_FILE=set100kf.mm DEST=/usr1/mm/set100kf.mm GAP=0.0004 \
    python3 tools/uart/rx3send.py                     # databases go as plain text (~1 KB/s)
```

then, on the board, `cd /usr1/mm` and

```
metamath "read set100kf.mm" "verify proof *" "exit"
kmm3 set100kf.mm
```

On the OneChipBook turn auto-sleep off before a long run (`/usr1/c2/sleeptime 0`):
a run that prints nothing for 20 minutes would otherwise put the machine to sleep.
`tools/uart/runtime.py` times a run from the host and streams the console to a log.

## Results (set100kf.mm: 9,135 proofs, all verified, 0 failed)

| machine | date | `metamath` verify | `metamath` total | `kmm3` total |
|---|---|---|---|---|
| OneChipBook, 25.77 MHz | 2026-08-27 | 1086-1136 s | 1376 s | 188.7 s |
| OneChipBook, 25.77 MHz | 2026-12-05 | 1186 s | 1427 s | 181.4 s |

The 20K cannot hold set100kf.mm: it has 7.75 MB of RAM, the largest heap a program can
ALLOCATE there is between 4,000 and 5,000 KB, and `metamath` needs ~20 MB for this database.

## The two machines compared (set20kf.mm: 6,607 statements, 2,263 proofs, all verified, 0 failed)

The same binaries on both boards: all 16 `metamath` modules built with `HEAPKB=4000`, and
`kmm.c` built with the ANSI toolchain and `asm -h 4000`, both against the host's ANSI `clib`.
`mkslice.sh set-20000.mm set20kf.mm` (1,160,668 bytes). With a 4 MB heap `metamath` reports
`Out of memory` while cleaning up after `exit` (in the VM as well); the verification has
finished by then. Timed 2026-12-06 from the host (`tools/uart/runtime.py`) except the
first column, which is metamath's own `verified in`:

| machine | `metamath` verify | `metamath` total | `kmm` total |
|---|---|---|---|
| OneChipBook, 25.77 MHz | 82 s | 125.9 s | 28.3 s |
| Tang Nano 20K, 57.86 MHz (d4f) | 20 s | 35.0 s | 9.0 s |
| speed-up | 4.1x | 3.6x | 3.1x |

The clock ratio is 2.25x; the rest is the 20K's core (split caches with 4-word data lines and a
write buffer, the decoupled fetch, branch commits, the byte store, the microcode fixes).
