#!/bin/bash
# build_ped.sh OUTDIR -- compile the 1989 ped (excelsior/src/users/eugene/ped) for the 20K's
# IGD480 in the VM: every .d in def.sh's order, then every .m, in one staging directory so
# all version keys are consistent. pedMouse.m is the copy in this directory (osFiles.root is
# a function in the December world); cdsHash is left out (it imports mCodeMnem, which the
# world lacks, and nothing in ped imports cdsHash). ~2 minutes.
set -e
out=${1:?outdir}
H=$(cd "$(dirname "$0")" && pwd); R=$H/../../../../..
P=$R/excelsior/src/users/eugene/ped
D="VF VG SCRtty ModelPbl Model ModelFS ModelIO ModelMisc Windows Menu pedEditor cdsHeap cdsImp cdsSeq Points Chain DWS Layout pedVG pedChipType pedChips pedEdit pedMacro pedMouse pedScreen pedTools pedTopology"
M="Chain DWS Layout Menu pedChipType pedChips pedEdit Model ModelFS ModelIO ModelMisc pedEditor pedMacro pedScreen ModelPbl Points SCRtty VF pedTools pedTopology pedVG VG Windows cdsHeap cdsImp cdsSeq ped"
files=""
for n in $D; do files="$files $P/$n.d"; done
for n in $M; do files="$files $P/$n.m"; done
files="$files $H/pedMouse.m"
B=${BUILD:-$R/vm/vhdl/kbus/kronos/build_kronos.sh}
$B "$out" $files
