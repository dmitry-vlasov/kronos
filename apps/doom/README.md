# DOOM on the Kronos

linuxdoom-1.10 (id Software, GPL v2, `LICENSE.TXT`) ported to the Kronos
ANSI C toolchain (`toolchain/pcc`). ROADMAP direction 6.

`src/` began as id's sources unchanged (commit 80b2a73), so
`git diff 80b2a73 -- apps/doom/src` shows the whole port. Every change is
marked `Kronos:` or `port:` in a comment.

## Building and running

| command | what |
|---|---|
| `./build.sh` | Kronos build into `build/*.cod` (66 modules), with `pcc -q`. Compiles only what changed (`./build.sh clean` = from scratch, `ONLY=r_draw ./build.sh` = one module, no link). `HEAPKB` = the C heap of `i_main` (default 5000, for the VM; the 20K builds used 3900, because the loader reserves the whole heap). Fails on unresolved symbols and on any module of 64 KB or more. Links against `kstub/` (the OS's Time, Keyboard and CPD, as a library: no stub becomes a `.cod`). `kinc/` holds the few Unix headers DOOM includes. |
| `./hostbuild.sh` | The same sources built for Linux x86-64 into `build-host/doom`: the **golden model**. |
| `python3 trimwad.py IN OUT` | Copies a WAD without the `DP*` lumps (see below). |
| `python3 raw2png.py fNNNN.raw out.png [scale]` | Converts a dumped frame to PNG. |
| `python3 prof.py DUMP -f FRAMES` | Instructions by module and function, from a `KRONOS_PROF=DUMP` run of the VM (vm/int counts every instruction by module and PC and writes the counts when it is stopped). |
| `python3 perfsum2.py LOG [MHz]` | Per-frame summary of `-perf` output from the 20K (memory-path and CPU-path counter banks). |
| `fmtest/run.sh [SONG [SECONDS [VOLUME]]]` | The music sequencer of `i_sound.c`, run on the PC through the FM model; writes `fmtest/work/SONG.wav`. |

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
- `-cdraw`: the C code instead of the microcode instructions SYS 10h/11h/14h/15h
  (the pixel loops, 15h the shadow), 12h/13h (FixedMul, FixedDiv), 16h (the
  wall column's texture column, light and reciprocal) and 17h (the plane scan): needed on a core whose
  microcode predates them, where they trap. Decided once, in `main`.
- `-mb N`: zone size in MB (default 4; the VM has 7.5 MB in all).
- `-perf N`: on the 20K, every N frames prints its performance counters
  (lines `P ...` for the memory path and `Q ...` for the CPU path), for
  `perfsum2.py`.
- `-config FILE`: DOOM's own option. `-config nocfg` (a missing file) means
  the built-in defaults; use it for benchmarks (the card's `doomrc` has
  screenblocks 11).
- `-swcopy`: with `-gpu`, copy the frame with the CPU instead of the
  hardware copy (the cache's clean walk + the blitter).
- `-kdebug`: prints the first few key events, wipe steps and frames.
- `-kfirst N`, `-krep N`: the key release times in tics (default 20 and
  6, see "Playing" below); `-kquit N`: quit at tic N, as the quit prompt's
  `y` does (a test of the exit path without a keyboard).
- `-gpu`: the frames go to the panel through the Tang Nano 20K's GPU (run
  ON the 20K only: on the host and in the VM these addresses are the OS's
  RAM or out of range). Each frame is copied into the GPU's DOOM buffers and
  flipped at vblank. The palette goes to the host through kbusd's 256-colour
  mailbox, so the card's and the host's kbusd must both be the 2026-11-27 one.
  At exit the panel returns to text mode in the host's RGB332 colours.
  With `-gpu` the SOUND EFFECTS play too (`i_sound.c`, since 2026-12-01):
  the card's 8-voice mixer reads each DMX lump where W_CacheLumpNum put it
  and the samples reach the OneChipBook's speakers inside the video stream
  (doc/GPU.md 8). `-nosound` (or `-nosfx`) keeps it silent.
  The MUSIC plays on the card's FM synthesizer (since 2026-12-04):
  `-nomusic` turns it off, `-fmvol N` sets its level (FMCTL: 64 = x1,
  default 255).

### Playing on the 20K

The game clock is the OS's millisecond clock (`Time.sys_time`, the 50 Hz
tick), the keys come from the task's keyboard (Excelsior's `Keyboard`) and
the mouse from its pointing device (`CPD`: the card's profile sets
`CPD=/dev/mou0`, which kterm feeds with the host's USB mouse). DOOM calls the
three system modules directly through link stubs (`kstub/`, see its README),
as clib calls its Modula bridge. At the OneChipBook: `kterm`, log in on the
card, then

```
cd /usr1/doom
i_main -mb 3 -gpu
```

(`-warp 1 1` skips the title, `-skill N` sets the skill). The picture is on
the panel; the keys and the mouse go over the bus.

| key | does |
|---|---|
| arrows | move and turn |
| mouse | turn (left/right) and move (forward/back); left button fires, right strafes, middle moves forward |
| `x` | fire (a terminal cannot send Ctrl alone) |
| space | use (doors, switches) |
| `,` `.` | strafe |
| `1`..`7` | weapons |
| Tab | the map |
| `` ` `` or Esc Esc | the menu (a lone Esc waits in the terminal driver for an escape sequence) |
| Enter, `y`, `n` | the menu's choices |
| F1-F12 | as in DOOM, but F5 is the kterm terminal's own mouse mode |

A terminal sends characters, not presses and releases: every character is
a key press (as the keyboard's repeats were under DOS) and the release is
made up when the characters stop -- 20 tics (~570 ms) after a key that has
not repeated yet, so that a held key is not let go during the keyboard's
autorepeat delay (a tap lasts that long), and 6 tics after its last repeat.
The keyboard repeats only the last key pressed, so two keys cannot be held
together: turn with the mouse, move with the keys. Quit with F10 `y` (or
the menu); DOOM saves its settings to `doomrc` in the current directory.

To run in the VM, stage `build/*.cod` and the WAD on a volume
(`../../toolchain/pcc/tests/ansi/mkvol.py --clib ../../toolchain/pcc/crts/build3 --extra DIR`).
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
  marker). A function passed as a `void *` is shifted left by 2 (a
  procedure value made a byte pointer) and back right by 2 when it is
  stored into a function pointer, which loses its top two bits:
  M_StartMessage's `void *routine` made every menu prompt call garbage
  (now `void (*routine)(int)`). Keep procedure values in function-pointer
  types.
- **The OS.** The bridge's console read is end-of-file and its clock counts
  seconds; DOOM calls the OS's Time, Keyboard and CPD modules itself
  (`kstub/`). Procedures are numbered by the module's `.d` order; clink
  imports with the key -1, which the loader does not check.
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
- **2026-11-28: DOOM PLAYS.** A real clock (the OS's millisecond clock),
  the keyboard and the mouse from the OS (`k_input.c`, `kstub/`); proven on
  the card from its serial console by keys sent from the PC: the game runs
  35 tics a second, "up" held walks, "right" held turns, `x` fires, F10 `y`
  quits and saves `doomrc`. On the way: the menu's yes/no prompts called
  garbage (M_StartMessage took its routine as a `void *`, see the traps
  above) -- the quit prompt's `y` ended in an E-stack trap. A timedemo is
  unchanged frame for frame: its wipe is stepped as the whole-second clock
  stepped it (1 tic, then 35). demo1 measured by the new clock: 14.94 fps.
- **2026-11-28: the sprites** (`r_things.c`, the fuzz loop in `r_draw.c`):
  each post of a masked column goes straight to SYS 14h, R_DrawSprite fills
  its clip arrays with MOVE, the loops keep their invariants in locals:
  **15.33 fps** on the 20K (11,474 realtics), trace and frame sums
  identical to the host.
- **2026-11-28: the shadow (fuzz) column as SYS 15h**: proven in GHDL, the
  VM and on the card (identical), but no faster on demo1 (15.35 fps): the
  loop waits on its memory accesses, not on instructions.
- **2026-11-28: the wall column's setup as SYS 16h** (texture column, light,
  reciprocal; 66 instructions and a division a textured column):
  **15.74 fps** on the 20K (11,175 realtics), trace and frame sums identical
  to the host.
- **2026-11-28: the plane scan as SYS 17h** (R_DrawPlanes' search for the
  next column that differs): **15.84 fps** on the 20K (11,105 realtics),
  trace and frame sums identical to the host -- a frame 441 K instructions,
  and now the drawers' pixels (cache misses) are most of its time.
- **2026-11-29: the 20K's memory path and clock** (SDRAM auto-precharge and
  bank hash, a way-predicted 2-way D-cache, one-cycle stores, the clock at
  50.14 MHz): **18.35 fps** from the flash; then the byte-store micro-op
  (the drawers' read-merge-write of every pixel's word is gone): **19.07 fps**.
  See ROADMAP direction 6's status log.
- **2026-11-30: the frame goes to the panel by the hardware** (the data
  cache's clean walk, then a blitter copy out of RAM; 903bed5): on the panel
  **17.44 -> 18.86 fps**, headless 19.4.
- **2026-12-01: SOUND.** `i_sound.c` drives the 20K's 8-voice mixer
  (GPU.md 8, step 2e (3)): I_StartSound points a free voice (else the oldest)
  at the lump in memory -- no upload -- at its rate times DOOM's pitch
  (64 steps an octave) and linuxdoom's x^2 stereo law; a lump is PU_SOUND
  while a voice may play it, PU_CACHE after (all 55 sounds are 535 KB), and
  the data cache is cleaned after a fresh load (the mixer reads the SDRAM).
  I_GetSfxLumpNum follows `sfx->link` as linuxdoom does (the chaingun is the
  pistol at another pitch: without it, its first shot was an I_Error);
  I_Error turns the voices off. On the card: demo1 **with -trace 35 identical
  to the host** on all 143 samples, **9,245 / 9,266 realtics with sound,
  9,161 with -nosound** (about 1 %); gunshots and doors heard on the
  laptop's speakers. The first build put its helpers before the I_ entry
  points and trapped (TRAP 4Ch): see the note at the end.
- **2026-12-04: MUSIC.** The card got an FM synthesizer (`gpu_fm.vhdl`,
  GPU.md 8: 18 OPL-style 2-operator channels, two OPL2 banks + OPL3 pan, and
  a timed write queue). `i_sound.c` loads GENMIDI and plays the MUS lumps
  with the DMX voice logic ported from Chocolate Doom's `i_oplmusic.c`
  (voice allocation and replacement, double voices, fixed-pitch and
  percussion instruments, vol_map, the frequency curve scaled x 49716/48363
  for the card's 48,363 Hz rate). The writes go into the card's queue with
  their delay in lines (a MUS tick = 345 63/140 lines), ~0.2 s ahead, so the
  notes keep time whatever the frame rate; `I_MusicPoll` (exported after
  I_QrySongPlaying -- the numbering rule below) tops it up from `I_GetTime`.
  The level is x4 the first cut's (the user: too quiet beside the effects).
  demo1 with music 7,922-7,974 realtics, 7,672 without (~3.5 %), the frame
  sums identical to the host 13 times out of 13. Off the board:
  `fmtest/run.sh [SONG [SECONDS [VOLUME]]]` runs this file's sequencer on
  the PC through the FM model and writes `fmtest/work/SONG.wav`.
- **2026-12-04: the pipelined 20K core in the flash** (ROADMAP direction 8,
  `doc/PIPELINE.md`: the decoupled fetch unit, branch commits, burst refill,
  four-word data lines + a write buffer, the clock 51 -> 54 -> 57.86 MHz;
  cold start proven): demo1 **19.68 -> 24.55 fps headless**, **18.84 fps on
  the panel** with the effects and the music.
- **Played at the OneChipBook** through kterm with `-gpu`, keyboard and
  mouse: the user confirmed that the game plays well on the Kronos.
- **Next:**
  - more speed (direction 6's code; direction 8 closed the clock at
    57.86). What remains: the wall loop's own ~165 instructions a
    column (119 K a frame), the plane loop (~40 K), the sprites (~65 K),
    the status bar's face (V_DrawPatch 15 K), the BSP walk, the
    sight checks (P_DivlineSide 13 K) and the rest of the game logic;
  - true key presses and releases: the host's PS/2 receiver turns scan
    codes into characters in hardware (ps2_keyboard.vhdl), so the releases
    are lost before the OS; a register with the key states (or scan codes
    through kterm) would remove the made-up releases;
  - run on the OneChipBook host itself (today DOOM runs on the 20K card).

A trap met on the way: a Kronos module's procedures are numbered in the
order they are defined, and the other modules call them by number, fixed
when they were linked. A new function placed before the old ones renumbers
them, and any module not relinked and copied with it calls the wrong
procedure. Copy the whole build, or add new functions at the end of a file.
