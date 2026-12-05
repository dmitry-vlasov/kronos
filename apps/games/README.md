# The 1988 Kronos games on the 20K (2026-11-25)

`excelsior/src/users/misc/games` holds xonix, tetris, lr (a Lode Runner with
its own font and levels), chess, and an older generation (cave, udav, r2,
robot) on libraries this world no longer has. All of them draw on one device:
the **Labtam VDU**, an 800x300 two-plane bitmap that the 1988 workstation
shipped to an 8086-based graphics terminal, reached only through the small
`LabtamVDU` module (`layer[0..1]` pointers to the planes, `block` to transfer a
rectangle, `auto` for a periodic refresh).

`LabtamVDU.m` here is that module for the card's framebuffer: the two planes
are RAM arrays behind the same pointers, and `block` converts the rectangle
into an 800x300 8-bit framebuffer (VMODE 1 at 1C0000h, stride 200 words) that
the scanout's scaler stretches to the whole 1024x768 panel. That restores the
original proportions: the Labtam showed 800x300 on a 4:3 monitor, so its
pixels were 2.56 times taller than wide, and a 20x10 tetris block was square.
(The first version copied 1:1, centred, and the blocks came out flat.) Pixel
value = bit of layer 0 + 2 x bit of layer 1; the four colours (black, white,
red, yellow) go to the host's palette entries 0..3 through the IGD480 palette
registers. `stopVDU` (and the task's end) puts the panel back to the console.

`videoGames` (Leo 1988, the sprite and drawing layer of xonix, lr and chess)
calls the graphics microcode like ped's VG; `mk_videogames.py` replaces those
CODE procedures with the same Modula-2 (it imports ../ped/mk_vg.py's helpers).

Drifts of this world patched on the way: the games' own `Random` (next/reset;
the system has another module of that name) is compiled with them;
`Keyboard.busy_read` is gone (tetris carries a two-line one on
`Keyboard.ready`) and `Keyboard.pressed` is now `ready` (xonix, lr); lr's
`buf.ADR` on a STRING is refused by this mx, so lr reads its font into heap
memory instead (a first workaround through the descriptor read garbage and
ended in a bounds-check trap). tetris's `bbp` wrapper is Modula-2, and it takes the arrow keys
besides 7/8/9 (down = drop).

    ./build_games.sh out          # the whole set -> out/, ~3 minutes in the VM

(lr sometimes comes back empty from the VM's write-back race; rebuild it alone
against the set: `EXTRA="$(ls out/*.sym)" build_kronos.sh out/lr1 lr.m`.)

On the card everything lives in /usr1/games: the .cod files, `FONT10.fnt` (the
tree's `fnt/font10.fnt`, 10x12), `tetris.best`, `lr.bmf` and `lr.dat`. Run from
there:

    cd /usr1/games
    tetris     # arrows or 7/9 left/right, 8 or up rotate, space or down drop, p pause
    xonix      # 8/2/4/6 (or arrows where they arrive as key codes), 5 stops, +/- speed
    lr         # Lode Runner: arrows or 8/2/4/6; + / - pick the level after a game
    chess

## The 1987-88 generation: udav (2026-11-25)

cave, udav, r2 and robot (Dima, 1988) were written for the Kronos system
before Excelsior, on libraries that are lost: the old StdIO (streams),
Terminal and Keyboard, and Clock, Image, Edit, Args. `old88/` rebuilds what
the games call, from their call sites: `oStdIO`, `oTerminal`, `oKeyboard`
(new names, because today's StdIO, Terminal and Keyboard have other
interfaces), `Clock`, `Image`, `Edit`, `Args` (free names, so the games' imports
stay). `udav.m` here is the game pointed at them (plus one cast-as-lvalue the
compiler refuses); `old88/build_old88.sh` builds the set against ../../drivers/gpu/out's
LabtamVDU.sym.

**Only udav can come back as it was.** Its data survives in
`users/leo/games` (`.udav.pict`, levels `.udav.0`-`.5` and `.9`, `.udav.best`;
`misc/games` has the same files with the picture truncated to `.udav.pic`).
cave's picture and level files and robot's/r2's (`.robot.pict`, `.robot.N`)
exist nowhere, so those three would need new levels drawn.

udav ("boa"): steer the snake's head (arrows; 5 = no move), eat every frog
`@`, then the gate `=` opens and the head must reach it. Each keypress is one
step, the score is the number of steps, fewer is better. Stones `O` can be
pushed if there is room behind them; `x` is poison. Space restarts the level,
`+`/`-` change it; `udav N` starts at level N. Arrows work from the
OneChipBook's keyboard (kterm); the serial console only gives 5/space/+/-.
