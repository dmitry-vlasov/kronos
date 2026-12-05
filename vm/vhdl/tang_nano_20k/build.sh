#!/bin/bash
# THE Tang Nano 20K Kronos build.
#
#   ./build.sh            # synthesise + place & route -> impl/pnr/kronos20k.fs
#   ./build.sh --sram     # ...then load it to SRAM (lost on power-off)
#   ./build.sh --flash    # ...then write it to the flash (boots with the host)
#
# THE FLASH IMAGE is NOT the default build. The plain build is the top's
# defaults (51.0 MHz, the lockstep fetcher, word-line data cache). Reproduce
# the flash with
#   CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1 ./build.sh
# (Gowin V1.9.9.03; builds are deterministic; expect 'Fmax 60.42'), then
#   openFPGALoader -b tangnano20k -f --verify impl/pnr/kronos20k.fs
# with the console port closed. --flash stays refused for FETCH/DLINE/WBUF
# on purpose, so the flash is only ever written by hand.
#
# The module is slot-powered on the OneChipBook's carrier and comes up before
# the host, so only a bitstream whose every bus output is gated by kbus_alive
# may go into its flash (ROADMAP direction 4, rule for every card bitstream).
# THE FLASH SINCE 2026-12-04 evening holds the 57.86 MHz core with FOUR-WORD
# DATA LINES AND THE WRITE BUFFER (doc/PIPELINE.md §7-§8, §14-§15; CLK_MHZ=58
# TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1, 7f5f42f's tree: reported 60.42,
# real Fmax between 58.5 (passes) and 59.4 (fails), measured by PLL-only
# rebuilds; the 13-run soak 13 x 50/50,
# DOOM 24.55 fps headless / 18.84 with the GPU + music (+7.0 / +7.7 %), dry
# 51.4K; cold start: login, dry 51.0-51.5K, demo1 -fsum 100 50/50 (7221
# realtics), -gpu 50/50 (9313), host kbusd 0 given up; md5 4934e04f...,
# ~/dev/kronos-backups/2026-12-04-d4f-soak/, written by hand with -f --verify:
# the guards below still refuse --flash for DLINE/WBUF).
# Before it, the same day: the 57.86 MHz core WITH THE FM SYNTHESIZER
# (DOOM's music, vm/vhdl/gpu/card/gpu_fm.vhdl; CLK_MHZ=58 TAKE=1 BURST=1
# OC_PER=15.8: reported 61.35, 0.5 under the margin rule, accepted on silicon --
# the 13-run soak 13 x 50/50 with music, 7922-7974 realtics; cold start: heard,
# and demo1 -fsum 100 after it 50/50 (7945 realtics);
# md5 8e88b189...,
# ~/dev/kronos-backups/2026-12-04-fm/, written by hand with -f --verify).
# 2026-12-03 13:39 .. 12-04 it held direction 8's pipelined core at 57.86 MHz
# (CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.1: reported 61.82, the 13-run soak clean,
# md5 1f9c7a53..., written by hand like the 54.0 one below).
# 11:09-13:39 the same day it held the 54.0 MHz image
# (CLK_MHZ=54 TAKE=1 BURST=1 OC_PER=17.5, ffba67d, md5 6fd4db85..., written by
# hand with openFPGALoader -f --verify on the user's request: the FETCH guard
# below still refuses --flash, so a repeat goes the same way).
# Before that: (51.0 MHz since the 2026-11-29 evening flash, 50.14 that day, 46.29 from 2026-11-27:
# ROADMAP direction 6); it has been in the flash since 2026-10-25, since 2026-11-22
# with the video return path's console inside (WITH_VIDEO, vm/vhdl/gpu/card),
# and since 2026-11-23 with the framebuffer scanout (vid_scan, GPU.md 12 2d)
# and the bus DMA path (gpu_dma, HW_CHANS channels 2/4, GPU.md 7), and since
# the same evening with the blitter (gpu_blt behind gpu_arb, GPU.md 6) and
# the same night with the text drawer (TXT_CHAR, the blitter's 4th operation),
# and since 2026-11-24 with the soft clock (src/soft_clock.vhdl, I/O 030h-036h:
# kbusd sets the disk controller's time of day from the host's clock), and
# since 2026-11-24 (afternoon) with the IGD480 scanout mode and 22 address
# bits (GPU.md 13: the I/O page at 3FF000h, the bus window at 3F4000h, the
# planes at 1F8000h), and since 2026-11-30 with the data cache's clean walk
# (DCLEAN, I/O 058h: DOOM's frame goes to the panel by the blitter), since
# 2026-12-01 with the card's sound (gpu_aud: test tone, 8-voice mixer; samples
# ride the video's HS pulse) and the perf counters (I/O 050h-057h), since
# 2026-12-03 with direction 8's front end (FETCH/FUSE/TAKE/BURST), and since
# 2026-12-04 with the FM synthesizer (gpu_fm) and the 4-word D lines + write
# buffer (DLINE/WBUF).
# --flash writes and verifies; it left the running module alone on 2026-11-23
# and restarted it on 2026-11-24 -- expect either. A sure reload from the
# flash is `openFPGALoader -b tangnano20k -r` (console port closed).
#
# The cache is regenerated first (RAM_TOP_BLK 27 = the top level's default since
# step 2d: the SDRAM above 1B0000h is the GPU's, GPU.md 5),
# so it cannot drift from src/mk_datacache_dm.py's fix or from 5.0.
# The LD_PRELOAD is required: gw_sh otherwise dies on a freetype symbol clash.
set -e
cd "$(dirname "$0")"

GW=${GW_SH:-$HOME/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh}
FS=impl/pnr/kronos20k.fs

# DWAYS: the data side's ways (src/mk_datacache_split.py). 2 since 2026-11-28 --
# way-predicted, proven on silicon (demo1 16.17 -> 16.56 fps, trace identical;
# sim/run_cache_checks.sh on both RAM models); DWAYS=1 = the direct-mapped data
# side of before. The fetch side stays direct-mapped either way.
export DWAYS=${DWAYS:-2}
# FASTST: one-cycle stores (on the 2-way data side only), since 2026-11-28 --
# proven on silicon (demo1 16.56 -> 17.05 fps, dhrystone 34.7 K -> 39.2 K, trace
# identical); FASTST=0 = every store stalls a cycle, as before
[ "$DWAYS" = 2 ] && export FASTST=${FASTST:-1}
# NOTLB: the cache without the TLB this OS never turns on (since 2026-11-29: the
# TLB index bits broke the fetch-address adder's carry chain on the critical
# path; without them Fmax 46.3 -> 52.1 MHz, demo1 unchanged on silicon);
# NOTLB=0 = the cache with its TLB, as before
export NOTLB=${NOTLB:-1}
# BYTEST: the byte store (since 2026-11-29; the shipped split cache with the
# one-cycle-store 2-way data side only): the data arrays in byte lanes, so the
# core's mem_wbyte (src/DataStorage.vhdl) puts DOOM's pixels into their bytes;
# BYTEST=0 = no byte stores (bw_ok = '0': the drawers read, merge, write). The
# bisection CACHE= modes below build without it.
[ "${CACHE:-split}" = split ] && [ "$DWAYS" = 2 ] && [ "${FASTST:-0}" = 1 ] && export BYTEST=${BYTEST:-1}
# FETCH: the prefetching byte fetcher (src/Fetch.vhdl behind the top's PREFETCH
# generic + the PREFETCH=1 cache variant its port protocol needs -- direction 8
# phase 2 step 1, doc/PIPELINE.md 4.1): the core no longer stalls on the fetch
# side, port 1 refills while it runs. Needs the shipped cache (DWAYS=2 FASTST=1).
# FETCH=0 (the default) = the lockstep fetcher, bit-identical to before.
# FETCH, FUSE, TAKE and BURST are all in the flash since 2026-12-03 (written
# by hand; see the header).
# FUSE=1 (step 2) adds the imm8 fuse (Decode + the fetch unit's second lane)
# and implies FETCH=1.
# TAKE=1 (step 3) adds the branch commits + target hints (Decode + the fetch
# unit's side slot and RAS) and implies FUSE=1.
[ "${TAKE:-0}" = 1 ] && export FUSE=1
[ "${FUSE:-0}" = 1 ] && export FETCH=1
# BURST=1 (the SDRAM refill path, after step 4): a fetch miss asks the port
# for up to 3 more words (the cache's bl_o) and the controller CAS-pipelines
# the whole run into one row cycle; the tail lands in the fetch unit's slots,
# not the I-cache. A cache-generation flag only (src/mk_datacache_split.py
# BURST) -- the fetch always asks, the top's wiring is unconditional. Implies
# FETCH=1, and through it the SRAM-only rule.
[ "${BURST:-0}" = 1 ] && { export BURST; export FETCH=1; }
[ "${FETCH:-0}" = 1 ] && export PREFETCH=1
# IWAYS=2 (step 4): the TWO-WAY instruction cache -- 1024 sets x 2 ways, the
# same BSRAM as the shipped 2048 x 1 (+1 for LRU). Sized on a DOOM trace:
# the I side's misses are conflicts and halve. SRAM only until proven;
# independent of FETCH/FUSE/TAKE (src/mk_datacache_split.py IWAYS).
# DLINE=1 (direction 8 cycle cuts, 2026-12-03): FOUR-WORD DATA LINES -- 512
# sets x 2 ways x 4 words (the same 4096 words), a miss filled by one 4-beat
# SDRAM burst, a dirty victim written back word by word. Priced on the DOOM
# trace (vm/int/tools/cachemodel_dline.c): D fills 37 K -> 17 K, write-backs
# 18 K -> 6 K a frame, ~-3 % of the frame. Proven on silicon and in the flash
# since 2026-12-04 (written by hand; --flash still refused, see the header).
if [ "${DLINE:-0}" = 1 ]; then
    export DLINE
    [ "${1:-}" = --flash ] && { echo "DLINE=1: proven 2026-12-04, flash by hand (see the header)"; exit 2; }
fi
# WBUF=1 (stage B, 2026-12-03): the 4-word lines' one-line WRITE BUFFER -- the
# dirty victim is copied out during the fill and drained after it (model:
# -6.6 % of the frame with the lines). Needs DLINE=1. In the flash since
# 2026-12-04 (written by hand; --flash still refused, see the header).
if [ "${WBUF:-0}" = 1 ]; then
    [ "${DLINE:-0}" = 1 ] || { echo "WBUF=1 needs DLINE=1"; exit 2; }
    export WBUF
    [ "${1:-}" = --flash ] && { echo "WBUF=1: proven 2026-12-04, flash by hand (see the header)"; exit 2; }
fi
if [ "${IWAYS:-1}" = 2 ]; then
    export IWAYS
    [ "${1:-}" = --flash ] && { echo "IWAYS=2: SRAM only (direction 8, unproven)"; exit 2; }
fi
# DCLEAN: the data cache's CLEAN WALK (since 2026-11-30; the shipped cache only,
# it needs the one-cycle-store 2-way data side): a store to I/O word 058h
# completes only once every dirty word is in the SDRAM, so the GPU's blitter can
# copy DOOM's frame out of the OS's RAM (src/mk_datacache_split.py); 058h reads
# 434Ch << 16 + the cleans so far. DCLEAN=0 = no walk (058h reads 0).
[ "${BYTEST:-0}" = 1 ] && export DCLEAN=${DCLEAN:-1}
# CACHE=unified builds the 9K's shipped UNIFIED direct-mapped cache instead of the
# split I/D one (same entity, same file name, so the tcl is unchanged) -- a
# bisection knob for the 20K's hang after rx3 transfers (ROADMAP dir 4 q. 6).
# CACHE=off caches nothing at all (data AND instruction port); CACHE=noi caches
# data only.
if [ "${CACHE:-split}" = unified ]; then
    # (since the byte store, 2026-11-29, the core's DataStorage connects a0_byte,
    # a0_lane and bw_ok, which the unified generator does not have)
    echo "CACHE=unified: the unified cache has no a0_byte/a0_lane/bw_ok ports for this core"; exit 2
elif [ "${CACHE:-split}" = off ]; then
    # NOTHING cached, fetches included (CACHE_TOP=0 gates only the data port)
    ICACHE_OFF=1 python3 src/mk_datacache_split.py 0 src/DataCacheFM_split.vhdl
elif [ "${CACHE:-split}" = wt ]; then
    # write-through with the TLB off (the first fix of 2026-10-26, 13.9K
    # dhrystones) -- the fallback should write-back ever misbehave again
    WRITETHROUGH=1 python3 src/mk_datacache_split.py 27 src/DataCacheFM_split.vhdl
elif [ "${CACHE:-split}" = noabsorb ]; then
    # stores never absorbed: no dirty line, no write-back, ever (q. 6 bisection)
    NOABSORB=1 python3 src/mk_datacache_split.py 27 src/DataCacheFM_split.vhdl
elif [ "${CACHE:-split}" = noi ]; then
    # data cached as shipped, instruction fetches NOT (the coherence suspect)
    ICACHE_OFF=1 python3 src/mk_datacache_split.py 27 src/DataCacheFM_split.vhdl
else
    # CACHE_TOP=0 makes no DATA cacheable (the gate sits at the bottom of RAM)
    # -- but instruction fetches stay cached; CACHE=off is the clean test
    python3 src/mk_datacache_split.py ${CACHE_TOP:-27} src/DataCacheFM_split.vhdl
fi
rm -f "$FS"
# CLK_MHZ=27/30/46/50/506/51/54/58 builds the same design at another clock from a
# copy of the top level (the table below). Every time-derived constant follows
# CLK_HZ, so nothing else changes.
# MEMTEST=1 builds a RAM tester instead of the machine: the CPU and the disk stay
# in reset and src/mem_bist.vhdl sweeps the SDRAM for ever, one console line per
# pass (same q. 6). SRAM only (--sram); never put it in the flash.
TCL=kronos20k.tcl
if [ -n "${CLK_MHZ:-}" ] || [ -n "${MEMTEST:-}" ] || [ -n "${WRFAKE:-}" ] || [ -n "${SDRAM_IO:-}" ] || [ -n "${PSDA:-}" ] || [ -n "${CAPADJ:-}" ] || [ -n "${HANG_REPORT:-}" ] || [ -n "${VPSDA:-}" ] || [ -n "${PERF_SPLIT:-}" ] || [ "${FETCH:-0}" = 1 ]; then
    # CLK_MHZ = another CPU clock, from a copy of the top level. Every variant
    # sets all four PLL numbers and CLK_HZ through patterns that match ANY
    # value, so the next change of the default cannot break them (2026-11-29).
    #   27  27 x 8 / 8  = 27.000   (the bisection knob of ROADMAP dir 4 q. 6)
    #   30  27 x 8 / 7  = 30.857   (the default until 2026-11-27, with its
    #                                SDRAM settings: CAP_ADJ 0, 180 degrees)
    #   46  27 x 12 / 7 = 46.286   (the default 2026-11-27..29, 270 degrees)
    #   50  27 x 13 / 7 = 50.143   (the default 2026-11-29, until the evening)
    #   506 27 x 15 / 8 = 50.625   (built for the bisection, never needed)
    #   51  27 x 17 / 9 = 51.000   (= the default; accepted for old commands)
    #   54  27 x 14 / 7 = 54.000   } the OLD core stopped within minutes here
    #   58  27 x 15 / 7 = 57.857   } (2026-11-29); direction 8's runs both
    #                                (2026-12-03, built with OC_PER margin)
    # The PLL's phase detector, 27 / (IDIV+1), must stay >= 3 MHz: nothing
    # between 51.0 and 54.0 can be made from 27 MHz.
    case "${CLK_MHZ:-}" in
        "")  ;;
        27)  HZ=27000000; ID=7; FB=7;  OD=32; PER=37.037;;
        30)  HZ=30857142; ID=6; FB=7;  OD=32; PER=32.407;;
        46)  HZ=46285714; ID=6; FB=11; OD=16; PER=21.605;;
        50)  HZ=50142857; ID=6; FB=12; OD=16; PER=19.943;;
        506) HZ=50625000; ID=7; FB=14; OD=16; PER=19.753;;
        51)  HZ=51000000; ID=8; FB=16; OD=16; PER=19.608;;
        54)  HZ=54000000; ID=6; FB=13; OD=16; PER=18.519;;
        58)  HZ=57857142; ID=6; FB=14; OD=16; PER=17.284;;
        *)   echo "CLK_MHZ: 27, 30, 46, 50, 506, 51, 54 or 58 (51 is the default)"; exit 2;;
    esac
    mkdir -p impl/variant
    cp src/TangNano20K.vhdl impl/variant/TangNano20K.vhdl
    if [ -n "${CLK_MHZ:-}" ]; then
        sed -i -e "s/CLK_HZ       : integer := [0-9]*;/CLK_HZ       : integer := $HZ;/" \
               -e "s/PLL_IDIV     : integer := [0-9]*; /PLL_IDIV     : integer := $ID; /" \
               -e "s/PLL_FBDIV    : integer := [0-9]*;/PLL_FBDIV    : integer := $FB;/" \
               -e "s/PLL_ODIV     : integer := [0-9]*; /PLL_ODIV     : integer := $OD; /" impl/variant/TangNano20K.vhdl
        grep -q "CLK_HZ       : integer := $HZ;" impl/variant/TangNano20K.vhdl &&
        grep -q "PLL_IDIV     : integer := $ID; " impl/variant/TangNano20K.vhdl &&
        grep -q "PLL_FBDIV    : integer := $FB;" impl/variant/TangNano20K.vhdl &&
        grep -q "PLL_ODIV     : integer := $OD; " impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        if [ "$CLK_MHZ" = 30 ]; then
            sed -i -e 's/SDRAM_PSDA    : string  := "[01]*";/SDRAM_PSDA    : string  := "1000";/' \
                   -e 's/SDRAM_CAP_ADJ : integer := [0-9];/SDRAM_CAP_ADJ : integer := 0;/' impl/variant/TangNano20K.vhdl
            grep -q 'SDRAM_CAP_ADJ : integer := 0;' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        elif [ "$CLK_MHZ" = 46 ]; then
            sed -i 's/SDRAM_PSDA    : string  := "[01]*";/SDRAM_PSDA    : string  := "1100";/' impl/variant/TangNano20K.vhdl
            grep -q 'SDRAM_PSDA    : string  := "1100";' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        fi
    fi
    # PSDA=1100 (4 bits, x 22.5 degrees) and CAPADJ=1: the SDRAM clock phase and
    # the read capture's extra cycles (the top's SDRAM_PSDA / SDRAM_CAP_ADJ)
    if [ -n "${PSDA:-}" ]; then
        sed -i "s/SDRAM_PSDA    : string  := \"[01]*\";/SDRAM_PSDA    : string  := \"$PSDA\";/" impl/variant/TangNano20K.vhdl
        grep -q "SDRAM_PSDA    : string  := \"$PSDA\";" impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    # VPSDA=1000 (4 bits, x 22.5 degrees): PCLK's phase on the slot, the video PLL's
    # CLKOUTP (the default 1110 = 315 since 2026-11-30: the audio sweep's clean band
    # 247.5..0 degrees; it was 1001 = 202.5, the probe pair's eye centre of 2026-10-26)
    if [ -n "${VPSDA:-}" ]; then
        sed -i "s/PSDA_SEL => \"[01]*\", DUTYDA_SEL/PSDA_SEL => \"$VPSDA\", DUTYDA_SEL/" impl/variant/TangNano20K.vhdl
        grep -q "PSDA_SEL => \"$VPSDA\"" impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ -n "${CAPADJ:-}" ]; then
        sed -i "s/SDRAM_CAP_ADJ : integer := [0-9];/SDRAM_CAP_ADJ : integer := $CAPADJ;/" impl/variant/TangNano20K.vhdl
        grep -q "SDRAM_CAP_ADJ : integer := $CAPADJ;" impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ -n "${WRFAKE:-}" ]; then
        # WRFAKE=1: disk writes are consumed but never done (SRAM only, see
        # sd_disk_controller's WRITE_FAKE) -- a bisection build for q. 6
        [ "${1:-}" = --flash ] && { echo "WRFAKE: SRAM only"; exit 2; }
        sed -i 's/WRITE_FAKE   : boolean := false/WRITE_FAKE   : boolean := true/' impl/variant/TangNano20K.vhdl
        grep -q 'WRITE_FAKE   : boolean := true' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ -n "${HANG_REPORT:-}" ]; then
        # HANG_REPORT=1 (2026-11-29): Ctrl-] also prints the CPU's state, live and
        # frozen at the first long stall (src/hang_report.vhdl). SRAM only.
        [ "${1:-}" = --flash ] && { echo "HANG_REPORT: SRAM only"; exit 2; }
        sed -i 's/HANG_REPORT  : boolean := false/HANG_REPORT  : boolean := true/' impl/variant/TangNano20K.vhdl
        grep -q 'HANG_REPORT  : boolean := true' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ -n "${PERF_SPLIT:-}" ]; then
        # PERF_SPLIT=1 (2026-12-03): perf_ctr banks 2/3 -- the stall split (D wait,
        # fetch wait by instruction class; src/perf_ctr.vhdl, DOOM -perf R/T lines).
        # A measurement build: it costs placement (91 % logic), so SRAM only.
        [ "${1:-}" = --flash ] && { echo "PERF_SPLIT: SRAM only"; exit 2; }
        sed -i 's/PERF_SPLIT   : boolean := false/PERF_SPLIT   : boolean := true/' impl/variant/TangNano20K.vhdl
        grep -q 'PERF_SPLIT   : boolean := true' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ -n "${MEMTEST:-}" ]; then
        [ "${1:-}" = --flash ] && { echo "MEMTEST: SRAM only"; exit 2; }
        sed -i 's/MEMTEST      : boolean := false/MEMTEST      : boolean := true/' impl/variant/TangNano20K.vhdl
        grep -q 'MEMTEST      : boolean := true' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
    fi
    if [ "${FETCH:-0}" = 1 ]; then
        # the prefetching fetcher: proven on silicon and in the flash since
        # 2026-12-03, but --flash stays refused (the flash is written by hand)
        [ "${1:-}" = --flash ] && { echo "FETCH: proven 2026-12-03, flash by hand (see the header)"; exit 2; }
        sed -i 's/PREFETCH     : integer := 0;/PREFETCH     : integer := 1;/' impl/variant/TangNano20K.vhdl
        grep -q 'PREFETCH     : integer := 1;' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        if [ "${FUSE:-0}" = 1 ]; then
            sed -i 's/FUSE         : integer := 0;/FUSE         : integer := 1;/' impl/variant/TangNano20K.vhdl
            grep -q 'FUSE         : integer := 1;' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        fi
        if [ "${NOBYP:-0}" = 1 ]; then
            # NOBYP=1 (direction 8, 2026-12-04): the fetcher's i_ready without
            # the landing bypass (Fetch.vhdl generic NOBYP, via PREFETCH = 2) --
            # takes the I-tag compare off the core's stall; SRAM only
            [ "${1:-}" = --flash ] && { echo "NOBYP: SRAM only (direction 8, unproven)"; exit 2; }
            sed -i 's/PREFETCH     : integer := 1;/PREFETCH     : integer := 2;/' impl/variant/TangNano20K.vhdl
            grep -q 'PREFETCH     : integer := 2;' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        fi
        if [ "${TAKE:-0}" = 1 ]; then
            sed -i 's/TAKE         : integer := 0;/TAKE         : integer := 1;/' impl/variant/TangNano20K.vhdl
            grep -q 'TAKE         : integer := 1;' impl/variant/TangNano20K.vhdl || { echo "variant edit failed"; exit 1; }
        fi
    fi
    sed 's|add_file -type vhdl src/TangNano20K.vhdl|add_file -type vhdl impl/variant/TangNano20K.vhdl|' kronos20k.tcl > impl/variant/k.tcl
    # OC_PER: OVERCONSTRAIN cpu_clk's SDC period (ns) while the PLL stays at
    # the real clock. 2026-12-02, step 4's margin lesson: builds that close
    # timing at 19.608 with reported Fmax <= ~52.3 hang on real silicon at
    # the kernel handoff; the ones at >= ~56 run. The tool's model is a few
    # MHz optimistic on the fetch/cache cone, so a 51.0 image must be BUILT
    # against ~17.8-18.2 ns to hold its margin in reality.
    # (2026-12-03, phase 4: OC_PER now also overrides a CLK_MHZ row's period,
    # so a 54.0 image can be built against ~17 ns)
    [ -n "${CLK_MHZ:-}" ] || PER=19.608
    PER=${OC_PER:-$PER}
    if [ "$PER" != 19.608 ] || [ -n "${SDRAM_IO:-}" ]; then   # constrain cpu_clk at the build's period
        sed "s|-name cpu_clk -period 19.608|-name cpu_clk -period $PER|" kronos20k.sdc > impl/variant/k.sdc
        grep -q "cpu_clk -period $PER" impl/variant/k.sdc || { echo "sdc edit failed"; exit 1; }
        if [ -n "${RPT_PATHS:-}" ]; then
            # RPT_PATHS=N (2026-12-03, phase 4b): a BREADTH report -- the worst
            # path to each of N cpu_clk endpoints (one per endpoint), in the
            # timing report beside the default 25/50
            echo "report_timing -setup -max_paths $RPT_PATHS -max_common_paths 1 -from_clock [get_clocks {cpu_clk}] -to_clock [get_clocks {cpu_clk}]" >> impl/variant/k.sdc
        fi
        if [ -n "${SDRAM_RPT:-}" ]; then
            # SDRAM_RPT=1 (2026-12-03): REPORT the SDRAM pin paths' delays
            # without constraining them -- a loose max/min delay makes the
            # tool analyse each (pin -> capture register, register -> pin),
            # and report_timing lists them. The SiP pins have no IOB
            # registers, so these routes are whatever the placement draws:
            # the capture window's hold side wants the dq route LONG, the
            # device's setup side wants the outputs SHORT (PIPELINE.md §9).
            OUTP="O_sdram_cke O_sdram_cs_n O_sdram_cas_n O_sdram_ras_n O_sdram_wen_n O_sdram_dqm[*] O_sdram_addr[*] O_sdram_ba[*] IO_sdram_dq[*]"
            cat >> impl/variant/k.sdc <<SDC
set_max_delay -from [get_ports {IO_sdram_dq[*]}] 40
set_min_delay -from [get_ports {IO_sdram_dq[*]}] 0
set_max_delay -to [get_ports {$OUTP}] 40
set_min_delay -to [get_ports {$OUTP}] 0
report_timing -setup -max_paths 64 -max_common_paths 1 -from [get_ports {IO_sdram_dq[*]}]
report_timing -hold -max_paths 64 -max_common_paths 1 -from [get_ports {IO_sdram_dq[*]}]
report_timing -setup -max_paths 96 -max_common_paths 1 -to [get_ports {$OUTP}]
report_timing -hold -max_paths 96 -max_common_paths 1 -to [get_ports {$OUTP}]
SDC
        fi
        if [ -n "${SDRAM_IO:-}" ]; then
            # SDRAM_IO=1 (2026-11-27): the SDRAM interface's own timing, which
            # the plain .sdc leaves unanalysed -- the device's clock is CLKOUTP
            # (the CPU clock at 180 degrees) at the O_sdram_clk pin; read data
            # valid tAC 5.4 ns after a device edge and held tOH 2.5 ns after the
            # next (the -6 grade, as sim/sdram20k_model.vhdl); the device
            # samples commands, address and write data with tIS 1.5 / tIH 0.8 ns.
            H=$(python3 -c "print(round($PER/2,3))")
            OUTS="O_sdram_cke O_sdram_cs_n O_sdram_cas_n O_sdram_ras_n O_sdram_wen_n O_sdram_dqm[*] O_sdram_addr[*] O_sdram_ba[*] IO_sdram_dq[*]"
            cat >> impl/variant/k.sdc <<SDC
create_clock -name sdram_clk -period $PER -waveform {$H $PER} [get_pins {pll/CLKOUTP}]
set_input_delay -clock sdram_clk -max 5.4 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock sdram_clk -min 2.5 [get_ports {IO_sdram_dq[*]}]
set_output_delay -clock sdram_clk -max 1.5 [get_ports {$OUTS}]
set_output_delay -clock sdram_clk -min -0.8 [get_ports {$OUTS}]
SDC
        fi
        sed -i 's|add_file -type sdc  kronos20k.sdc|add_file -type sdc  impl/variant/k.sdc|' impl/variant/k.tcl
        grep -q 'impl/variant/k.sdc' impl/variant/k.tcl || { echo "tcl sdc edit failed"; exit 1; }
    fi
    TCL=impl/variant/k.tcl
fi
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 "$GW" $TCL > build.log 2>&1 || true
if [ ! -f "$FS" ]; then
    echo "BUILD FAILED"; grep -aE "^ERROR|ERROR \(" build.log | head -20; exit 1
fi
grep -aE "Logic |Register |BSRAM |PLL " impl/pnr/kronos20k.rpt.txt | head -6
python3 - <<'PY'
import re
t = open('impl/pnr/kronos20k_tr_content.html', errors='replace').read()
t = re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', t))
m = re.search(r'Max Frequency Summary:.*?Entity (.*?)(No timing|Total Negative)', t)
print('  Fmax:', m.group(1).strip() if m else 'no Fmax summary found')
m = re.search(r'cpu_clk Setup (\S+) (\d+)', t)
print('  cpu_clk setup TNS:', m.group(1) + ' ns over ' + m.group(2) + ' endpoints' if m else '?')
PY

case "${1:-}" in
    --sram)
        openFPGALoader -b tangnano20k "$FS"
        echo "loaded to SRAM -- lost on power-off"
        ;;
    --flash)
        openFPGALoader -b tangnano20k -f --verify "$FS"
        echo "written to flash -- the 20K boots it with the host"
        ;;
    '')
        echo "built $FS   (./build.sh --sram to load it)"
        ;;
    *)
        echo "unknown option: $1" >&2; exit 2
        ;;
esac
