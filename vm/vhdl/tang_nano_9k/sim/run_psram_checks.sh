#!/bin/bash
# ===========================================================================
# NEGATIVE CONTROLS for tb_psram_ctrl.
# ===========================================================================
#
# Modelled on onechipbook_kronos/sim/run_cache_checks.sh, and for the same
# reason: a green test run is not evidence on its own. The suite has to be
# shown capable of catching each failure mode it claims to cover.
#
# That matters more than usual here because the PSRAM model is not an
# independent implementation -- I wrote it from my own phase-1 measurements, so
# a controller and a model that share a misunderstanding would agree perfectly
# and both be wrong. These mutations at least prove the tests have teeth.
#
#   0  baseline        the real controller                    must PASS
#   1  no-buffer       hit detection disabled                 must FAIL (hit count)
#   2  stale-buffer    write hit does not update the buffer   must FAIL (coherence)
#   5  no-word-valid   read hit ignores the per-word valid bit must FAIL (a
#                      write-allocated entry holds garbage in the words nobody
#                      wrote; serving those is silent corruption)
#   3  fast-commands   MIN_PERIOD below the measured minimum  must FAIL (model corrupts)
#   4  wrong-channel   channel picked by the wrong addr bit   must FAIL (aliasing)
#
# Mutation 1 is the one that matters most, exactly as in run_cache_checks.sh: a
# controller whose burst buffer never hits passes every correctness check while
# delivering none of the speedup the whole port depends on.
#
# Mutation 3 is really a test OF THE MODEL: it proves the model is hostile about
# command spacing rather than politely tolerant, which is the property that
# stops simulation from blessing a design the board would corrupt.
set -u
cd "$(dirname "$0")"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
SRC=../src

run_case () {
    local name="$1" ctrl="$2" expect="$3"
    rm -rf work_chk && mkdir work_chk
    ghdl -a $STD --workdir=work_chk psram_cfg.vhdl psram_model.vhdl $SRC/BlockRamDC.vhdl \
        "$ctrl" tb_psram_ctrl.vhdl \
        > /dev/null 2>&1 || { echo "  $name: ANALYSIS ERROR"; return 1; }
    if timeout 600 ghdl -r $STD --workdir=work_chk tb_psram_ctrl \
            --stop-time=3ms 2>&1 | grep -q "tb_psram_ctrl: PASS"; then
        got=PASS
    else
        got=FAIL
    fi
    if [ "$got" = "$expect" ]; then
        echo "  [ok]   $name -> $got (expected $expect)"
        return 0
    else
        echo "  [BAD]  $name -> $got (expected $expect)"
        return 1
    fi
}

bad=0
echo "== psram_controller negative controls =="

run_case "0 baseline" "$SRC/psram_controller.vhdl" PASS || bad=1

sed "s/if used(i) = '1' and tags(i) = t then return i; end if;/if false then return i; end if;/" \
    $SRC/psram_controller.vhdl > /tmp/pc_nobuf.vhdl
run_case "1 no-buffer" /tmp/pc_nobuf.vhdl FAIL || bad=1

# The write hit now stores straight into BSRAM, so the old mutation (deleting a
# buf_line assignment) no longer has a target. Suppress the write enable
# instead: the buffer then reports a hit and hands back stale data.
sed "s/br_wea <= wb_we;                 -- write hit stores immediately/br_wea <= '0';/" \
    $SRC/psram_controller.vhdl > /tmp/pc_stale.vhdl
run_case "2 stale-buffer" /tmp/pc_stale.vhdl FAIL || bad=1

# Mutation 3 originally shrank the controller's MIN_PERIOD and expected a
# failure. It PASSED -- the controller's CDC round trip through the 27 MHz
# domain already spaces commands far beyond 18 cycles regardless of MIN_PERIOD,
# so the control was testing something this architecture cannot do. Drive the
# MODEL directly instead; that is what the claim was really about.
echo "  -- model spacing (tb_psram_model) --"
rm -rf work_chk && mkdir work_chk
ghdl -a $STD --workdir=work_chk psram_cfg.vhdl psram_model.vhdl tb_psram_model.vhdl >/dev/null 2>&1
if timeout 300 ghdl -r $STD --workdir=work_chk tb_psram_model \
        -gVIOLATE=false --stop-time=1ms 2>&1 | grep -q "PASS"; then
    echo "  [ok]   3a legal spacing  -> clean"
else
    echo "  [BAD]  3a legal spacing  -> model corrupts a LEGAL burst"; bad=1
fi
if timeout 300 ghdl -r $STD --workdir=work_chk tb_psram_model \
        -gVIOLATE=true --stop-time=1ms 2>&1 | grep -q "PASS"; then
    echo "  [ok]   3b spacing violation -> corrupted, as on hardware"
else
    echo "  [BAD]  3b spacing violation -> model is TOO POLITE"; bad=1
fi

sed 's/ch      <= q_addr(ADDR_BITS-1);/ch      <= q_addr(4);/' \
    $SRC/psram_controller.vhdl > /tmp/pc_chan.vhdl
run_case "4 wrong-channel" /tmp/pc_chan.vhdl FAIL || bad=1

# Write-combining allocates an entry WITHOUT a fill read, so the words nobody
# wrote hold garbage. Only the per-word valid bit stops a later read being
# served that garbage -- exactly the silent-corruption shape this project has
# been bitten by twice. If the suite cannot catch its removal, it is not
# testing the thing that makes write-combining safe.
sed "s/elsif idx >= 0 and buf_val(idx)(w) = '1' then/elsif idx >= 0 then/" \
    $SRC/psram_controller.vhdl > /tmp/pc_noval.vhdl
run_case "5 no-word-valid" /tmp/pc_noval.vhdl FAIL || bad=1

echo
if [ $bad -eq 0 ]; then
    echo "ALL NEGATIVE CONTROLS BEHAVED AS EXPECTED"
else
    echo "SOME CONTROLS MISBEHAVED -- the suite does not have the teeth it claims"
fi
exit $bad
