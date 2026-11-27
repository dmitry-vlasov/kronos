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
- `-mb N`: zone size in MB (default 4; the VM has 7.5 MB in all).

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
- **Next:**
  - run on the board;
  - a 35 Hz `I_GetTime` from the OS timer;
  - the 20K card as the display;
  - keyboard input;
  - speed. The column loop is about 27 Kronos instructions a pixel.
