#!/bin/bash
# The split data cache's unit test (sim/tb_datacache_split.vhdl) against the
# generator's output, in the mode the machine runs: the TLB off, write-back.
# Then the negative controls -- a cache WITHOUT the FLUSH/snoop fix and the
# write-through variant -- each of which must fail exactly the checks it is
# expected to fail. A check that has never fired has not been tested.
# Since 2026-11-29 also the BYTE STORE (BYTEST=1): see the last section.
# Since 2026-11-28 also the 2-WAY DATA SIDE (DWAYS=2): the directed test with
# its nine eviction checks skipped, the random test (sim/tb_datacache_rand.vhdl)
# on both geometries, and five mutations of the 2-way logic that the random
# test must catch.
#   sim/run_cache_checks.sh
set -e
cd "$(dirname "$0")"
OCB=../../onechipbook_kronos
CPU=../../5.0/cpu
W=work_cache; rm -rf $W && mkdir $W
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
gen() {   # <env...> -> DataCacheFM_split_ut.vhdl
    env "$@" python3 ../src/mk_datacache_split.py 31 DataCacheFM_split_ut.vhdl >/dev/null
}
# The RAM model: BRAM=gowin uses sim/BlockRam_gowin_sim.vhdl -- the behaviour
# src/BlockRam.vhdl synthesizes to, whose SAME-PORT read during a write HOLDS
# the old output (Gowin WRITE_MODE 2'b00) -- instead of the Cyclone-faithful
# BlockRam_sim (new data). (src/BlockRam.vhdl itself cannot be simulated: its
# two port processes are two drivers of one signal array.) The way
# prediction's override is needed only on the former.
run() {   # <label> <expected failing checks> [tb] [generics...]
    local label=$1 expect=$2 tb=${3:-tb_datacache_split}; shift 2; [ $# -gt 0 ] && shift
    local ram=$OCB/sim/BlockRam_sim.vhdl; [ "${BRAM:-}" = gowin ] && ram=BlockRam_gowin_sim.vhdl
    ghdl -a $STD --workdir=$W $ram $CPU/uCmdBits.vhdl $CPU/KronosTypes.vhdl \
         DataCacheFM_split_ut.vhdl $tb.vhdl
    ghdl -e $STD --workdir=$W $tb
    # a run that stops on an assertion, or never reaches its summary, FAILED --
    # it must not read as "no failing checks"
    local raw; raw=$(timeout 300 ghdl -r $STD --workdir=$W $tb --stop-time=20ms "$@" 2>&1 || true)
    local out; out=$(echo "$raw" | grep -aE 'PASS|FAIL|errors|RANDOM|BOTH|assertion failure' | grep -av 'tb_datacache_split FAILED' || true)
    if ! echo "$raw" | grep -qa 'RANDOM: \|=== errors' ; then out="$out
FAIL: (the run never reached its summary)"; fi
    out=$(echo "$out" | sed 's/(assertion failure)/FAIL: (assertion)/')
    [ "$expect" = some ] && { if echo "$out" | grep -q 'FAIL\|BOTH'; then echo "ok    $label (caught)"; echo "$out" | grep -a 'FAIL: \|BOTH' | head -2 | sed 's/^/        /'; return 0; else echo "WRONG $label: NOT caught"; echo "$out" | sed 's/^/        /'; return 1; fi; }
    local nfail; nfail=$(echo "$out" | grep -c 'FAIL: ' || true)
    if [ "$nfail" = "$expect" ]; then echo "ok    $label ($nfail failing checks, as expected)"
    else echo "WRONG $label: $nfail failing checks, expected $expect"; echo "$out" | sed 's/^/        /'; return 1; fi
    echo "$out" | grep -a 'FAIL: ' | sed 's/^/        /' || true
}
st=0
gen                      ; run "write-back, TLB off (the shipped mode)"              0 || st=1
gen WRITETHROUGH=1       ; run "write-through (CACHE=wt): its four absorb checks must fail" 4 || st=1
gen                      ; sed -i "s/                elsif a0_write1 = '1' and snoop_pend = '1' then/                elsif false then/" DataCacheFM_split_ut.vhdl
                           sed -i "s/absorb0 <= '0' when snoop_hit = '1' or snoop_pend = '1' else/absorb0 <= '0' when snoop_hit = '1' else/" DataCacheFM_split_ut.vhdl
                           run "NEG: without the FLUSH\/snoop fix: the snooped store is lost" 2 || st=1
gen                      ; run "random ops, direct-mapped data side"                 0 tb_datacache_rand || st=1
gen DWAYS=2              ; run "2-WAY data side: the directed test (9 eviction checks skipped)" 0 tb_datacache_split -gWAYS=2 || st=1
gen DWAYS=2              ; run "2-WAY data side: random ops"                          0 tb_datacache_rand || st=1
mut() {   # <label> <sed expression>: a mutated 2-way cache the random test must catch
    gen DWAYS=2; grep -q "$(echo "$2" | sed 's|^s/\(.*\)/.*/$|\1|;s/\\//g')" DataCacheFM_split_ut.vhdl || { echo "WRONG $1: pattern not in the cache"; return 1; }
    sed -i "$2" DataCacheFM_split_ut.vhdl; run "$1" some tb_datacache_rand
}
mut "NEG 2-way: writes steered to the wrong way"  "s/we0dat_w(0) <= we0dat and not way0;/we0dat_w(0) <= we0dat and way0;/" || st=1
mut "NEG 2-way: the dirty test and flush address from way 0 only" "s/do0_keys <= do0_keys_w1 when sel0 = '1' else do0_keys_w0;/do0_keys <= do0_keys_w0;/" || st=1
# (NOT a control: way0 <= sel0 without the latch passes -- the CACHE-edge tag
# write leaves the same way selected; see mk_datacache_split.py)
mut "NEG 2-way: the refill looks in way 0 only"   "s/dsnoop_hit  <= ds_hit_w(0) or ds_hit_w(1);/dsnoop_hit  <= ds_hit_w(0);/" || st=1
mut "NEG 2-way: hit data always from way 0"      "s/do0_data <= do0_data_w1 when sel0 = '1' else do0_data_w0;/do0_data <= do0_data_w0;/" || st=1
mut "NEG 2-way: a hit in way 1 not seen"         "s/hit0_w(1) <= cache_en0 and/hit0_w(1) <= '0' and cache_en0 and/" || st=1
mut "NEG way prediction: the mispredicted cycle writes the tag" "s/we0key <= (not d0_ready_i and not mispred0) when/we0key <= (not d0_ready_i) when/" || st=1
mut "NEG way prediction: no correction (a mispredicted load goes to memory)" "s/mispred0 <= '1' when rd0_state = CACHE/mispred0 <= '0' when rd0_state = CACHE/" || st=1
# (ovr ignored passes on the Cyclone-faithful RAM -- its same-port read shows
# the new MRU bit -- so it is a control only on the Gowin wrapper, below)
# ---- the same on the Gowin-faithful RAM (same-port read during a write: held) ----
BRAM=gowin gen           ; BRAM=gowin run "Gowin RAM: random ops, direct-mapped data side" 0 tb_datacache_rand || st=1
BRAM=gowin gen DWAYS=2   ; BRAM=gowin run "Gowin RAM: 2-WAY data side, random ops"        0 tb_datacache_rand || st=1
BRAM=gowin mut "NEG Gowin RAM, way prediction: ovr ignored (the held MRU output mispredicts again)" "s/dsel <= ovr_way when ovr = '1' else mru_do(0);/dsel <= mru_do(0);/" || st=1
# ---- ONE-CYCLE STORES (FASTST=1, on the 2-way data side) ----
gen DWAYS=2 FASTST=1     ; run "FASTST: the directed test (2 ways)"                   0 tb_datacache_split -gWAYS=2 || st=1
gen DWAYS=2 FASTST=1     ; run "FASTST: random ops + back-to-back bursts"             0 tb_datacache_rand || st=1
BRAM=gowin gen DWAYS=2 FASTST=1; BRAM=gowin run "FASTST, Gowin RAM: random ops + bursts" 0 tb_datacache_rand || st=1
mutf() {   # as mut, on the FASTST cache, on the Gowin-faithful RAM
    gen DWAYS=2 FASTST=1; grep -q "$(echo "$2" | sed 's|^s/\(.*\)/.*/$|\1|;s/\\//g')" DataCacheFM_split_ut.vhdl || { echo "WRONG $1: pattern not in the cache"; return 1; }
    sed -i "$2" DataCacheFM_split_ut.vhdl; BRAM=gowin run "$1" some tb_datacache_rand
}
# (since port 1 takes every write, "the fast store also through port 0" is the
# same write twice -- not a control any more)
mutf "NEG FASTST: a fast store's data write dropped (way 0)" "s/wd1(0) <= we0dat_w(0) or st1_we(0);/wd1(0) <= we0dat_w(0);/" || st=1
mutf "NEG FASTST: port 1 writes the wrong way"     "s/st1_we(0) <= fast0 and not dsel;/st1_we(0) <= fast0 and dsel;/" || st=1
mutf "NEG FASTST: port 1 always at the fetch side's index" "s/p1_adr   <= a0_bus1(va_cache_hash) when p1_d = '1' else a1_bus1(va_cache_hash);/p1_adr   <= a1_bus1(va_cache_hash);/" || st=1
mutf "NEG FASTST: port 1 follows the data side only for stores" "s/p1_d     <= '1' when rd0_state \/= IDLE else '0';/p1_d     <= p1_store;/" || st=1
mutf "NEG FASTST: dsnoop not gated by ds_ok"      "s/dsnoop_hit  <= (ds_hit_w(0) or ds_hit_w(1)) and ds_ok;/dsnoop_hit  <= (ds_hit_w(0) or ds_hit_w(1));/" || st=1
mutf "NEG FASTST: an instruction miss does not wait for dsnoop" "s/elsif rd or wr or collision = '1' or ds_ok = '0' then/elsif rd or wr or collision = '1' then/" || st=1
mutf "NEG FASTST: a snooped store taken the fast way" "s/(store_ok0 and not snoop_hit and not snoop_pend));/(store_ok0 and not snoop_pend));/" || st=1
# timing headroom (2026-11-29): the read data takes the MRU bit alone, the
# correction cycle reads do0_rg_data, latched in the mispredicted cycle
mutf "NEG fast read data: the correction cycle reads the predicted way" "s/d0_out <= do0_data_fast when rd0_state = CACHE and ovr = '0' else do0_rg_data;/d0_out <= do0_data_fast when rd0_state = CACHE else do0_rg_data;/" || st=1
mutf "NEG fast read data: the mispredicted cycle does not latch the word" "s/^                    do0_rg_data <= do0_data;$/                    null;/" || st=1
# ---- NO TLB (NOTLB=1, timing headroom 2026-11-29): the cache is tlb_off by
# construction; the directed test's second half turns the TLB ON, which this
# cache ignores -- its checks must still hold, the pages being cacheable anyway
gen DWAYS=2 FASTST=1 NOTLB=1 ; run "NOTLB: the directed test (2 ways; the TLB-on half ignored)" 0 tb_datacache_split -gWAYS=2 || st=1
gen DWAYS=2 FASTST=1 NOTLB=1 ; run "NOTLB: random ops + bursts"                  0 tb_datacache_rand || st=1
BRAM=gowin gen DWAYS=2 FASTST=1 NOTLB=1; BRAM=gowin run "NOTLB, Gowin RAM: random ops + bursts" 0 tb_datacache_rand || st=1
# ---- BYTE STORES (BYTEST=1, 2026-11-29): the data arrays in byte lanes; the
# random test with half its stores byte stores (-gBYTES=true), on both RAM
# models, a cache WITHOUT byte stores under that test, and eight mutations
B="DWAYS=2 FASTST=1 NOTLB=1 BYTEST=1"
gen $B                   ; run "BYTEST: random ops + bursts, word stores only"        0 tb_datacache_rand || st=1
gen $B                   ; run "BYTEST: the directed test (2 ways)"                    0 tb_datacache_split -gWAYS=2 || st=1
gen $B                   ; run "BYTEST: random ops + bursts, half the stores byte stores" 0 tb_datacache_rand -gBYTES=true || st=1
BRAM=gowin gen $B        ; BRAM=gowin run "BYTEST, Gowin RAM: random ops + bursts + byte stores" 0 tb_datacache_rand -gBYTES=true || st=1
gen DWAYS=2 FASTST=1 NOTLB=1; BRAM=gowin run "NEG: a cache without byte stores under the byte-store test" some tb_datacache_rand -gBYTES=true || st=1
mutb() {   # as mutf, on the BYTEST cache, under the byte-store test
    gen $B; grep -q "$(echo "$2" | sed 's|^s/\(.*\)/.*/$|\1|;s/\\//g')" DataCacheFM_split_ut.vhdl || { echo "WRONG $1: pattern not in the cache"; return 1; }
    sed -i "$2" DataCacheFM_split_ut.vhdl; BRAM=gowin run "$1" some tb_datacache_rand -gBYTES=true
}
mutb "NEG BYTEST: every lane written (the byte store writes a whole word)" "s/lane_we(j) <= '0' when bst1 = '1' and rd0_state = CACHE/lane_we(j) <= '0' when false and rd0_state = CACHE/" || st=1
mutb "NEG BYTEST: the fill keeps memory's byte"            "s/d0_in1(7 downto 0) when bst1 = '1' and a0_lane1 = conv_std_logic_vector(j, 2) else/d0_in1(7 downto 0) when false else/" || st=1
mutb "NEG BYTEST: a filled byte store left clean"          "s/di0_keys(cache_dirty) <= bst1 when rd0_state = READ/di0_keys(cache_dirty) <= '0' when rd0_state = READ/" || st=1
mutb "NEG BYTEST: a byte store that misses taken as a word store" "s/elsif bst1 = '1' and cache_hit0 = '0' then/elsif false then/" || st=1
mutb "NEG BYTEST: a byte store leaving FLUSH absorbed"     "s/                elsif bst1 = '1' then/                elsif false then/" || st=1
mutb "NEG BYTEST: the read-merge-write never writes"       "s/elsif rmw0 = '1' and err_i = '0' then/elsif false then/" || st=1
mutb "NEG BYTEST: a snooped byte store that hit writes its bare byte" "s/dat_o <= bmerge_d;/dat_o <= d0_in1;/" || st=1
mutb "NEG BYTEST: the SNOOPED read-merge-write never writes" "s/elsif rmw0 = '1' and err_i = '0' then/elsif rmw0 = '1' and err_i = '0' and snoop_pend = '0' then/" || st=1
# (NOT a control: the read-merge-write's READ allocating -- its fill merges the
# byte too, so the line ends valid, dirty and right, and memory gets the same
# word: equivalent. The cache keeps a snooped store's data line invalid, as for
# a snooped word store.)
# ---- THE CLEAN WALK (DCLEAN=1, 2026-11-30): a store to the clean register
# completes only once every dirty word is in memory (the GPU's blitter then
# copies DOOM's frame out of RAM). The random test with cleans (-gCLEAN=true:
# memory checked after each, a second clean must write nothing), on both RAM
# models; the earlier tests on the same cache; a cache WITHOUT the walk under
# the clean test; five mutations
C="$B DCLEAN=1"
gen $C                   ; run "DCLEAN: the directed test (2 ways)"                    0 tb_datacache_split -gWAYS=2 || st=1
gen $C                   ; run "DCLEAN: random ops + bursts + byte stores, no cleans"   0 tb_datacache_rand -gBYTES=true || st=1
gen $C                   ; run "DCLEAN: random ops + bursts + byte stores + cleans"     0 tb_datacache_rand -gBYTES=true -gCLEAN=true || st=1
BRAM=gowin gen $C        ; BRAM=gowin run "DCLEAN, Gowin RAM: random ops + byte stores + cleans" 0 tb_datacache_rand -gBYTES=true -gCLEAN=true || st=1
gen $B                   ; BRAM=gowin run "NEG: a cache without the walk under the clean test" some tb_datacache_rand -gBYTES=true -gCLEAN=true || st=1
mutc() {   # as mutb, on the DCLEAN cache, under the clean test
    gen $C; grep -q "$(echo "$2" | sed 's|^s/\(.*\)/.*/$|\1|;s/\\//g')" DataCacheFM_split_ut.vhdl || { echo "WRONG $1: pattern not in the cache"; return 1; }
    sed -i "$2" DataCacheFM_split_ut.vhdl; BRAM=gowin run "$1" some tb_datacache_rand -gBYTES=true -gCLEAN=true
}
mutc "NEG DCLEAN: the store to the register just completes" "s/elsif clean_req = '1' then/elsif false then/" || st=1
mutc "NEG DCLEAN: the written-back word left dirty"    "s/di0_keys(cache_dirty) <= '0' when rd0_state = CLN_WB else/di0_keys(cache_dirty) <= '0' when false else/" || st=1
mutc "NEG DCLEAN: way 1 never written back"             "s/elsif cln_d(1) = '1' then/elsif false then/" || st=1
mutc "NEG DCLEAN: the walk stops after set 1023"        "s/elsif a0_bus1(va_cache_hash) = CLN_LAST then/elsif a0_bus1(9 downto 0) = CLN_LAST(9 downto 0) then/" || st=1
mutc "NEG DCLEAN: way 1's write-back takes way 0's data" "s/dat_o <= do0_data_w1;/dat_o <= do0_data_w0;/" || st=1
# (NOT a control: the wait for the fetch side's refill -- the CPU cannot have
# issued the store while a refill was on the bus, and ds_ok keeps the fetch
# side off it during the walk; the test is defensive)
# ---- THE TWO-WAY INSTRUCTION SIDE (IWAYS=2, direction 8 step 4): the shipped
# stack plus the split I arrays -- directed, random and byte stores on both RAM
# models, then four mutations of the I-way logic the random test must catch
I="DWAYS=2 FASTST=1 NOTLB=1 BYTEST=1 DCLEAN=1 IWAYS=2"
gen $I                   ; run "IWAYS=2: the directed test (2 ways)"                  0 tb_datacache_split -gWAYS=2 || st=1
gen $I                   ; run "IWAYS=2: random ops + bursts + byte stores"           0 tb_datacache_rand -gBYTES=true || st=1
BRAM=gowin gen $I        ; BRAM=gowin run "IWAYS=2, Gowin RAM: random ops + bursts + byte stores" 0 tb_datacache_rand -gBYTES=true || st=1
muti() {   # as mutf, on the IWAYS=2 cache, on the Gowin-faithful RAM
    gen $I; grep -q "$(echo "$2" | sed 's|^s/\(.*\)/.*/$|\1|;s/\\//g')" DataCacheFM_split_ut.vhdl || { echo "WRONG $1: pattern not in the cache"; return 1; }
    sed -i "$2" DataCacheFM_split_ut.vhdl; BRAM=gowin run "$1" some tb_datacache_rand -gBYTES=true
}
muti "NEG IWAYS: fetch hit data always from way 0"   "s/do1_data <= do1_idata_w1 when dsel1 = '1' else do1_idata_w0;/do1_data <= do1_idata_w0;/" || st=1
muti "NEG IWAYS: a fetch hit in way 1 not seen"      "s/ihit_w(1) <= cache_en1 and/ihit_w(1) <= '0' and cache_en1 and/" || st=1
muti "NEG IWAYS: the store snoop checks way 0 only"  "s/snoop_hit <= isnp_w(0) or isnp_w(1);/snoop_hit <= isnp_w(0);/" || st=1
muti "NEG IWAYS: the snoop invalidates the wrong way" "s/isnoop_wr_w(0) <= snoop_wr and not snp_way;/isnoop_wr_w(0) <= snoop_wr and snp_way;/" || st=1
# ---- BURST REFILLS (BURST=1, direction 8, the SDRAM refill path): NO ROWS
# HERE, deliberately. BURST implies PREFETCH, and a PREFETCH cache speaks the
# stall-free port-1 protocol (accept without stall, delivery strobed by
# cache_ready1/d1_vld; d1_ready is no longer '1' at idle) -- both benches
# above gate their stall on the classic level d1_ready, so they wedge against
# ANY pf cache (tried 2026-12-02). The pf/BURST port is proven elsewhere:
# tb_fetch (the fetch protocol, bursts, redirect orphans), run_sdram_checks.sh
# (the controller's burst reads), run_strap.sh's pf core and run_dcol.sh
# PF/TAKE=1 (full-core sims at blen = 0), and the PART boot sim with BURST=1
# (the real cache + controller + fetch booting the OS).
rm -f DataCacheFM_split_ut.vhdl
exit $st
