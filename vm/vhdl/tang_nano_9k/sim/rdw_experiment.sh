#!/bin/bash
# ===========================================================================
# Does the cache depend on same-port read-during-write returning NEW data?
#
# Simulation has always used the CYCLONE-faithful BlockRam (same-port RDW ->
# new data, which Cyclone forces). The Tang Nano synthesises src/BlockRam.vhdl,
# which codes Gowin WRITE_MODE 2'b00 -- output HELD on a write. If DataCacheFM
# reads a tag or a data word in the cycle after writing it on the same port,
# those two behave differently, and the difference is invisible to every
# simulation run so far. "Clean in sim, silent on the board" is exactly the
# signature that mismatch would produce.
#
# Three configurations, same cache (the 5.0 direct-mapped one the board
# builds), same everything else, differing only in the RAM model:
#
#   cyclone : BlockRam_sim.vhdl         same-port RDW = NEW data
#   gowin   : BlockRam_gowin_sim.vhdl   same-port RDW = HELD      <- the board
#   bypass  : cyclone model, cache bypassed                       <- the control
#
# The cached legs use the FIXED cache (src/DataCacheFM_dm_fixed.vhdl at the sim
# RAM_TOP boundary); with the stock cache the store-absorb bug would mask
# whatever this is trying to measure.
#
# The control matters: it is the configuration that provably runs on hardware,
# so if all three agree the experiment says the RAM mode is not the fault,
# rather than saying nothing.
#
# The measure is the CPU-side stream from ab_cpu_stream.sh -- architectural
# events, not cycles -- so the three are directly comparable.
#
#   ./rdw_experiment.sh [--stop-time=40ms]
# ===========================================================================
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
SRC=$OCB/src
S=$OCB/sim
STOP=${1:---stop-time=40ms}
[ -f xd0.dec ] || ln -sf $S/xd0.dec xd0.dec

# The FIXED cache (sim boundary), not the stock one: the question worth asking
# now is whether the fix depends on same-port read-during-write returning NEW
# data, because src/BlockRam.vhdl codes the opposite (Gowin WRITE_MODE 2'b00,
# output held) and no simulation has ever exercised that.
(cd .. && python3 src/mk_datacache_dm.py 2 sim/DataCacheFM_dm_fixed_sim.vhdl)
python3 strip_trace.py
sed 's/constant trace : boolean := true;/constant trace : boolean := false;/' \
    $CPU/KronosTypes.vhdl > KronosTypes_notrace.vhdl

inject_tap() {                    # $1 = base, $2 = out, $3 = stream file
python3 - "$1" "$2" "$3" <<'PY'
import sys
base, out, stream = sys.argv[1], sys.argv[2], sys.argv[3]
src = open(base).read()
tap = '''
    -- ============== INJECTED BY rdw_experiment.sh -- DO NOT EDIT ===========
    ab_tap : process (clock)
        file tf : text open write_mode is "%s";
        variable l : line;
        variable rd_pend : boolean := false;
    begin
        if clock'event and clock = '1' then
            if stall = '0' then
                if rd_pend then
                    write(l, string'("D "));
                    if rd0_state = CACHE then write_hex(l, do0_data);
                    else                      write_hex(l, do0_rg_data); end if;
                    writeline(tf, l);
                end if;
                rd_pend := a0_read = '1';
                if a0_read = '1' then
                    write(l, string'("R "));
                    write_hex(l, a0_bus);
                    writeline(tf, l);
                end if;
                if a0_write = '1' then
                    write(l, string'("W "));
                    write_hex(l, a0_bus);
                    write(l, string'(" "));
                    write_hex(l, d0_in);
                    writeline(tf, l);
                end if;
            end if;
        end if;
    end process;

end architecture Variant1;''' % stream
assert src.count('end architecture Variant1;') == 1
open(out, 'w').write(src.replace('end architecture Variant1;', tap))
PY
}

inject_tap DataCacheFM_dm_fixed_sim.vhdl  DataCacheFM_rdw_cached.vhdl rdw_stream_CFG.txt
inject_tap ../src/DataCacheFM_bypass.vhdl DataCacheFM_rdw_bypass.vhdl rdw_stream_bypass.txt

run_cfg() {                       # $1 = tag, $2 = ram model, $3 = cache file
    local wdir=work_rdw_$1
    rm -rf $wdir && mkdir $wdir
    local W="--workdir=$wdir"
    local STD="--std=93 -fsynopsys -fexplicit -frelaxed"
    # The stream filename is baked into the cache file, so give each
    # configuration its own copy rather than letting two runs collide.
    sed "s/rdw_stream_CFG.txt/rdw_stream_$1.txt/" $3 > cache_rdw_$1.vhdl
    ghdl -a $STD $W $2 $SRC/DistrRam.vhdl
    ghdl -a --std=93 -fsynopsys -frelaxed $W $CPU/uCmdBits.vhdl KronosTypes_notrace.vhdl $SRC/Microcode.vhdl
    ghdl -a $STD $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                    cache_rdw_$1.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
    ghdl -a $STD $W psram_cfg.vhdl rPLL_sim.vhdl ../src/BlockRamDC.vhdl \
                    psram_model.vhdl ../src/psram_controller.vhdl
    ghdl -a $STD $W $S/sd_reader_turbo.vhdl $SRC/sd_disk_controller.vhdl \
                    $SRC/dl11_console.vhdl $S/sd_model_xd0.vhdl \
                    ../src/TangNano9K.vhdl tb_kronos9k.vhdl
    (ghdl -r $STD $W tb_kronos9k $STOP 2>&1 \
        | grep -a --line-buffered -E "CONSOLE|txd_edges|failure|error" > rdw_$1.log) &
}

run_cfg cyclone $S/BlockRam_sim.vhdl       DataCacheFM_rdw_cached.vhdl
run_cfg gowin   BlockRam_gowin_sim.vhdl    DataCacheFM_rdw_cached.vhdl
run_cfg bypass  $S/BlockRam_sim.vhdl       DataCacheFM_rdw_bypass.vhdl
wait

python3 - <<'PY'
import os
def load(p):
    if not os.path.exists(p): return []
    t = open(p, errors='replace').read()
    return t.splitlines()[:-1] if not t.endswith('\n') else t.splitlines()
cyc, gow, byp = (load('rdw_stream_%s.txt' % t) for t in ('cyclone', 'gowin', 'bypass'))
print('======================= RDW EXPERIMENT =======================')
print('bypass  (control, known good on hardware): %8d events' % len(byp))
print('cyclone (cache, same-port RDW = NEW)     : %8d events' % len(cyc))
print('gowin   (cache, same-port RDW = HELD)    : %8d events' % len(gow))
def first_diff(a, b, na, nb):
    n = min(len(a), len(b))
    d = next((i for i in range(n) if a[i] != b[i]), None)
    if d is None:
        print('\n%s vs %s: identical over %d common events' % (na, nb, n))
        return
    print('\n%s vs %s: FIRST DIVERGENCE at event %d' % (na, nb, d + 1))
    for i in range(max(0, d - 6), min(n, d + 3)):
        print('   %8d  %-9s %-26s %-9s %s%s'
              % (i + 1, na + ':', a[i], nb + ':', b[i],
                 '   <-- HERE' if i == d else ''))
first_diff(byp, cyc, 'bypass', 'cyclone')
first_diff(byp, gow, 'bypass', 'gowin')
first_diff(cyc, gow, 'cyclone', 'gowin')
PY
for t in cyclone gowin bypass; do
    echo "-- $t console --"; grep -a "CONSOLE" rdw_$t.log | tail -3 || true
done
