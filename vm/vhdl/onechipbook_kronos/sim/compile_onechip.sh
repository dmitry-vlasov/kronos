#!/bin/bash
# Build + run the OneChipBook core-port bring-up sim.
# Uses the *_sim.vhdl CPU variants (the real cpu/ files don't compile under GHDL
# due to trace write() overloads) + the inferred Altera memory from ../src +
# the shared microcode from ../../5.0/cpu. Quartus uses the real cpu/ files; this
# sim proves the SAME logic boots.
set -e
cd "$(dirname "$0")"
SIM=../../tang_nano_kronos/sim          # proven *_sim CPU variants live here
CPU=../../5.0/cpu                        # shared vendor-neutral core (microcode etc.)
SRC=../src

rm -rf work && mkdir work
W="--workdir=work"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
STD0="--std=93 -fsynopsys -frelaxed"

echo "-- memory: DistrRam from src (portable); BlockRam behavioural for sim --"
echo "   (synthesis uses the altsyncram BlockRam in ../src; GHDL can't elaborate it)"
ghdl -a $STD  $W BlockRam_sim.vhdl $SRC/DistrRam.vhdl

echo "-- core (microcode/types real; logic via *_sim) --"
ghdl -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $CPU/Microcode.vhdl
ghdl -a $STD  $W $CPU/ALU.vhdl
ghdl -a $STD  $W $SIM/Decode_sim.vhdl $SIM/InstructionCache_sim.vhdl \
                $SIM/DataCacheFM_sim.vhdl $SIM/DataStorage_sim.vhdl $SIM/Kronos_sim.vhdl

echo "-- boot image + top + testbench --"
ghdl -a $STD  $W $SRC/BootImage.vhdl $SRC/OneChipKronos.vhdl tb_onechip.vhdl
ghdl -e $STD  $W tb_onechip
echo "-- run --"
ghdl -r $STD  $W tb_onechip --stop-time=12ms 2>&1 | grep -E "PASS|FAIL|ran the booter|IDLE" | head
