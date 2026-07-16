#!/bin/bash
# Build + run the M3a sim: OneChipBookM3 (CPU + SDRAM + sd_boot_loader) boots
# from the modelled SD card (sd_model_boot serving boot.dec) into the SDRAM
# model. Same *_sim CPU substitution story as compile_onechip_sdram.sh.
set -e
cd "$(dirname "$0")"
SIM=../../tang_nano_kronos/sim
TSRC=../../tang_nano_kronos/src
CPU=../../5.0/cpu
SRC=../src
rm -rf work_m3 && mkdir work_m3
W="--workdir=work_m3"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
STD0="--std=93 -fsynopsys -frelaxed"

echo "-- inferred memory --"
ghdl -a $STD  $W BlockRam_sim.vhdl $SRC/DistrRam.vhdl
echo "-- CPU core (microcode real; logic via *_sim) --"
ghdl -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $CPU/Microcode.vhdl
ghdl -a $STD  $W $CPU/ALU.vhdl $SIM/Decode_sim.vhdl $SIM/InstructionCache_sim.vhdl \
                $SIM/DataCacheFM_sim.vhdl $SIM/DataStorage_sim.vhdl $SIM/Kronos_sim.vhdl
echo "-- SD reader/loader + SDRAM + top + tb --"
ghdl -a $STD  $W $TSRC/sd_reader.vhdl $TSRC/sd_boot_loader.vhdl $SIM/sd_model_boot.vhdl \
                $SRC/sdram_controller.vhdl sdram_model.vhdl \
                $SRC/OneChipBookM3.vhdl tb_onechip_m3.vhdl
ghdl -e $STD  $W tb_onechip_m3
echo "-- run --"
ghdl -r $STD  $W tb_onechip_m3 --stop-time=30ms 2>&1 | grep -E "PASS|FAIL|loaded|assert" | head
