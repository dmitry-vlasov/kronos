#!/bin/bash
# mem_bist (src/mem_bist.vhdl) against sdram20k and the strict SDRAM model:
# a clean run must report e=00000000, and capturing the read data a cycle
# late or early must make it report wrong words. A check that has never fired
# has not been tested. CLK=46285714 runs it at the 46 MHz build's clock.
set -e
cd "$(dirname "$0")"
rm -rf work_bist && mkdir work_bist
W="--workdir=work_bist"; STD="--std=08 -frelaxed"
ghdl -a $STD $W ../src/sdram20k.vhdl sdram20k_model.vhdl ../src/mem_bist.vhdl tb_mem_bist.vhdl
ghdl -e $STD $W tb_mem_bist
run() {   # <label> <expect clean|errors> [generics...]
    local label=$1 expect=$2; shift 2
    local out; out=$(ghdl -r $STD $W tb_mem_bist ${CLK:+-gCLK_HZ=$CLK} "$@" 2>&1 | grep -a "BIST MT" | sed 's/.*BIST //')
    local got=errors; echo "$out" | tail -1 | grep -q "e=00000000 f=0 a=000000 x=00000000 g=00000000" && got=clean
    [ -z "$out" ] && got=none
    if [ $got = $expect ]; then echo "ok    $label"; else echo "WRONG $label (expected $expect, got $got)"; fi
    echo "$out" | sed 's/^/        /'
    [ $got = $expect ]
}
st=0
run "clean, 3 passes over 8K words, tight"  clean  -gN_PASS=3 || st=1
run "clean, 2 passes, loose (2 idle cycles)" clean  -gTIGHT=false || st=1
run "NEG: capture one cycle late"          errors -gCAP_ADJ=1 || st=1
run "NEG: capture one cycle early"         errors -gCAP_ADJ=-1 || st=1
exit $st
