#!/bin/bash
# push_bcad.sh PORT -- put bCAD on the card: stage/ (the .cod set incl. the software Fonts,
# pmWnd, pmPUP, which the loader takes from "." before /bin, and the data files under the
# names the code opens) -> /usr1/bcad; the launchers bcad.@ and pf.@ -> /etc.
set -e
H=$(cd "$(dirname "$0")" && pwd); U=$H/../../../../uart
P=${1:?port}
PORT=$P timeout 30 python3 $U/sercmd.py 'mkdir /usr1/bcad\r' 4 >/dev/null 2>&1 || true
PORT=$P PUSH_FAST=1 $U/pushcod.sh /usr1/bcad $H/stage/*
PORT=$P PUSH_FAST=1 $U/pushcod.sh /etc $H/launch/*.@
