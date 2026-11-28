# DOOM on the Kronos

linuxdoom-1.10 (id Software, GPL v2, `LICENSE.TXT`) ported to the Kronos
ANSI C toolchain (`vm/pcc-host`). ROADMAP direction 6.

`src/` began as id's sources unchanged (commit 80b2a73), so
`git diff 80b2a73 -- vm/doom/src` shows the whole port. Every change is
marked `Kronos:` or `port:` in a comment.

## Building and running

| command | what |
|---|---|
| `./build.sh` | Kronos build into `build/*.cod` (64 modules). Fails on unresolved symbols and on any module of 64 KB or more. |
| `./hostbuild.sh` | The same sources built for Linux x86-64 into `build-host/doom`: the **golden model**. |
| `python3 trimwad.py IN OUT` | Copies a WAD without the `DP*` lumps (see below). |
| `python3 raw2png.py fNNNN.raw out.png [scale]` | Converts a dumped frame to PNG. |
| `python3 prof.py DUMP -f FRAMES` | Instructions by module and function, from a `KRONOS_PROF=DUMP` run of the VM (vm/int counts every instruction by module and PC and writes the counts when it is stopped). |

The IWAD lives in `wad/` (git-ignored):

```
python3 trimwad.py /usr/share/games/doom/doom1.wad wad/doom1.wad
```

Excelsior files end at 4 MB (1024 blocks). The shareware doom1.wad 1.9 needs
1025 blocks; without the PC-speaker sounds it needs exactly 1024.

Options added by the port:

- `-timedemo demo1`: the 1.9 demos (version 109) are accepted.
- `-trace N`: every N gametics prints the tic, the P_Random index, the
  player, and a hash of every mobj. Diff the Kronos run against
  `build-host/doom` to find a desync.
- `-dump N [-dumpevery M]`: writes frame N (and every M-th frame after it) to
  `fNNNN.raw` (768-byte palette + 320x200 pixels).
- `-fsum N`: prints `S <frame> <sum>` (FNV-1a of the 64,000 pixels) every N
  frames; compare with `build-host/fsum.txt` (made by `build-host/doom` with
  the same option). Use it instead of `-dump` on the card and in the VM.
- `-cdraw`: the C code instead of the microcode instructions SYS 10h/11h/14h
  (the pixel loops) and 12h/13h (FixedMul, FixedDiv): needed on a core whose
  microcode predates them, where they trap. Decided once, in `main`.
- `-mb N`: zone size in MB (default 4; the VM has 7.5 MB in all).
- `-gpu`: the frames go to the panel through the Tang Nano 20K's GPU (run
  ON the 20K only: on the host and in the VM these addresses are the OS's
  RAM or out of range). Each frame is copied into the GPU's DOOM buffers and
  flipped at vblank. The palette goes to the host through kbusd's 256-colour
  mailbox, so the card's and the host's kbusd must both be the 2026-11-27 one.
  At exit the panel returns to text mode in the host's RGB332 colours.

To run in the VM, stage `build/*.cod` and the WAD on a volume
(`../pcc-host/tests/ansi/mkvol.py --clib ../pcc-host/crts/build3 --extra DIR`).
Boot with `XD1=excelsior/xd/xd1.dsk`, the December world that clib's bridge
is keyed to, then `cd /usr1/t; i_main -timedemo demo1`. Trap dumps go to the
VM log's `.err` file.

## What the platform required

- **Data layout.** `short` is 4 bytes and every struct member is
  word-aligned, so the WAD's packed records cannot be overlaid with structs.
  `p_setup.c`'s loaders, `R_InitTextures` and the blockmap read the records
  field by field (`m_swap.h` RS16/RU16/RS32). Patches are converted on load
  into the native `patch_t` (`W_CachePatchNum/Name`), and `column_t` is a byte
  pointer. f_wipe's 2-pixel `short`s are copied as byte pairs.
- **Arithmetic.** pcc `-q` provides truncating signed `/` `%` and real
  unsigned compares. Unsigned division is still the signed instruction, and
  pcc `-q` warns at each site: `UDiv`, `FixedRecip32`. FixedMul and FixedDiv
  are done in 32 bits (there is no `long long`, and `double` is a 32-bit float).
- **64 KB per module.** The saved return PC has 16 bits, and pcc initialises
  arrays with code (about 10 bytes an element). That is why `finesine` is
  split over `tables_s.c` and `tables_s2.c`.
- **Pointers.** `(void *)2` stored into a `void **` becomes 0 (z_zone's
  marker).
- **The C library.** clib's printf has no `%i`, and the bridge's `access()`
  always fails (`I_Access` replaces it). The library lacks `strcasecmp` and
  `alloca`, and its clock counts whole seconds.

## Status

- **2026-11-26:** demo1 plays IN SYNC in the VM: `-trace 35` identical to the
  host model on all 143 samples (the one desync was `(signed char)`: pcc ignores
  `signed` and a byte through a pointer loads zero-extended). About 13 frames/s
  headless. The host model plays it in 3 s (5026 gametics, as woof-doom).
- **2026-11-27: DOOM runs ON SILICON, on the Tang Nano 20K's Kronos** (its own
  SD card; files via its FAT partition, `MSDOS &`, `mou /mnt /dev/xd3
  fs=MSDOS`, `cp`, `unpack /mnt/doom.arc` into /usr1/doom). Built with
  `HEAPKB=3900` (the loader reserves the whole heap: 14 MB was "HALT 80h no
  memory"), run as `i_main -timedemo demo1 -mb 3`: **5026 gametics in 1179 s
  = 4.26 fps** at full detail, headless. **`-trace 35` on the card is
  identical to the host model on all 143 samples.** A run with `-dump 100`
  went silent and needed a reset (writing the frame file from DOOM on the
  card; unconfirmed, `unpack` writes files there fine).
- **2026-11-27 (later): the picture on the panel, in DOOM's colours**
  (`i_main -timedemo demo1 -mb 3 -gpu` on the 20K, seen by the user): 4.12
  fps against 4.25 headless, so the display costs about 8 ms a frame.
- **2026-11-27, the profile** (`prof.py`, below): 2.235 M Kronos
  instructions a frame. R_DrawColumn 38.6 % (27 instructions a pixel, 30,660
  pixels a frame), R_DrawSpan 25.3 % (37 a pixel, 15,152 pixels), then
  R_RenderSegLoop 5.6 %, the fixed-point functions 5.9 %, the plane setup 5 %,
  memset + memcpy 4.2 %, V_DrawPatch 2.1 %, sprites 3.4 %, the game logic
  about 2.7 %.
- **2026-11-27 (night): the 20K at 46.29 MHz**: 6.40 fps (27,475 realtics),
  trace identical.
- **2026-11-27 (late night): the pixel loops in microcode.** R_DrawColumn and
  R_DrawSpan hand a parameter block (`k_dcblk`/`k_dsblk`, in `k_draw.c`) to
  two new instructions, SYS 10h and 11h (`asm(" lw k_dcblk"); asm(" sys
  16")`), which run DOOM's loops in the FPGA microcode at about 24 and 27
  cycles a pixel; vm/int implements the same. On the 20K: **10.60 fps
  headless** (16,590 realtics, every captured trace sample and frame sum
  identical to the host) and **9.97 fps on the panel with `-gpu`**.
- **2026-11-27 (night): FixedMul and FixedDiv in microcode** (SYS 12h and
  13h; `m_fixed.c`): **11.27 fps** on the 20K (15,610 realtics), all 143 trace
  samples and 100 frame sums identical to the host; 10.83 fps with `-gpu`.
- **2026-11-27 (night): word-at-a-time memset and memcpy** (`k_memset`,
  `k_memcpy` in `k_draw.c`, renamed in by `k_mem.h` in the four modules that
  fill and copy every frame): **11.80 fps** on the 20K (14,910 realtics),
  trace and frame sums identical to the host.
- **2026-11-28: the status bar redraws a number only when it changed**
  (`st_lib.c`): **12.29 fps** on the 20K (14,315 realtics), trace and frame
  sums identical to the host.
- **2026-11-28: R_DrawColumn pushes the column's values on the E-stack**
  for a new SYS 14h (50 instructions a call, was 76): **12.44 fps** on the
  20K (14,140 realtics), trace and frame sums identical to the host.
- **2026-11-28: the wall loop** (`R_RenderSegLoop`, `r_segs.c`) without its
  five calls a column: clip values read once, the reciprocal inline, the
  texture column inline with the last patch remembered per tier, FixedMul
  as SYS 12h and the column as SYS 14h in place: **13.81 fps** on the 20K
  (12,740 realtics), trace and frame sums identical to the host (and the
  host model, built from the same C, identical to its old self).
- **2026-11-28: the plane setup** (`r_plane.c`): R_DrawPlanes calls
  R_MakeSpans only where a column differs from the one before (250 calls a
  frame instead of 1178), and R_MapPlane does FixedMul as SYS 12h and fills
  SYS 11h's block itself: **15.09 fps** on the 20K (11,655 realtics), trace
  and frame sums identical to the host.
- **Next:**
  - more speed. What remains outside the drawers: the sprites
    (R_DrawMaskedColumn, R_DrawSprite, R_DrawVisSprite, the fuzz loop,
    ~100 K instructions a frame), the wall loop's own ~200 instructions a
    column, the plane loop's ~30 a column, the BSP walk and the game logic;
  - a 35 Hz `I_GetTime` from the OS timer (needed to play rather than
    timedemo);
  - keyboard input over the bus (`kterm` on the host already feeds the card);
  - run on the OneChipBook host.

A trap met on the way: a Kronos module's procedures are numbered in the
order they are defined, and the other modules call them by number, fixed
when they were linked. A new function placed before the old ones renumbers
them, and any module not relinked and copied with it calls the wrong
procedure. Copy the whole build, or add new functions at the end of a file.
