# The 1988 Kronos games on the 20K (2026-11-25)

`excelsior/src/users/misc/games` holds xonix, tetris, lr (a Lode Runner with
its own font and levels), chess, and an older generation (cave, udav, r2,
robot) on libraries this world no longer has. All of them draw on one device:
the **Labtam VDU**, an 800x300 two-plane bitmap that the 1988 workstation
shipped to an 8086-based graphics terminal, reached only through the small
`LabtamVDU` module (`layer[0..1]` pointers to the planes, `block` to transfer a
rectangle, `auto` for a periodic refresh).

`LabtamVDU.m` here is that module for the card's framebuffer: the two planes
are RAM arrays behind the same pointers, `block` converts the rectangle into
the 1024x768 8-bit framebuffer (VMODE 1 at 1C0000h), centred, pixel value =
bit of layer 0 + 2 x bit of layer 1, through a 256-entry nibble table; the
four colours (black, white, red, yellow) go to the host's palette entries 0..3
through the IGD480 palette registers. `stopVDU` (and the task's end) puts the
panel back to the text console.

Two drifts of this world patched on the way: the games' own `Random`
(next/reset; the system has another module of that name) is compiled with
them, and `Keyboard.busy_read` is gone, so `tetris.m` carries a two-line
`busy_read` on `Keyboard.ready`. tetris's `bbp` opcode wrapper is Modula-2 (no
such opcode on the FPGA), as in ped's Menu.

    ./build_games.sh out          # Random, LabtamVDU, tetris -> out/

On the card: /usr1/games holds the .cod files, `FONT10.fnt` (the tree's
`fnt/font10.fnt`: 10x12, 12300 bytes) and `tetris.best`. Run from there:

    cd /usr1/games
    tetris            # 7 left, 9 right, 8 rotate, space drop, p pause, Enter after game over

Next: `videoGames` (the sprite layer of xonix, lr and chess) needs the same
treatment as ped's VG — its CODE procedures are the graphics microcode.
