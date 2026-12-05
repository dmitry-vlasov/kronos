#!/bin/bash
# Boot the Tang Nano 20K design in GHDL: real microcode, the real boot volume
# from the SD model, the strict SDRAM model. Usage:
#   sim/run_boot_sim.sh [--stop-time=400ms]      BLK=2 (512 KB) by default
# BLK sets RAM_TOP_BLK and regenerates the split cache with the SAME boundary
# (the non-cacheable gate must match the top level, or memory_top() reads its
# own probe back from the cache). TURBO=0 uses the real sd_reader (slow).
# HOST=1 puts a live bus master on the slot (tb_kronos20k WITH_HOST).
# ICACHE_OFF=1 builds the fetch-uncached cache (own work dir and sim cache file).
# PART=1 boots a PARTITIONED image (onechipbook/sim/gen_part_sim.py:
# xd0 at sector 64, MBR P1 and P2 both pointing at it), so the booter's read
# of SYSTEM.BOOT from unit 1 succeeds and the run can reach "Loaded OK" --
# with the plain xd0.dec it ends, as designed, in "illegal SYSTEM.BOOT file"
# (unit 1 is not in that image). PART needs the turbo reader.
# GHDL=ghdl-llvm picks the backend (default ghdl = mcode, which grows ~18 MB/s
# on this design, as does the OneChipBook boot sim -- watch the memory).
# FULLIMG=1: the PART layout plus the real xd1 behind the MBR (the kernel mounts
# root and loads drivers) -- THE oracle. The flash config:
#   FULLIMG=1 CLK=58 TAKE=1 BURST=1 DLINE=1 WBUF=1 GOWINRAM=1 GHDL=ghdl-llvm \
#   sim/run_boot_sim.sh --stop-time=320ms      (expect HALT(85h) at ~301 ms)
# CLK=30/46/50/54/58 (default 51), FETCH/FUSE/TAKE/BURST/NOBYP/DLINE/WBUF/IWAYS
# as build.sh, GOWINRAM=1 (Gowin BSRAM read-during-write), HR=1 (hang report),
# TRI=<tag> with TRI_FROM/TRI_TO (ms: the instruction tracer), DSK_AT=<ms>.
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook
CPU=../../../vm/vhdl/5.0/cpu
SRC=$OCB/src
S=$OCB/sim
STOP=${1:---stop-time=400ms}
BLK=${BLK:-2}
[ -f $S/xd0.dec ] || (cd $S && python3 gen_xd0_dec.py)
[ -e xd0.dec ] || ln -sf $S/xd0.dec xd0.dec   # (-e: a link left dangling by a move is replaced)
# the data side's ways, as build.sh builds them (DWAYS=1: direct-mapped)
export DWAYS=${DWAYS:-2}
[ "$DWAYS" = 2 ] && export FASTST=${FASTST:-1}
export NOTLB=${NOTLB:-1}
[ "$DWAYS" = 2 ] && [ "${FASTST:-0}" = 1 ] && export BYTEST=${BYTEST:-1}   # the byte store (as build.sh)
[ "${BYTEST:-0}" = 1 ] && export DCLEAN=${DCLEAN:-1}                          # the clean walk (as build.sh)
# FETCH=1: the prefetching byte fetcher (src/Fetch.vhdl + the PREFETCH=1 cache,
# direction 8 phase 2 step 1) -- as build.sh FETCH=1. FUSE=1 (step 2) adds the
# imm8 fuse and implies FETCH=1, as build.sh FUSE=1. TAKE=1 (step 3) adds the
# branch commits + target hints and implies FUSE=1, as build.sh TAKE=1.
[ "${TAKE:-0}" = 1 ] && FUSE=1
[ "${FUSE:-0}" = 1 ] && FETCH=1
# BURST=1 (the SDRAM refill path): the cache asks up to 4 words per fetch
# miss and the controller CAS-pipelines them; implies FETCH=1 (the tail
# lands in the fetch's slots). A cache-generation flag only -- the fetch
# always asks, the top's wiring is unconditional.
[ "${BURST:-0}" = 1 ] && { FETCH=1; export BURST; }
[ "${FETCH:-0}" = 1 ] && export PREFETCH=1
# NOBYP=1 (2026-12-04): the fetcher's i_ready without the landing bypass
# (Fetch.vhdl NOBYP, via the top's PREFETCH = 2) -- as build.sh NOBYP=1
PFG=1; [ "${NOBYP:-0}" = 1 ] && PFG=2 || unset NOBYP
# DLINE=1 (direction 8 cycle cuts): the 4-word data lines (src/mk_datacache_split.py)
[ "${DLINE:-0}" = 1 ] && export DLINE || unset DLINE
[ "${WBUF:-0}" = 1 ] && export WBUF || unset WBUF          # stage B: its write buffer
# write-then-rename: parallel runs regenerate the same file
CF=DataCacheFM_split_sim_$BLK${ICACHE_OFF:+_icoff}${DWAYS:+_w$DWAYS}${FASTST:+_f}${NOTLB:+_nt}${BYTEST:+_b$BYTEST}${DCLEAN:+_cl$DCLEAN}${PREFETCH:+_pf}${IWAYS:+_iw$IWAYS}${BURST:+_bu}${DLINE:+_dl}${WBUF:+_wb}.vhdl
python3 ../src/mk_datacache_split.py $BLK $CF.$$ >/dev/null
mv $CF.$$ $CF
READER=$S/sd_reader_turbo.vhdl; [ "${TURBO:-1}" = 0 ] && READER=$SRC/sd_reader.vhdl
# FULLIMG=1 (2026-12-02): the PART layout plus the REAL xd1 behind it (P2 ->
# the system volume), so the kernel can mount root and load drivers -- the
# phase where the refill-path images died on silicon while every PART run
# dead-ends by design right after "Loaded OK".
if [ -n "${FULLIMG:-}" ]; then
    [ -f xd0full.dec ] || python3 $S/gen_full_sim.py xd0full.dec
    sed -e 's/constant SECTORS : integer := 1580;/constant SECTORS : integer := 43324;/' \
        -e 's/load_img("xd0.dec")/load_img("xd0full.dec")/' $S/sd_reader_turbo.vhdl > sd_reader_turbo_full.vhdl.$$
    mv sd_reader_turbo_full.vhdl.$$ sd_reader_turbo_full.vhdl
    grep -q 'load_img("xd0full.dec")' sd_reader_turbo_full.vhdl && grep -q ':= 43324;' sd_reader_turbo_full.vhdl \
        || { echo "could not patch the turbo reader (full)"; exit 1; }
    READER=sd_reader_turbo_full.vhdl
elif [ -n "${PART:-}" ]; then
    [ -f xd0p.dec ] || python3 $S/gen_part_sim.py xd0p.dec
    sed -e 's/constant SECTORS : integer := 1580;/constant SECTORS : integer := 1644;/' \
        -e 's/load_img("xd0.dec")/load_img("xd0p.dec")/' $S/sd_reader_turbo.vhdl > sd_reader_turbo_part.vhdl.$$
    mv sd_reader_turbo_part.vhdl.$$ sd_reader_turbo_part.vhdl
    grep -q 'load_img("xd0p.dec")' sd_reader_turbo_part.vhdl && grep -q ':= 1644;' sd_reader_turbo_part.vhdl \
        || { echo "could not patch the turbo reader"; exit 1; }
    READER=sd_reader_turbo_part.vhdl
fi

G=${GHDL:-ghdl}; OPT=; [ "$G" = ghdl-llvm ] && OPT=-O2
WB=work_boot_$BLK${PART:+p}${FULLIMG:+F}${HOST:+h}${ICACHE_OFF:+_icoff}${CLK:+_c$CLK}${DWAYS:+_w$DWAYS}${FASTST:+_f}${NOTLB:+_nt}${BYTEST:+_b$BYTEST}${DCLEAN:+_cl$DCLEAN}${PREFETCH:+_pf}${FUSE:+_fu}${TAKE:+_tk}${NOBYP:+_nb}${IWAYS:+_iw$IWAYS}${BURST:+_bu}${DLINE:+_dl}${WBUF:+_wb}${GOWINRAM:+_gr}${GHDL:+_${GHDL#ghdl-}}; rm -rf $WB && mkdir $WB
W="--workdir=$WB"; STD="--std=93 -fsynopsys -fexplicit -frelaxed $OPT"
STD0="--std=93 -fsynopsys -frelaxed $OPT"
# GOWINRAM=1: the cache's block RAMs as Gowin BSRAM behaves (sim/BlockRam_gowin_sim.vhdl:
# a same-port read during a write HOLDS the output) instead of the Cyclone-faithful model
RAMSIM=$S/BlockRam_sim.vhdl; [ -n "${GOWINRAM:-}" ] && RAMSIM=BlockRam_gowin_sim.vhdl
$G -a $STD  $W $RAMSIM $SRC/DistrRam.vhdl
$G -a $STD0 $W $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl $SRC/Microcode.vhdl
# the 20K's own core (its forks of the ALU, Decode, DataStorage and Kronos, plus
# src/Fetch.vhdl), with the trace writes GHDL cannot resolve commented out as in
# $S/*_sim.vhdl; InstructionCache is the 5.0 one (via the OCB's _sim copy)
for f in Kronos DataStorage; do
    sed 's/^\([[:space:]]*\)write(ln, "/\1-- COMMENTED FOR GHDL: write(ln, "/' ../src/$f.vhdl > $WB/${f}_20k_sim.vhdl
done
sed 's/^\([[:space:]]*\)write(ln, "/\1-- COMMENTED FOR GHDL: write(ln, "/' ../src/Decode.vhdl > $WB/Decode_20k_sim.vhdl
$G -a $STD  $W ../src/KronosALU.vhdl $WB/Decode_20k_sim.vhdl $S/InstructionCache_sim.vhdl \
                 ../src/Fetch.vhdl \
                 $CF $WB/DataStorage_20k_sim.vhdl $WB/Kronos_20k_sim.vhdl
$G -a $STD  $W ../src/sdram20k.vhdl sdram20k_model.vhdl rPLL_sim.vhdl $READER $SRC/sd_disk_controller.vhdl \
                 $SRC/dl11_console.vhdl $S/sd_model_xd0.vhdl
K=../../kbus/rtl
$G -a $STD  $W $K/kbus_pkg.vhdl $K/kbus_arbiter.vhdl $K/kbus_engine.vhdl $K/kbus_sync.vhdl \
                 $K/kbus_dpram.vhdl $K/kbus_regs.vhdl $K/kbus_node.vhdl $K/kbus_alive.vhdl \
                 $K/kbus_exerciser.vhdl $K/kbus_bench_report.vhdl $K/kbus_bench_top.vhdl
GPU=../../gpu/card
$G -a $STD  $W $GPU/font_rom.vhdl $GPU/vga_console.vhdl $GPU/con_rx.vhdl $GPU/vid_console.vhdl $GPU/vid_scan.vhdl $GPU/igd_regs.vhdl $GPU/gpu_dma.vhdl $GPU/gpu_blt.vhdl $GPU/gpu_arb.vhdl $GPU/gpu_fm.vhdl $GPU/gpu_aud.vhdl
$G -a $STD  $W ../src/disk_report.vhdl ../src/hang_report.vhdl ../src/mem_bist.vhdl ../src/soft_clock.vhdl ../src/perf_ctr.vhdl ../src/TangNano20K.vhdl tb_kronos20k.vhdl
case $G in
    ghdl|ghdl-mcode) $G -e $STD $W tb_kronos20k; RUN="$G -r $STD $W tb_kronos20k" ;;
    *)               $G -e $STD $W -o $WB/tb_kronos20k tb_kronos20k; RUN="$WB/tb_kronos20k --max-stack-alloc=0"; ulimit -s unlimited ;;
esac
echo "-- run $STOP, RAM_TOP_BLK=$BLK${CLK:+, CLK=$CLK MHz} --"
# The default is the top's 51.0 MHz (since 2026-11-29 evening); CLK=50 boots
# the 50.14 MHz of that day (27 x 13 / 7), CLK=46 the
# 46.29 MHz clock (27 x 12 / 7, 2026-11-27..29), CLK=54 / 58 the 54.00 / 57.86
# MHz candidates (27 x 14 / 7, 27 x 15 / 7), CLK=30 the old 30.86 MHz
# (27 x 8 / 7; build.sh CLK_MHZ=30)
CLKG=; [ "${CLK:-}" = 30 ] && CLKG="-gCLK_HZ=30857142 -gPLL_IDIV=6 -gPLL_FBDIV=7 -gPLL_ODIV=32"
[ "${CLK:-}" = 46 ] && CLKG="-gCLK_HZ=46285714 -gPLL_IDIV=6 -gPLL_FBDIV=11 -gPLL_ODIV=16"   # 27 x 12 / 7
[ "${CLK:-}" = 50 ] && CLKG="-gCLK_HZ=50142857 -gPLL_IDIV=6 -gPLL_FBDIV=12 -gPLL_ODIV=16"   # 27 x 13 / 7
[ "${CLK:-}" = 54 ] && CLKG="-gCLK_HZ=54000000 -gPLL_IDIV=6 -gPLL_FBDIV=13 -gPLL_ODIV=16"   # 27 x 14 / 7
[ "${CLK:-}" = 58 ] && CLKG="-gCLK_HZ=57857142 -gPLL_IDIV=6 -gPLL_FBDIV=14 -gPLL_ODIV=16"   # 27 x 15 / 7
[ -n "${CLK:-}" ] && [ -z "$CLKG" ] && { echo "CLK: only 30, 46, 50, 54 and 58 are wired up (51 is the default)"; exit 2; }
# HR=1: the hang report in (Ctrl-] with DSK_AT prints its HNG line after the DSK one)
# TRI=<tag>: the instruction tracer (src/TangNano20K.vhdl TRACE_INSTR) from
# TRI_FROM to TRI_TO ms; the raw "TRI <pc> <op>" lines land in boot_tri_<tag>.txt
TRIG=; [ -n "${TRI:-}" ] && TRIG="-gTRACE_INSTR=true -gTRI_FROM_MS=${TRI_FROM:-134} -gTRI_TO_MS=${TRI_TO:-142}"
if [ -n "${TRI:-}" ]; then
    $RUN -gRAM_TOP_BLK=$BLK $CLKG ${PREFETCH:+-gPREFETCH=$PFG} ${FUSE:+-gFUSE=1} ${TAKE:+-gTAKE=1} $TRIG ${HR:+-gHANG_REPORT=true} ${HOST:+-gWITH_HOST=true} ${DSK_AT:+-gDSK_AT_MS=$DSK_AT} $STOP > boot_tri_${TRI}_raw.log 2>&1 || true
    grep -a "^TRI " boot_tri_${TRI}_raw.log > boot_tri_${TRI}.txt || true
    grep -aE "CONSOLE|HB |PROTOCOL|DEADBUS|failure|error" boot_tri_${TRI}_raw.log | head -400
    echo "-- TRI lines: $(wc -l < boot_tri_${TRI}.txt) in boot_tri_${TRI}.txt --"
else
    $RUN -gRAM_TOP_BLK=$BLK $CLKG ${PREFETCH:+-gPREFETCH=$PFG} ${FUSE:+-gFUSE=1} ${TAKE:+-gTAKE=1} ${HR:+-gHANG_REPORT=true} ${HOST:+-gWITH_HOST=true} ${DSK_AT:+-gDSK_AT_MS=$DSK_AT} $STOP 2>&1 \
    | grep --line-buffered -aE "CONSOLE|HB |PROTOCOL|DEADBUS|failure|error" | stdbuf -oL head -400
fi
