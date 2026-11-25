#!/bin/bash
# build_games.sh OUTDIR -- the 1988 Kronos games for the 20K: LabtamVDU on the framebuffer
# (this directory), the games' own Random (next/reset -- the system's Random is another
# module of the same name), tetris with its bbp in Modula-2; later videoGames + xonix/lr/chess.
set -e
out=${1:?outdir}
H=$(cd "$(dirname "$0")" && pwd); R=$H/../../../../..
B=$R/vm/vhdl/kbus/kronos/build_kronos.sh
TMO=${TMO:-900} WAIT=${WAIT:-240} $B "$out" $H/Random.d $H/Random.m $H/LabtamVDU.d $H/LabtamVDU.m $H/tetris.m
