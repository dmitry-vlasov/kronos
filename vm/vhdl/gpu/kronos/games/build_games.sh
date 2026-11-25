#!/bin/bash
# build_games.sh OUTDIR -- the 1988 Kronos games for the 20K, one key-consistent set:
# the games' own Random (next/reset -- the system's Random is another module of the same
# name), LabtamVDU on the framebuffer (this directory), videoGames without the graphics
# microcode (mk_videogames.py), tetris (bbp in Modula-2, busy_read on Keyboard.ready, arrows),
# xonix and lr (copies here: key.pressed -> key.ready; lr: buf.ADR), chessBoard + chess
# (unchanged originals). ~3 minutes in the VM.
set -e
out=${1:?outdir}
H=$(cd "$(dirname "$0")" && pwd); R=$H/../../../../..
G=$R/excelsior/src/users/misc/games
B=$R/vm/vhdl/kbus/kronos/build_kronos.sh
python3 $H/mk_videogames.py $H/gen >/dev/null
TMO=${TMO:-1800} WAIT=${WAIT:-300} $B "$out" \
  $H/Random.d $H/LabtamVDU.d $G/videoGames.d $G/chessBoard.d \
  $H/Random.m $H/LabtamVDU.m $H/gen/videoGames.m $H/tetris.m \
  $H/xonix.m $H/lr.m $G/chessBoard.m $G/chess.m || echo "(some module failed: see $out/compile.log)"
cp $R/excelsior/src/fnt/font10.fnt "$out/FONT10.fnt"
cp $G/tetris.best $G/lr.bmf $G/lr.dat "$out/"
