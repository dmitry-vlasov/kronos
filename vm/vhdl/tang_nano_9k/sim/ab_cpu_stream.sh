#!/bin/bash
# ===========================================================================
# A/B the 5.0 direct-mapped cache against the TRUE bypass on the CPU-SIDE
# stream -- the divergence hunt for the silent-console failure.
#
# The console is a hopeless oracle here: the booter's first line appears only
# after it has sized 7.75 MB of memory (hundreds of ms of simulated time), so
# "silent after 1200 ms" is what a HEALTHY run looks like too. Instead, tap the
# cache's CPU side (port 0 of DataCacheFM): one line per pipeline advance --
#
#     R <addr>          data read issued
#     D <value>         value the CPU actually consumed for that read
#     W <addr> <value>  data write issued
#
# This stream is architecturally determined: it depends only on the program and
# the data values the CPU sees, NOT on how long each access takes. So the cached
# and bypassed machines must produce IDENTICAL streams until the cache returns a
# wrong value -- and the first differing line IS the failure, with no capture
# windows, LEDs, or UART decoding in the loop.
#
# The tap lives inside the cache because that is the only place the CPU-side
# handshake is visible: the top-level Wishbone is the cache's MEMORY side, where
# the two configurations legitimately differ (that being the point of a cache).
# Port 1 (instruction fetch) is deliberately not logged: a corrupted fetch still
# shows up here as diverging data traffic, and the port-0 log stays small enough
# to diff.
#
# Legitimate divergence exists too: the 20 ms tick interrupt fires by wall clock,
# so the two machines take it at different instructions -- IF the boot code has
# interrupts enabled. Any divergence before the first tick is real.
#
# The two runs are CONCURRENT (each writes its own stream file), because the
# interesting horizon is hundreds of ms of simulated time and serialising them
# doubles an already long wait.
#
#   ./ab_cpu_stream.sh                     # build + run both, 60 ms, then diff
#   ./ab_cpu_stream.sh --stop-time=400ms
#   ./ab_cpu_stream.sh --diff              # diff whatever streams exist NOW
#                                          # (safe while the runs are going)
# ===========================================================================
set -e
cd "$(dirname "$0")"

diff_streams() {
python3 - <<'PY'
import os
def load(p):
    if not os.path.exists(p): return None
    # Drop a trailing partial line: these files may be read while GHDL is still
    # writing them, and half a line would show up as a false divergence.
    t = open(p, errors='replace').read()
    return t.splitlines()[:-1] if not t.endswith('\n') else t.splitlines()
a, b = load('cpu_stream_bypass.txt'), load('cpu_stream_cached.txt')
print('=========================== VERDICT ===========================')
if a is None or b is None:
    print('missing stream file(s) -- runs have not produced output yet'); raise SystemExit
n = min(len(a), len(b))
div = next((i for i in range(n) if a[i] != b[i]), None)
print('bypass: %d lines, cached: %d lines, compared: %d' % (len(a), len(b), n))
if div is None:
    print('NO DIVERGENCE in the common prefix.')
    print('Over %d architectural events the cached machine consumed exactly' % n)
    print('the same values as the bypassed one -- the cache is functionally')
    print('TRANSPARENT this far. If hardware still fails cached, that points')
    print('at Gowin synthesis of the cache RAMs (the OneChipBook M4K')
    print('read-during-write lesson), not at the cache logic.')
else:
    print('FIRST DIVERGENCE at line %d:' % (div + 1))
    for i in range(max(0, div - 10), min(n, div + 5)):
        mark = '  <-- HERE' if i == div else ''
        print('  %8d  bypass: %-26s cached: %-26s%s'
              % (i + 1, a[i], b[i], mark))
PY
}

if [ "${1:-}" = "--diff" ]; then diff_streams; exit 0; fi

OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
SRC=$OCB/src
S=$OCB/sim
STOP=${1:---stop-time=60ms}
[ -f xd0.dec ] || ln -sf $S/xd0.dec xd0.dec

# --- generate the two cache variants, each with the tap appended ------------
python3 strip_trace.py            # -> DataCacheFM_dm.vhdl (cached, GHDL-clean)

inject_tap() {                    # $1 = base file, $2 = output, $3 = stream file
python3 - "$1" "$2" "$3" <<'PY'
import sys
base, out, stream = sys.argv[1], sys.argv[2], sys.argv[3]
src = open(base).read()
tap = '''
    -- ================= INJECTED BY ab_cpu_stream.sh -- DO NOT EDIT =========
    -- CPU-side port-0 stream. Logs only when stall='0', i.e. once per pipeline
    -- advance: a0_read/a0_write are held stable while stalled, so gating on
    -- stall makes each line one architectural event rather than one cycle. The
    -- value a read returns is consumed at the NEXT advance, hence rd_pend.
    ab_tap : process (clock)
        file tf : text open write_mode is "%s";
        variable l : line;
        variable rd_pend : boolean := false;
    begin
        if clock'event and clock = '1' then
            if stall = '0' then
                -- write_hex, not hwrite: this is the project's own formatter
                -- (Kronos_Types), and it is used here precisely because the
                -- stock std_logic_textio overloads are what made the original
                -- print_trace uncompilable under GHDL.
                --
                -- d0_out is an out port and cannot be read back in VHDL-93, so
                -- recompute it from the signals that drive it -- the same
                -- expression as the d0_out assignment above.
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
src = src.replace('end architecture Variant1;', tap)
open(out, 'w').write(src)
print('  tap injected: %s -> %s (stream %s)' % (base, out, stream))
PY
}

# CACHE=fixed puts src/DataCacheFM_dm_fixed.vhdl in the cached leg instead of
# the stock 5.0 cache -- i.e. A/Bs the FIX against the bypass reference rather
# than the bug. The bypass leg is unchanged either way, which is what makes the
# comparison meaningful: it is the configuration that provably runs on hardware.
if [ "${CACHE:-stock}" = "split" ]; then
    # The SPLIT instruction/data cache (src/mk_datacache_split.py), with
    # coherence by write-through on a snoop hit. Generated at the sim RAM_TOP
    # boundary like the others.
    echo "-- cached leg: SPLIT I/D cache --"
    (cd .. && python3 src/mk_datacache_split.py 2 sim/DataCacheFM_split_sim.vhdl)
    CACHED_SRC=DataCacheFM_split_sim.vhdl
elif [ "${CACHE:-stock}" = "fixed" ]; then
    echo "-- cached leg: src/DataCacheFM_dm_fixed.vhdl (deferred store absorb) --"
    # Regenerated at the SIM boundary (RAM_TOP_BLK = 2), because the cache's
    # non-cacheable region must match the top level's RAM_TOP -- and the
    # testbench shrinks RAM_TOP so that memory sizing finishes in minutes.
    # Mismatch them and the memory-sizing probe is cached again, which is the
    # `1024KB memory` failure this gate exists to prevent.
    (cd .. && python3 src/mk_datacache_dm.py 2 sim/DataCacheFM_dm_fixed_sim.vhdl)
    CACHED_SRC=DataCacheFM_dm_fixed_sim.vhdl
else
    echo "-- cached leg: stock 5.0 direct-mapped cache --"
    CACHED_SRC=DataCacheFM_dm.vhdl
fi
inject_tap $CACHED_SRC                    DataCacheFM_ab_cached.vhdl cpu_stream_cached.txt
inject_tap ../src/DataCacheFM_bypass.vhdl DataCacheFM_ab_bypass.vhdl cpu_stream_bypass.txt

# 5.0/cpu/KronosTypes.vhdl ships `trace := true`, which arms the print_trace
# processes in InstructionCache, DataStorage and Kronos. Those cost more than
# the simulation itself: they produced 17 MB of formatted hex in three minutes
# and are the reason these runs never got far enough in simulated time to reach
# the console. Every previous run threw that output away through a grep, having
# already paid for it. Flip the constant in a generated copy instead -- the
# processes are `if trace and ...`, so with it false they cost nothing.
sed 's/constant trace : boolean := true;/constant trace : boolean := false;/' \
    $CPU/KronosTypes.vhdl > KronosTypes_notrace.vhdl
grep -q "trace : boolean := false" KronosTypes_notrace.vhdl \
    || { echo "FAILED to disable trace -- constant renamed?"; exit 1; }

build_one() {                     # $1 = cache file, $2 = tag
    local wdir=work_ab_$2
    rm -rf $wdir && mkdir $wdir
    local W="--workdir=$wdir"
    local STD="--std=93 -fsynopsys -fexplicit -frelaxed"
    ghdl -a $STD $W $S/BlockRam_sim.vhdl $SRC/DistrRam.vhdl
    ghdl -a --std=93 -fsynopsys -frelaxed $W $CPU/uCmdBits.vhdl KronosTypes_notrace.vhdl $SRC/Microcode.vhdl
    ghdl -a $STD $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                    $1 $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
    ghdl -a $STD $W psram_cfg.vhdl rPLL_sim.vhdl ../src/BlockRamDC.vhdl \
                    psram_model.vhdl ../src/psram_controller.vhdl
    ghdl -a $STD $W $S/sd_reader_turbo.vhdl $SRC/sd_disk_controller.vhdl \
                    $SRC/dl11_console.vhdl $S/sd_model_xd0.vhdl \
                    ../src/TangNano9K.vhdl tb_kronos9k.vhdl
}

build_one DataCacheFM_ab_bypass.vhdl bypass
build_one DataCacheFM_ab_cached.vhdl cached

STD="--std=93 -fsynopsys -fexplicit -frelaxed"
echo "-- running BOTH configurations concurrently, $STOP --"
(ghdl -r $STD --workdir=work_ab_bypass tb_kronos9k $STOP 2>&1 \
    | grep -a --line-buffered -E "CONSOLE|txd_edges|failure|error" > ab_bypass.log) &
pid_b=$!
(ghdl -r $STD --workdir=work_ab_cached tb_kronos9k $STOP 2>&1 \
    | grep -a --line-buffered -E "CONSOLE|txd_edges|failure|error" > ab_cached.log) &
pid_c=$!
wait $pid_b $pid_c || true

echo "-- bypass console --"; grep -a "CONSOLE" ab_bypass.log | tail -6 || true
echo "-- cached console --"; grep -a "CONSOLE" ab_cached.log | tail -6 || true
diff_streams
