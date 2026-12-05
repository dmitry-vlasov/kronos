# The software BMG — the Kronos graphics microcode in Modula-2 (2026-11-24)

`BMG` is Excelsior's bitmap graphics library (`excelsior/src/sys/graph/BMG.m`,
Leo & Nick 1990): lines, rectangles, circles, arcs, ellipses, filled triangles,
patterns, bit-block transfers, scrolling and text into multi-plane bitmaps.
Its geometry is Modula-2, but its inner loops are CODE procedures that invoke
the Kronos 2.6 graphics microcode: `bmg` (F9h; sub-ops inrect, dvl, bblt, dch,
clip, line, circ, arc, ftri, fcirc), `bblt` (EEh) and `bmv` (97h). The FPGA
Kronos core (`vm/vhdl/5.0/cpu`) does not have those opcodes, so on the 20K the
original `BMG.cod` dies with TRAP 7 at its first `rect` (GPU.md 13, step 5).

**This directory makes a drop-in replacement.** `mk_bmg.py` takes the original
source and replaces exactly the CODE wrappers (and `arc`'s microcode fast path)
with Modula-2 that does what the microcode did, as the VM models it
(`vm/int/src/VM.cpp`). Compiled against the world's UNCHANGED `BMG.sym`, the
result is a `BMG.cod` every existing client loads without recompiling (the
version key lives in the .sym, and an implementation compiled against an
existing .sym keeps it).

    python3 mk_bmg.py gen            # gen/BMG.m, the production source
    python3 mk_bmg.py gen --test [--vmclip]   # + gen/BMGS.d, gen/BMGS.m for the test
    ../../../kbus/kronos/build_kronos.sh OUT gen/BMG.m        # -> OUT/BMG.cod

## What the microcode did (and what the Modula does)

| wrapper | microcode | now |
|---|---|---|
| `gbblt(mode,des,dofs,sou,sofs,n)` | bmg 2 | n bits from a bit offset to a bit offset, a destination word at a time, modes rep/or/xor/bic |
| `bmv` | 97h | the same in `rep`, safe under overlap (through a buffer, or backwards bit by bit when longer than `maxW`) |
| `_bblt` | EEh | `gbblt(rep, …)` |
| `dch` | bmg 3 | one cell of an unpacked font into a layer, mode bit 2 inverts |
| `in_rect` | bmg 0 | `0 <= x < w` and `0 <= y < h` (the wrapper's `-1` folded in) |
| `_vline` | bmg 1 | a column run; `rep` SETS the bit, as the microcode did |
| `_line` | bmg 5 | Bresenham with the VM's exact stepping, clipped by bisection to the bitmap; bit 0 of `PATTERN` gates each dot and the pattern rotates (dashed lines, which the VM ignores) |
| `_clip` | bmg 4 | the bisection clip of a line to the tool's rectangle |
| `_circ`, `_circf`, `_trif` | bmg 6, 9, 8 | the VM's steppers, verbatim |
| `_arc` | bmg 7 | gone: the VM never had it either; `arc` always takes BMG's own dot-by-dot path |

Three Kronos facts the port ran into: `<<` and `>>` of a BITSET are ROTATES
(rol/ror) — the original masks after every shift and clears bit 0 before a
`>>1`, and so does this code (`shl`/`shr` helpers); `DIV` FLOORS (-7 DIV 2 =
-4, the microcode's shift-subtract division as the VM implements it) while
the VM's C++ clip halves with truncation towards zero, so the bisection's
midpoints use a `half()` that truncates, or clipped lines land a pixel off;
and two anonymous `ARRAY [0..15] OF INTEGER` types are distinct, so buffers
that get assigned need a named type.

## The proof: `bmgtest.m` in the VM

The VM has the microcode. `bmgtest` draws the same operations through the
original `BMG` and through this code under the name `BMGS` (same `.d`) into two
4-plane bitmaps and compares the planes word for word: rectangles in every
mode, lines (axis-parallel, diagonal, clipped), dots, circles, filled circles,
rings, ellipses, filled triangles, polylines, frames, arcs crossing the edge,
bit-block copies (apart, overlapping both ways, every mode), scrolls, grids,
pattern fills, and text with the default font and `Px11.fnt` as read, unpacked
(the `dch` path) and packed — then all of it again with a shifted origin and a
smaller clip. `vmrun.sh` runs a program in the VM with files staged at
/usr1/u.

    python3 mk_bmg.py gen --test --vmclip
    B=../../../kbus/kronos/build_kronos.sh; $B out gen/BMGS.d gen/BMGS.m bmgtest.m
    ./vmrun.sh /tmp/bmg.log bmgtest out/BMGS.cod out/bmgtest.cod | grep -E "^(ok|DIFF|info|bmgtest)"

**Result (2026-11-24 19:50): 125 checks, all identical** with the `--vmclip`
variant; the two informational cases differ as expected (the VM ignores the
dashed-line pattern and has no microcode arc).

**One known divergence, deliberate.** The VM's `clip()` decrements the bounds a
second time after BMG's wrapper already passed `w-1, h-1`, so the VM's clipped
lines stop one pixel short of the clip rectangle's right and top edges. This
library clips to the full rectangle (what the wrapper's `-1`, mirrored from
`in_rect`, says the microcode received). `--vmclip` builds the test variant
with the VM's behaviour so the comparison is exact; the production `BMG.m`
differs from it in that one constant.

## On the card

Since 2026-11-24 19:45 `/bin/BMG.cod` on the 20K's card IS this library
(14,620 bytes, csum 12453, a visible file); the original microcoded one is
kept as `/usr1/kb/BMG.hw.cod` (and in the world images). Every program that
imports BMG now draws on the IGD480 planes — `igdfirst` run from `/` was the
proof. (Before the install, `BIN='. /bin /usr/bin'` let a copy in the current
directory take precedence: how the first picture was drawn from /usr1/c2 at
19:22.) To go back: `rm /bin/BMG.cod`, `cp /usr1/kb/BMG.hw.cod /bin/BMG.cod`.
