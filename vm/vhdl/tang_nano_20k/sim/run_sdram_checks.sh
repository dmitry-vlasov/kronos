#!/bin/bash
# The SDRAM controller against the strict model: one positive run and the
# negative controls that prove the model can fail it. A check that has never
# fired has not been tested.
set -e
cd "$(dirname "$0")"
rm -rf work_sdram && mkdir work_sdram
W="--workdir=work_sdram"; STD="--std=08 -frelaxed"
ghdl -a $STD $W ../src/sdram20k.vhdl sdram20k_model.vhdl tb_sdram20k.vhdl
ghdl -e $STD $W tb_sdram20k
run() {   # <label> <expect pass|fail> [generics...]
    local label=$1 expect=$2; shift 2
    local out; out=$(ghdl -r $STD $W tb_sdram20k "$@" 2>&1 | grep -aE "SDRAM20K|MISMATCH|LINE" | head -5)
    local got=fail; echo "$out" | grep -q "SDRAM20K PASS" && got=pass
    if [ $got = $expect ]; then echo "ok    $label"; else echo "WRONG $label (expected $expect)"; fi
    echo "$out" | sed 's/^/        /'
    [ $got = $expect ]
}
st=0
run "controller vs strict model"                  pass || st=1
run "NEG: capture one cycle late"                 fail -gCAP_ADJ=1 -gN_OPS=2000 || st=1
run "NEG: capture one cycle early"                fail -gCAP_ADJ=-1 -gN_OPS=2000 || st=1
run "NEG: controller told 10 MHz (init too short)" fail -gCLK_HZ_CTRL=10000000 -gN_OPS=2000 || st=1
run "NEG: controller told 100 MHz (refresh too rare)" fail -gCLK_HZ_CTRL=100000000 -gN_OPS=20000 || st=1
exit $st
