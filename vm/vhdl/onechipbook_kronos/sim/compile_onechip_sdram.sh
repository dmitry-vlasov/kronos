#!/bin/bash
# Build + run the integrated M2 sim: OneChipKronosSDRAM (CPU + SDRAM controller +
# boot-copy) against the behavioural SDRAM model -> the CPU boots from SDRAM.
# Uses the *_sim CPU variants (GHDL can't build the real cpu/ trace writes) +
# the inferred BlockRam + the SDRAM controller/model. USE_PLL=false clocks the
# DUT directly (GHDL can't elaborate the altpll).
set -e
cd "$(dirname "$0")"
SIM=../../tang_nano_kronos/sim
CPU=../../5.0/cpu
SRC=../src
rm -rf work_sdcpu && mkdir work_sdcpu
W="--workdir=work_sdcpu"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
STD0="--std=93 -fsynopsys -frelaxed"

echo "-- inferred memory --"
ghdl -a $STD  $W BlockRam_sim.vhdl $SRC/DistrRam.vhdl
echo "-- CPU core (microcode real; logic via *_sim) --"
ghdl -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $CPU/Microcode.vhdl
ghdl -a $STD  $W $CPU/ALU.vhdl $SIM/Decode_sim.vhdl $SIM/InstructionCache_sim.vhdl \
                $SIM/DataCacheFM_sim.vhdl $SIM/DataStorage_sim.vhdl $SIM/Kronos_sim.vhdl
echo "-- boot image + SDRAM + top + tb --"
ghdl -a $STD  $W $SRC/BootImage.vhdl $SRC/sdram_controller.vhdl sdram_model.vhdl \
                $SRC/OneChipKronosSDRAM.vhdl tb_onechip_sdram.vhdl
ghdl -e $STD  $W tb_onechip_sdram
echo "-- run --"
ghdl -r $STD  $W tb_onechip_sdram --stop-time=6ms 2>&1 | grep -E "PASS|FAIL|SDRAM|IDLE" | head
