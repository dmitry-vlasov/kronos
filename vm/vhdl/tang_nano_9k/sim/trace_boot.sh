#!/bin/bash
# ===========================================================================
# Capture the MEMORY-SIDE Wishbone stream of a real Excelsior OS boot, so the
# burst-buffer hit rate can be measured against real traffic instead of against
# an access pattern I invented.
# ===========================================================================
#
# This is the phase-2 gate. doc/DESIGN.md section 2.4 concludes that the burst
# buffer is load-bearing: a miss costs 592 ns (level with the OneChipBook's
# SDRAM) and a hit 74 ns, so the hit rate on REAL traffic is what decides
# whether this port is worth building. A synthetic benchmark would only measure
# my own assumptions.
#
# Two deliberate choices about faithfulness:
#
#   * The 5.0 DIRECT-MAPPED cache is substituted for the OneChipBook's 2-way
#     one, because section 4b forces the 9K onto direct-mapped -- the 2-way
#     version costs 9,414 logic units on Gowin against 636. Tracing the 2-way
#     cache would measure a machine we cannot build.
#   * address_size stays 23 rather than the 9K's 21. The OS uses under 2 MB, so
#     every address is identical either way; only the unused high bits differ,
#     and they cannot affect which burst an address falls in.
#
# The tap is sdc_adr/sdc_we at sdc_ack -- the arbitrated CPU + disk-DMA stream
# feeding the memory controller, which is exactly what psram_controller sees.
# DMA traffic is included because the real machine has it.
#
# Runs to "Loaded OK" with TURBO=1 (~40 min). Output: psram_trace.txt,
# one "<word-address> <we>" line per completed memory access.
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
SRC=$OCB/src
S=$OCB/sim
STOP=${1:---stop-time=500ms}

# Mechanical copy + injection, regenerated every run so it cannot drift from
# the original -- the same pattern as src/KronosALU.vhdl.
python3 - <<'PY'
src = open('../../onechipbook_kronos/src/OneChipBook.vhdl').read()
mon = '''
    -- ==================== INJECTED BY trace_boot.sh -- DO NOT EDIT ==========
    -- Logs the arbitrated memory-side Wishbone stream. Regenerated from
    -- onechipbook_kronos/src/OneChipBook.vhdl on every trace run.
    trace_mem : process (clk)
        file     tf : text open write_mode is "psram_trace.txt";
        variable l  : line;
    begin
        if rising_edge(clk) then
            if sdc_ack = '1' then
                write(l, conv_integer(unsigned(sdc_adr)));
                write(l, string'(" "));
                if sdc_we = '1' then write(l, string'("W"));
                else                 write(l, string'("R")); end if;
                writeline(tf, l);
            end if;
        end if;
    end process;

end architecture Behaviour;'''
src = src.replace('use ieee.std_logic_unsigned.all;',
                  'use ieee.std_logic_unsigned.all;\nuse std.textio.all;', 1)
src = src[:src.rindex('end architecture Behaviour;')] + mon + '\n'
open('OneChipBook_trace.vhdl','w').write(src)
print('  injected trace monitor')
PY

# The 5.0 cache still carries the debug trace process that GHDL cannot compile
# (a std_logic_textio write() overload ambiguity). The OneChipBook copy had it
# deleted for exactly this reason -- see the note in its DataCacheFM.vhdl. Strip
# it here mechanically rather than forking the file.
python3 - <<'PY2'
src = open('../../5.0/cpu/DataCacheFM.vhdl').read().split('\n')
a = next(i for i,l in enumerate(src) if 'print_trace : process' in l)
b = next(i for i,l in enumerate(src) if 'end process print_trace;' in l)
out = src[:a] + ['    -- print_trace removed by trace_boot.sh: GHDL cannot resolve its',
                 '    -- std_logic_textio write() overloads. Dead code anyway (trace = false).'] + src[b+1:]
open('DataCacheFM_dm_trace.vhdl','w').write('\n'.join(out))
print('  stripped print_trace from the 5.0 direct-mapped cache')
PY2

[ -f $S/xd0.dec ] || (cd $S && python3 gen_xd0_dec.py)
ln -sf $S/xd0.dec xd0.dec

rm -rf work_trace && mkdir work_trace
W="--workdir=work_trace"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
STD0="--std=93 -fsynopsys -frelaxed"

ghdl -a $STD  $W $S/BlockRam_sim.vhdl $SRC/DistrRam.vhdl
ghdl -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $SRC/Microcode.vhdl
# THE substitution: 5.0 direct-mapped cache, not the OneChipBook 2-way one
ghdl -a $STD  $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                 DataCacheFM_dm_trace.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
ghdl -a $STD  $W $S/sd_reader_turbo.vhdl $SRC/sd_disk_controller.vhdl \
                 $SRC/dl11_console.vhdl $S/sd_model_xd0.vhdl \
                 $SRC/sdram_controller.vhdl $S/sdram_model.vhdl \
                 $SRC/font_rom.vhdl $SRC/vga_console.vhdl $SRC/ps2_keyboard.vhdl \
                 $SRC/console_selftest.vhdl $SRC/perf_report.vhdl \
                 $SRC/video_pll.vhdl $SRC/suspend_ctrl.vhdl \
                 OneChipBook_trace.vhdl $S/tb_onechip.vhdl

echo "-- boot run $STOP (this is the slow part) --"
ghdl -r $STD $W tb_onechip $STOP 2>&1 \
    | grep -aE "HB |MMCON|CONSOLE|Loaded|failure" | head -400
echo "-- trace lines: $(wc -l < psram_trace.txt) --"
