#!/bin/bash
# GHDL: the card's FM synthesizer (gpu_fm, GPU.md 8 music) against its spec
# fm_model.py: a random stimulus (every register, both banks, key-on/off,
# retriggers inside a sample, writes to the engine's own words that must not
# land, writes while it runs, the clear), every sample compared.
#   ./run_fm_sim.sh [SAMPLES [SEED]]
set -e
cd "$(dirname "$0")"
GHDL=${GHDL:-ghdl-llvm}; W=work/fm; STD="--std=08 -fsynopsys -frelaxed -O2"
N=${1:-30000}; SEED=${2:-1}
mkdir -p $W
python3 fm_model.py gen $W/fm_stim.txt $N $SEED
$GHDL -a $STD --workdir=$W gpu_fm.vhdl tb_fm.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_fm tb_fm
(cd $W && ./tb_fm --ieee-asserts=disable-at-0 2>&1 | grep -E "samples|error|bound|range|FAIL" | sed -E 's/.*\(report note\): //')
python3 fm_model.py check $W/fm_stim.txt $W/fm_out.txt
# the timed write queue (FMQ/FMQS)
python3 fm_model.py qgen $W/fmq_stim.txt $SEED
$GHDL -a $STD --workdir=$W tb_fmq.vhdl
$GHDL -e $STD --workdir=$W -o $W/tb_fmq tb_fmq
(cd $W && ./tb_fmq --ieee-asserts=disable-at-0 2>&1 | grep -E "error|bound|range|FAIL")  || true
python3 fm_model.py qcheck $W/fmq_stim.txt $W/fmq_out.txt $W/fmq_cnt.txt
