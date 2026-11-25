#!/bin/bash
# build_bcad.sh OUTDIR -- compile bCAD (excelsior/src/users/bCad, 1991) for the 20K in the VM,
# in make.@'s order: the eleven .d, the eleven .m, then bcad and pf (the font editor).
# Against the world's /sym (pmWnd, pmWM, pmCrs, pmPUP, Fonts, Screen, CPD ... are there).
set -e
out=${1:?outdir}
H=$(cd "$(dirname "$0")" && pwd); R=$H/../../../../..
P=$R/excelsior/src/users/bCad
D="bcDef bcObj bcMath bcPM bcText bcBase bcDraft bcDim bcSet bcTool bcFile"
files=""
for n in $D; do files="$files $P/$n.d"; done
python3 $H/mk_bcfile.py $H/gen >/dev/null          # bcFile.m that turns junk REALs (a 2D file's z) into 0.0
for n in $D; do if [ -f $H/gen/$n.m ] && [ $n = bcFile ]; then files="$files $H/gen/$n.m"; else files="$files $P/$n.m"; fi; done
files="$files $P/bcad.m $P/pf.m"
B=${BUILD:-$R/vm/vhdl/kbus/kronos/build_kronos.sh}
TMO=${TMO:-3600} WAIT=${WAIT:-300} $B "$out" $files
