# Launchers: start the common programs from any directory (2026-11-25)

Excelsior's shell finds `name.@` scripts through **ETC** (`. /etc /usr/etc`), not BIN
(Shell.m: `bio.lookup(exe.etc, ...)`), so these go into `/etc`. A script runs inside the
calling shell, so its `cd` stays; ped and the games read their data from the current
directory, which is why each one changes there first. `$1`..`$9` are the arguments.

On the card (`card/` -> the card's /etc):

| command | does |
|---|---|
| `ped [arg]` | `cd /usr1/ped`, `igdfirst` (graphics mode), ped, then back to the text console |
| `tetris`, `xonix`, `chess`, `lr`, `udav [level]` | `cd /usr1/games`, the game, then back to the text console |
| `igdfirst` | the IGD480 test picture (graphics mode) |
| `textmode` | `gputest text`: the panel back to the text console |
| `gputest ...` | /usr1/c2/gputest |
| `scrunlock` | release a screen lock a dead ped left behind |
| `kbusd ...` | /usr1/kb/kbusd (e.g. `kbusd stat`) |
| `bcad`, `pf` | from `../bcad/launch/` (pushed by `bcad/push_bcad.sh`): `cd /usr1/bcad`, `igdfirst` (graphics mode), the program, then back to the text console |
| `doom [args]` | `cd /usr1/doom`, `i_main -mb 3 -gpu [args]` (e.g. `doom -warp 1 1`, `-skill 3`), then back to the text console (2026-11-30) |

On the host (`host/` -> the host's /etc): `kterm` = /usr1/c2/kterm.

Push: `PORT=<card port> PUSH_FAST=1 vm/uart/pushcod.sh /etc vm/vhdl/gpu/kronos/launch/card/*.@`
(the host: PORT=/dev/ttyUSB0 ... host/*.@). Copies also sit in the card's /bin (first
attempt, harmless). Note `cp` on the card stops to ask before overwriting.
