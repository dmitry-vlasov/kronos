#!/bin/bash
# The SDRAM controller against the strict model: positive runs at both clocks
# and with each policy, and the negative controls that prove the model can
# fail it. A check that has never fired has not been tested.
set -e
cd "$(dirname "$0")"
rm -rf work_sdram && mkdir work_sdram
W="--workdir=work_sdram"; STD="--std=08 -frelaxed"
ghdl -a $STD $W ../src/sdram20k.vhdl sdram20k_model.vhdl tb_sdram20k.vhdl
ghdl -e $STD $W tb_sdram20k
run() {   # <label> <expect pass|fail> [generics...]
    local label=$1 expect=$2; shift 2
    local out; out=$(ghdl -r $STD $W tb_sdram20k "$@" 2>&1 | grep -aE "SDRAM20K|MISMATCH|LINE|WRITE PORT" | head -6)
    local got=fail; echo "$out" | grep -q "SDRAM20K PASS" && got=pass
    if [ $got = $expect ]; then echo "ok    $label"; else echo "WRONG $label (expected $expect)"; fi
    echo "$out" | sed 's/^/        /'
    [ $got = $expect ]
}
F46="-gCLK_PS=21605 -gCLK_HZ_CTRL=46285714"
st=0
run "controller vs strict model, 30.857 MHz"                 pass || st=1
run "controller vs strict model, 46.286 MHz (the board)"     pass $F46 || st=1
run "controller vs strict model, 50.143 MHz"                 pass -gCLK_PS=19943 -gCLK_HZ_CTRL=50142857 || st=1
run "controller vs strict model, 51.000 MHz (the board since 2026-11-29 evening)" pass -gCLK_PS=19608 -gCLK_HZ_CTRL=51000000 || st=1
run "controller vs strict model, 54.000 MHz"                 pass -gCLK_PS=18519 -gCLK_HZ_CTRL=54000000 || st=1
run "controller vs strict model, 57.857 MHz"                 pass -gCLK_PS=17284 -gCLK_HZ_CTRL=57857142 || st=1
run "old policy (open rows, plain banks), 46.286 MHz"        pass $F46 -gAUTO_PRE=false -gBANK_XOR=false || st=1
run "auto-precharge, plain banks, 46.286 MHz"                pass $F46 -gBANK_XOR=false || st=1
run "open rows, hashed banks, 46.286 MHz"                    pass $F46 -gAUTO_PRE=false || st=1
run "NEG: capture one cycle late"                 fail -gCAP_ADJ=1 -gN_OPS=2000 || st=1
run "NEG: capture one cycle early"                fail -gCAP_ADJ=-1 -gN_OPS=2000 || st=1
run "NEG: controller told 10 MHz (init too short)" fail -gCLK_HZ_CTRL=10000000 -gN_OPS=2000 || st=1
run "NEG: controller told 100 MHz (refresh too rare)" fail -gCLK_HZ_CTRL=100000000 -gN_OPS=20000 || st=1
run "NEG: auto-precharge guard one cycle short, 46.286 MHz" fail $F46 -gAP_ADJ=-1 -gN_OPS=2000 || st=1
run "NEG: no write recovery before auto-precharge, 46.286 MHz" fail $F46 -gWRA_CTRL=0 -gN_OPS=2000 || st=1
run "NEG: controller told tRAS 30 ns, 50.143 MHz (a read's precharge too early)" fail -gCLK_PS=19943 -gCLK_HZ_CTRL=50142857 -gRAS_CTRL=30 -gN_OPS=2000 || st=1
run "NEG: controller told tRCD 17 ns, 57.857 MHz (a column 1 clock = 17.3 ns after ACTIVE)" fail -gCLK_PS=17284 -gCLK_HZ_CTRL=57857142 -gRCD_CTRL=17 -gN_OPS=2000 || st=1
# the wb burst reads (2026-12-02): every positive run above already streams
# 400 bursts through the model; this control proves the model would catch a
# burst whose FIRST beat carried the auto-precharge (the later beats then
# read a precharging bank)
run "NEG: a burst's beat 0 auto-precharges, 51.000 MHz" fail -gCLK_PS=19608 -gCLK_HZ_CTRL=51000000 -gBR_EARLY=true -gN_OPS=2000 || st=1
exit $st
