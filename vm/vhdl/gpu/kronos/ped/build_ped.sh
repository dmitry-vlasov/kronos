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
M="Chain DWS Layout pedChipType pedChips pedEdit Model ModelFS ModelIO ModelMisc pedEditor pedMacro pedScreen ModelPbl Points SCRtty VF pedTools pedTopology pedVG Windows cdsHeap cdsImp cdsSeq ped"
files=""
for n in $D; do files="$files $P/$n.d"; done
python3 $H/mk_vg.py $H/gen >/dev/null                 # VG.m and Menu.m without the graphics microcode
python3 $H/mk_ped.py $H/gen >/dev/null                # Windows SCRtty pedVG pedChips pedMacro pedTopology pedScreen, likewise
for n in $M; do if [ -f $H/gen/$n.m ]; then files="$files $H/gen/$n.m"; else files="$files $P/$n.m"; fi; done
files="$files $H/pedMouse.m $H/gen/VG.m $H/gen/Menu.m"
B=${BUILD:-$R/vm/vhdl/kbus/kronos/build_kronos.sh}
TMO=${TMO:-3600} WAIT=${WAIT:-300} $B "$out" $files
