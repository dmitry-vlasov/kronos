#!/bin/bash
# run_fetch_checks.sh -- the FetchUnit alone against the scripted port model
# (tb_fetch.vhdl; direction 8 phase 2 step 1), plus the imm8-fuse constants
# against the microcode (check_fuse.py; step 2) and the branch-commit
# assumptions (check_take.py; step 3). Prints FETCH-CHECKS PASS.
set -e
cd "$(dirname "$0")"
python3 check_fuse.py
python3 check_take.py
G=${GHDL:-ghdl-llvm}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"
WB=work_fetch; rm -rf $WB && mkdir $WB; W=--workdir=$WB
$G -a $STD $W ../src/Fetch.vhdl tb_fetch.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_fetch; RUN="$G -r $STD $W tb_fetch" ;;
    *)               $G -e $STD $W -o $WB/tb_fetch tb_fetch; RUN="$WB/tb_fetch" ;;
esac
$RUN --stop-time=300us
echo "--- NOBYP=1 (i_ready without the landing bypass)"
$RUN --stop-time=300us -gNOBYP=1
