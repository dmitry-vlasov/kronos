#!/bin/bash
# Boot the Tang Nano 9K design in GHDL against the behavioural PSRAM model.
#
# BYPASS=1 selects the TRUE cache bypass -- the configuration that actually
# boots on hardware ("7936KB memory"). That gives simulation a KNOWN-GOOD
# reference to diff the cached build against, which is the only way to find
# where the cache diverges. A silent simulation tells you nothing if you have
# never seen a working one; this investigation lost hours to exactly that.
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
SRC=$OCB/src
S=$OCB/sim
STOP=${1:---stop-time=600ms}
[ -f xd0.dec ] || ln -sf $S/xd0.dec xd0.dec

if [ -n "${BYPASS:-}" ]; then
    echo "-- cache: TRUE BYPASS (the configuration that boots on hardware) --"
    cp ../src/DataCacheFM_bypass.vhdl DataCacheFM_dm.vhdl
else
    echo "-- cache: 5.0 direct-mapped (the configuration that does NOT boot) --"
    python3 strip_trace.py
fi

rm -rf work_boot && mkdir work_boot
W="--workdir=work_boot"; STD="--std=93 -fsynopsys -fexplicit -frelaxed"
ghdl -a $STD $W $S/BlockRam_sim.vhdl $SRC/DistrRam.vhdl
ghdl -a --std=93 -fsynopsys -frelaxed $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $SRC/Microcode.vhdl
ghdl -a $STD $W $CPU/ALU.vhdl $S/Decode_sim.vhdl $S/InstructionCache_sim.vhdl \
                DataCacheFM_dm.vhdl $S/DataStorage_ocb_sim.vhdl $S/Kronos_sim.vhdl
ghdl -a $STD $W psram_cfg.vhdl rPLL_sim.vhdl ../src/BlockRamDC.vhdl \
                psram_model.vhdl ../src/psram_controller.vhdl
ghdl -a $STD $W $S/sd_reader_turbo.vhdl $SRC/sd_disk_controller.vhdl \
                $SRC/dl11_console.vhdl $S/sd_model_xd0.vhdl \
                ../src/TangNano9K.vhdl tb_kronos9k.vhdl
echo "-- run $STOP --"
ghdl -r $STD $W tb_kronos9k $STOP 2>&1 | grep -aE "CONSOLE|txd_edges|failure|error" | tail -60
