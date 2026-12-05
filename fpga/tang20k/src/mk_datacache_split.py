#!/usr/bin/env python3
"""Generate src/DataCacheFM_split.vhdl -- SPLIT instruction/data cache.

Post-processes the output of mk_datacache_dm.py, so the unified cache stays the
single source of the store-absorb fix, the store-not-ready rule and the
non-cacheable gate, and this file only adds the split. The unified generator
(mk_datacache_dm.py) is the base this script post-processes; the shipped
bitstream is built from this split output (build.sh refuses CACHE=unified).

    python3 src/mk_datacache_split.py [ram_top_blk] [output path]

WHY SPLIT. Measured on a real dhrystone trace (vm/int/trace_dry.py, 16.7M
accesses): a unified 2048-word direct-mapped cache misses 3.36%, while 1024 +
1024 split misses 0.05% on instructions and 0.04% on data -- for the same total
BSRAM. Most of the unified cache's misses are CODE AND DATA EVICTING EACH
OTHER. Splitting also makes each array single-ported for the CPU, which removes
the mixed-port read-during-write hazard that cost this project two vendors'
worth of debugging.

COHERENCE IS THE WHOLE DIFFICULTY. The unified cache gave it away free: a store
that hits updates the very line the fetch port reads. Split caches lose that,
and this OS LOADS CODE AS DATA -- io2 hands words to the CPU, which stores them
and then executes them.

Invalidating the instruction line is NOT sufficient, which the coherence test
in sim/tb_datacache_dm.vhdl demonstrates: the data cache is WRITE-BACK, so the
store sits dirty in the data cache with memory still stale, and invalidating
only sends the next fetch to memory to read the old word again.

So a store that hits an instruction line is instead WRITTEN THROUGH:

    snoop hit  ->  the store goes to MEMORY (the WRITE state) instead of being
                   absorbed, its data line is invalidated so a later load
                   refetches, and the instruction line is invalidated ONLY
                   ONCE THE MEMORY WRITE IS ACKNOWLEDGED.

That last ordering point is the subtle one. Invalidating the instruction line
early opens a window in which the fetch port could refill it from memory that
has not been updated yet -- reinstating the stale word. Invalidating on the ack
closes it: until then the instruction cache holds the old line, and afterwards
memory is authoritative.

It costs nothing in practice: snoop hits were measured at 13 in 16.7M accesses.
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOP_BLK = sys.argv[1] if len(sys.argv) > 1 else '31'
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, 'DataCacheFM_split.vhdl')

import tempfile
tmp = os.path.join(tempfile.gettempdir(), 'unified_for_split_%d.vhdl' % os.getpid())
subprocess.run([sys.executable, os.path.join(HERE, 'mk_datacache_dm.py'),
                TOP_BLK, tmp], check=True, stdout=subprocess.DEVNULL)
s = open(tmp).read()


def sub(old, new):
    global s
    assert s.count(old) == 1, 'pattern not found exactly once:\n%s' % old[:200]
    s = s.replace(old, new)


# ---------------------------------------------------------------- signals
sub("    signal store_ok0   : std_logic;",
    """    -- ---- SPLIT-CACHE COHERENCE ----------------------------------------
    -- snoop_do is the INSTRUCTION tag at the address port 0 is working on,
    -- read through the instruction array's spare port. snoop_hit means a store
    -- is about to overwrite a word the fetch side has cached.
    signal snoop_do    : std_logic_vector(31 downto 0);
    signal snoop_hit   : std_logic;
    signal snoop_wr    : std_logic;   -- clear that instruction line NOW
    signal snoop_pend  : std_logic;   -- ...once the memory write is acked
    signal snoop_di    : std_logic_vector(31 downto 0);

    -- The other half of coherence: an instruction refill looks in the DATA
    -- cache first. The booter stores the OS image long before any of it is
    -- fetched, so those stores are never snooped (nothing is in the
    -- instruction cache yet to snoop against) and the new code sits DIRTY in
    -- the data cache while memory holds the old word. Without this the first
    -- fetch of freshly loaded code reads memory and gets the stale value --
    -- which on hardware is "Loaded OK" and then silence.
    signal dsnoop_keys : std_logic_vector(31 downto 0);
    signal dsnoop_data : std_logic_vector(31 downto 0);
    signal dsnoop_hit  : std_logic;

    signal store_ok0   : std_logic;""")

# ------------------------------------------------------------- the arrays
sub("""    cache_keys : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0key,
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
            di0   => di0_keys,
            di1   => di1_keys,
            do0   => do0_keys,
            do1   => do1_keys);""",
    """    -- DATA tags. Port 1 idle: the fetch side has its own array now, so this
    -- port is single-ported for the CPU and the mixed-port read-during-write
    -- hazard cannot arise on it at all.
    keys_d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0key,
\t    we1   => '0',
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
            di0   => di0_keys,
            di1   => di1_keys,
            do0   => do0_keys,
            do1   => dsnoop_keys);

    -- INSTRUCTION tags. Port 1 serves the fetch unit. Port 0 is the snoop: it
    -- reads at cache_hash0 every cycle -- the same address port 0 is working
    -- on -- so by the CACHE state the tag is already available and the FSM can
    -- decide before the store retires. It also does the invalidating write.
    keys_i : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => snoop_wr,
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
            di0   => snoop_di,
            di1   => di1_keys,
            do0   => snoop_do,
            do1   => do1_keys);""")

sub("""    cache_data : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0dat,
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => do0_data,
\t    do1   => do1_data);""",
    """    data_d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0dat,
\t    we1   => '0',
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => do0_data,
\t    do1   => dsnoop_data);

    data_i : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '0',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => open,
\t    do1   => do1_data);

    -- ---- the snoop ------------------------------------------------------
    -- A store about to overwrite a word the fetch side holds. The tag compare
    -- is not optional: invalidating by index alone was measured to take
    -- instruction misses from 0.05% to 3.12%, which is the whole benefit.
    snoop_hit <= '1' when a0_write1 = '1' and rd0_state = CACHE
                          and snoop_do(cache_valid) = '1'
                          and snoop_do(cache_key) = di0_keys(cache_key)
                 else '0';

    -- Clear the instruction line only when the memory write has been ACKED.
    -- Doing it earlier opens a window in which the fetch port could refill the
    -- line from memory that has not been updated yet, reinstating exactly the
    -- stale word this is here to remove.
    snoop_wr <= '1' when snoop_pend = '1' and rd0_state = WRITE
                         and ack_any = '1' else '0';
    snoop_di <= (others => '0');

    -- The data cache holds this instruction line AND has not written it back
    -- yet, so memory is stale and only this copy is right. Same geometry, so
    -- cache_hash1 indexes both arrays and di1_keys is the tag to compare.
    dsnoop_hit <= '1' when dsnoop_keys(cache_valid) = '1'
                           and dsnoop_keys(cache_dirty) = '1'
                           and dsnoop_keys(cache_key) = di1_keys(cache_key)
                  else '0';""")

# ------------------------------------------------- write through on a hit
# The store must go to memory instead of being absorbed, and its data line must
# be invalidated so a later load refetches the value from memory.
sub("""    absorb0 <= '1' when store_ok0 = '1' and""",
    """    -- A snooped store is NOT absorbed: it is written through instead.
    absorb0 <= '0' when snoop_hit = '1' or snoop_pend = '1' else
               '1' when store_ok0 = '1' and""")

sub("""                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then
                    -- only update dirty, valid, key and error
                    rd0_state <= IDLE;
                    do0_rg_error <= not tlb_hit0;""",
    """                elsif snoop_hit = '1' then
                    -- This store overwrites a word the fetch side has cached.
                    -- Send it to MEMORY rather than absorbing it, so that when
                    -- the instruction line is invalidated the refill finds the
                    -- new value. di0_keys(cache_valid) is forced low below, so
                    -- the data line is invalidated in the same cycle and a
                    -- later load refetches too.
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_in := true;
                    wr := true;
                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then
                    -- only update dirty, valid, key and error
                    rd0_state <= IDLE;
                    do0_rg_error <= not tlb_hit0;""")

# An instruction refill served from the data cache: complete immediately, and
# allocate the DIRTY word rather than what memory would have returned.
sub("""                elsif do1_keys(cache_dirty) = '1' and cache_en1 = '1' then
                    rd1_state <= FLUSH;""",
    """                elsif dsnoop_hit = '1' and cache_en1 = '1'
                       and do1_keys(cache_dirty) = '0' then
                    -- Served from the data cache. No bus cycle at all: the
                    -- word is already beside us, and going to memory would
                    -- return the stale one.
                    rd1_state <= IDLE;
                    do1_rg_data <= dsnoop_data;
                    do1_rg_error <= '0';
                elsif do1_keys(cache_dirty) = '1' and cache_en1 = '1' then
                    rd1_state <= FLUSH;""")

sub("""    di1_data <= dat_i;""",
    """    -- Refill data: from the data cache when it has the only current copy,
    -- otherwise from memory.
    di1_data <= dsnoop_data when dsnoop_hit = '1' and rd1_state = CACHE
                else dat_i;""")

sub("""    we1 <= ack_any and cache_en1 when rd1_state = READ else '0';""",
    """    we1 <= ack_any and cache_en1 when rd1_state = READ else
           dsnoop_hit and cache_en1 when rd1_state = CACHE
                                         and cache_hit1 = '0'
                                         and do1_keys(cache_dirty) = '0'
           else '0';""")

sub("""    di1_keys(cache_valid) <= ack_i;""",
    """    di1_keys(cache_valid) <= ack_i when rd1_state = READ else '1';""")

sub("""    di0_keys(cache_valid) <= ack_i when rd0_state = READ else tlb_hit0 and cache_en0 and a0_write1;""",
    """    -- A snooped store invalidates its own data line as well: the value is
    -- going to memory, so nothing may keep a copy that a later load could
    -- serve instead.
    di0_keys(cache_valid) <= ack_i when rd0_state = READ else
                             '0' when snoop_hit = '1' else
                             tlb_hit0 and cache_en0 and a0_write1;""")

# remember, across the WRITE state, that this store needs the invalidate
sub("""            d0_ready1 <= d0_ready_i;""",
    """            d0_ready1 <= d0_ready_i;

            -- Latched because snoop_hit is only true in CACHE, while the
            -- invalidating write happens later, on the memory write's ack.
            if reset = '1' then
                snoop_pend <= '0';
            elsif snoop_hit = '1' then
                snoop_pend <= '1';
            elsif snoop_wr = '1' then
                snoop_pend <= '0';
            end if;""")

s = s.replace('-- TANG NANO 9K FORK of ../../../vm/vhdl/5.0/cpu/DataCacheFM.vhdl -- direct-mapped,',
              '''-- SPLIT INSTRUCTION/DATA CACHE -- generated by src/mk_datacache_split.py
-- from the unified fork below. See that script for why the split exists and
-- how coherence is maintained (write through on a snoop hit).
--
-- TANG NANO 9K FORK of ../../../vm/vhdl/5.0/cpu/DataCacheFM.vhdl -- direct-mapped,''', 1)

# ICACHE_OFF=1 (build.sh CACHE=off): the fetch port never caches either. The
# ram_top_blk gate covers the DATA port only, so CACHE_TOP=0 alone still left
# every instruction fetch cached -- not the "nothing cacheable" it was taken
# for in the bisection of ROADMAP direction 4 q. 6.
if os.environ.get('ICACHE_OFF'):
    sub("    cache_en1 <= tlb_off or (tlb_hit1 and tlb_data1(tlb_tag_ce));",
        "    cache_en1 <= '0';   -- ICACHE_OFF: a bisection build, never shipped")

# NOABSORB=1 (build.sh CACHE=noabsorb): a store is never absorbed into the data
# cache, so no line can ever be dirty and the FLUSH (write-back) path can never
# run -- a bisection build for ROADMAP direction 4 q. 6 (is a write-back to a
# wrong address what corrupts the 20K's memory?).
if os.environ.get('NOABSORB'):
    sub("""    store_ok0 <= '1' when a0_write1 = '1' and tlb_hit0 = '1' and cache_en0 = '1'
                 else '0';""",
        """    store_ok0 <= '0';   -- NOABSORB: a bisection build, never shipped""")

# THE FLUSH/SNOOP DEFECT of the write-back mode. A store that snoop-hits an
# instruction line while its victim is dirty takes the FLUSH branch first (the
# snoop set its key invalid); after the flush the stock code absorbed it into
# that invalid line and the store was lost. With snoop_pend up, a store leaving
# FLUSH goes to WRITE instead: written through, and the instruction line is
# invalidated on that write's ack, as for a snooped store from CACHE.
sub("""                if ack_any = '0' then
                    wr := true;
                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then""",
    """                if ack_any = '0' then
                    wr := true;
                elsif a0_write1 = '1' and snoop_pend = '1' then
                    -- snooped store with a dirty victim: through, never absorbed
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_in := true;
                    wr := true;
                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then""")

# WRITETHROUGH=1 (build.sh CACHE=wt): with the TLB off, stores are never
# absorbed -- written through, invalidating their line. The mode every boot
# sim ran before 2026-10-26 and the first fix proven on silicon that day
# (13.9K dhrystones against 22.9K for write-back). A fallback, never the
# shipped default once write-back passed the unit test, the boot sim and the
# silicon pair tests.
if os.environ.get('WRITETHROUGH'):
    sub("""    store_ok0 <= '1' when a0_write1 = '1' and tlb_hit0 = '1' and cache_en0 = '1'
                 else '0';""",
        """    store_ok0 <= '1' when a0_write1 = '1' and tlb_hit0 = '1' and cache_en0 = '1'
                          and tlb_off = '0'
                 else '0';""")
    old_br = """                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then"""
    new_br = """                elsif a0_write1 = '1' and (tlb_hit0 = '0' or (cache_en0 = '1' and tlb_off = '0')) then"""
    assert s.count(old_br) == 2, s.count(old_br)
    s = s.replace(old_br, new_br)
    sub("""                             tlb_hit0 and cache_en0 and a0_write1;""",
        """                             tlb_hit0 and cache_en0 and a0_write1 and not tlb_off;""")


# ------------------------------------------------------------ DWAYS=2
# THE DATA SIDE'S SECOND WAY (2026-11-28, ROADMAP direction 6). Measured on the
# board (src/perf_ctr.vhdl) a DOOM frame waits 15 % of its cycles for the SDRAM;
# vm/int/tools/cachemodel20k_v2.c, calibrated against those counters, gives a
# second 2048-word data way -9 K misses a frame (-2.9 % of the frame). One tag
# RAM and one data RAM PER WAY, as in the OneChipBook's silicon-proven 2-way
# cache: an allocation writes only its own way's arrays, with no read-modify-
# write of the other's tag. Replacement is the OneChipBook's too: an invalid way
# first, else one global round-robin bit -- not LRU, which would write a tag on
# every hit. The state machine is the direct-mapped one, untouched: in CACHE the
# "selected way" is the HIT way on a hit and the VICTIM on a miss, and every use
# of do0_keys / do0_data (the dirty test, the flush address and data, the read
# data) is a use of that way -- on a hit it reads the hit line, on a miss it
# flushes the victim. The way is LATCHED at the CACHE edge for the FLUSH and
# READ that follow, so that the choice cannot depend on what a block RAM shows
# in the cycle after its own write (old or new data: a vendor's read-during-
# write mode). With this state machine the rewritten victim tag would point to
# the same way anyway (invalid on a read miss, the store's own tag on a store
# miss) -- the random test's mutation without the latch passes, which is how
# that was found; the latch stays as the cheap independence from the RAM
# primitive's timing. The instruction refill's look into the data
# cache (dsnoop) checks both ways. The instruction side stays direct-mapped.
# WAY PREDICTION. The first 2-way build failed timing (39.2 MHz against 46.3):
# the read data went to the CPU through the tag compare and the way select,
# and the CPU uses a loaded word in the same cycle (a jump target, into the PC
# and fetch-address adders) -- 8 ns more on that path. So the read data now
# takes the way a per-set MRU bit names (its own block RAM, read with the
# data: one LUT level after the RAM, as in the direct-mapped cache), and
# cache_ready0 is "hit in the PREDICTED way". A load that hits the other way
# (mispred0) gets one more CACHE cycle -- the RAMs re-read at the same address,
# the data taken from the way that hit (ovr), the MRU bit corrected, and the
# tag write that CACHE does whenever it is not ready SUPPRESSED (it would
# invalidate the line). Every allocation and store makes its way the MRU.
# sim/run_cache_checks.sh runs sim/tb_datacache_rand.vhdl on both geometries
# with negative controls for each of these points.
assert not (os.environ.get('FASTST', '0') == '1' and os.environ.get('DWAYS', '1') != '2'), \
    'FASTST=1 (one-cycle stores) is built on the 2-way data side: DWAYS=2'
if os.environ.get('DWAYS', '1') == '2':
    sub("""    signal dsnoop_hit  : std_logic;""",
        """    signal dsnoop_hit  : std_logic;

    -- ---- THE DATA SIDE'S SECOND WAY (DWAYS=2, see mk_datacache_split.py) ---
    signal do0_keys_w0, do0_keys_w1 : std_logic_vector(31 downto 0);
    signal do0_data_w0, do0_data_w1 : std_logic_vector(31 downto 0);
    signal ds_keys_w0, ds_keys_w1   : std_logic_vector(31 downto 0);
    signal ds_data_w0, ds_data_w1   : std_logic_vector(31 downto 0);
    signal hit0_w, ds_hit_w         : std_logic_vector(1 downto 0);
    signal we0key_w, we0dat_w       : std_logic_vector(1 downto 0);
    signal vic_c   : std_logic;          -- the victim a miss would take now
    signal sel0    : std_logic;          -- in CACHE: the hit way, else the victim
    signal way0    : std_logic;          -- the way port 0 writes
    signal vic0    : std_logic := '0';   -- sel0 latched at the CACHE edge
    signal rr      : std_logic := '0';   -- round-robin
    -- way prediction
    signal mru_do, mru_di : std_logic_vector(0 downto 0);
    signal mru_we  : std_logic;
    signal dsel    : std_logic;          -- the way the read data comes from
    signal ovr     : std_logic := '0';   -- the cycle after a misprediction...
    signal ovr_way : std_logic := '0';   -- ...takes the way that hit
    signal hit_sel0, mispred0 : std_logic;
    signal do0_data_fast : std_logic_vector(31 downto 0);""")
    old_keys = """    keys_d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0key,
\t    we1   => '0',
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
            di0   => di0_keys,
            di1   => di1_keys,
            do0   => do0_keys,
            do1   => dsnoop_keys);"""
    FAST = os.environ.get('FASTST', '0') == '1'
    # FASTST: the data arrays' port 0 only READS (cache_hash0) and port 1 takes
    # EVERY data-side write (all of them are at a0_bus1) -- one writer a RAM
    P1 = (lambda w: ("wk1(%d)" % w, "wd1(%d)" % w, "p1_adr", "di0_keys", "di0_data")) if FAST else \
         (lambda w: ("'0'", "'0'", "cache_hash1", "di1_keys", "di1_data"))
    P0K = (lambda w: "'0'") if FAST else (lambda w: "we0key_w(%d)" % w)
    P0D = (lambda w: "'0'") if FAST else (lambda w: "we0dat_w(%d)" % w)
    new_keys = ''
    for w in (0, 1):
        new_keys += """    keys_d%d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => %s,
\t    we1   => %s,
\t    a0    => cache_hash0,
\t    a1    => %s,
            di0   => di0_keys,
            di1   => %s,
            do0   => do0_keys_w%d,
            do1   => ds_keys_w%d);
""" % (w, P0K(w), P1(w)[0], P1(w)[2], P1(w)[3], w, w)
    sub(old_keys, "    -- DATA tags, one array per way (DWAYS=2).\n" + new_keys.rstrip('\n'))
    old_data = """    data_d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => we0dat,
\t    we1   => '0',
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => do0_data,
\t    do1   => dsnoop_data);"""
    new_data = ''
    for w in (0, 1):
        new_data += """    data_d%d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => %s,
\t    we1   => %s,
\t    a0    => cache_hash0,
\t    a1    => %s,
\t    di0   => di0_data,
\t    di1   => %s,
\t    do0   => do0_data_w%d,
\t    do1   => ds_data_w%d);
""" % (w, P0D(w), P1(w)[1], P1(w)[2], P1(w)[4], w, w)
    new_data += """
    -- the way prediction: one bit a set, read with the data (DWAYS=2)
    mru_d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 1)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '0',
\t    we0   => mru_we,
\t    we1   => '0',
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => mru_di,
\t    di1   => mru_di,
\t    do0   => mru_do,
\t    do1   => open);
"""
    sub(old_data, new_data.rstrip('\n'))
    sub("""    dsnoop_hit <= '1' when dsnoop_keys(cache_valid) = '1'
                           and dsnoop_keys(cache_dirty) = '1'
                           and dsnoop_keys(cache_key) = di1_keys(cache_key)
                  else '0';""",
        """    -- (two ways: the refill takes the word from whichever way holds it dirty)
    ds_hit_w(0) <= '1' when ds_keys_w0(cache_valid) = '1' and ds_keys_w0(cache_dirty) = '1'
                            and ds_keys_w0(cache_key) = di1_keys(cache_key) else '0';
    ds_hit_w(1) <= '1' when ds_keys_w1(cache_valid) = '1' and ds_keys_w1(cache_dirty) = '1'
                            and ds_keys_w1(cache_key) = di1_keys(cache_key) else '0';
    dsnoop_hit  <= ds_hit_w(0) or ds_hit_w(1);
    dsnoop_data <= ds_data_w1 when ds_hit_w(1) = '1' else ds_data_w0;
    dsnoop_keys <= (others => '0');      -- unused with two ways""")
    sub("""    cache_hit0 <= cache_en0 and do0_keys(cache_valid) when do0_keys(cache_key) = di0_keys(cache_key) else '0';""",
        """    -- two ways: hit in either; the selected way is the hit one, or the victim
    -- (an invalid way first, else the round-robin bit) -- and do0_keys /
    -- do0_data, which the state machine reads, are that way's
    hit0_w(0) <= cache_en0 and do0_keys_w0(cache_valid) when do0_keys_w0(cache_key) = di0_keys(cache_key) else '0';
    hit0_w(1) <= cache_en0 and do0_keys_w1(cache_valid) when do0_keys_w1(cache_key) = di0_keys(cache_key) else '0';
    cache_hit0 <= hit0_w(0) or hit0_w(1);
    vic_c <= '0' when do0_keys_w0(cache_valid) /= '1' else
             '1' when do0_keys_w1(cache_valid) /= '1' else rr;
    sel0  <= '1' when hit0_w(1) = '1' else '0' when hit0_w(0) = '1' else vic_c;
    do0_keys <= do0_keys_w1 when sel0 = '1' else do0_keys_w0;
    do0_data <= do0_data_w1 when sel0 = '1' else do0_data_w0;
    -- every write goes to exactly one way: the selected one in CACHE, the
    -- latched one after it
    way0 <= sel0 when rd0_state = CACHE else vic0;
    we0key_w(0) <= we0key and not way0;
    we0key_w(1) <= we0key and way0;
    we0dat_w(0) <= we0dat and not way0;
    we0dat_w(1) <= we0dat and way0;
    -- WAY PREDICTION: the CPU's read data and "ready" use the predicted way
    -- (see the generator); a load that hit the other way is mispred0
    dsel <= ovr_way when ovr = '1' else mru_do(0);
    -- the CPU's read data takes the MRU bit ALONE (it comes with the data: one
    -- LUT after the RAMs); the cycle after a misprediction reads do0_rg_data,
    -- loaded in the mispredicted cycle from the way that hit (timing headroom,
    -- 2026-11-29: the ovr mux in front of this one was a LUT level on the
    -- critical path, RAM -> z_bus -> the next address / the S check / stall)
    do0_data_fast <= do0_data_w1 when mru_do(0) = '1' else do0_data_w0;
    hit_sel0 <= hit0_w(1) when dsel = '1' else hit0_w(0);
    mispred0 <= '1' when rd0_state = CACHE and a0_write1 = '0' and cache_hit0 = '1'
                         and hit_sel0 /= '1' else '0';
    mru_we <= '1' when mispred0 = '1' or (we0key = '1' and di0_keys(cache_valid) = '1') else '0';
    mru_di(0) <= way0;
    dbg_mispred <= mispred0;                      -- perf_ctr bank 1 (direction 8 phase 0)""")
    sub("""    cache_ready0 <= cache_hit0 and not a0_write1;""",
        """    cache_ready0 <= hit_sel0 and not a0_write1;   -- DWAYS=2: a hit in the PREDICTED way""")
    sub("""    we0key <= not d0_ready_i when rd0_state = CACHE else we0;""",
        """    -- (DWAYS=2: not in a mispredicted cycle -- that would invalidate the line)
    we0key <= (not d0_ready_i and not mispred0) when rd0_state = CACHE else we0;""")
    sub("""    d0_out <= do0_data when rd0_state = CACHE else do0_rg_data;""",
        """    -- (ovr: the corrected word is in do0_rg_data; the select is registered)
    d0_out <= do0_data_fast when rd0_state = CACHE and ovr = '0' else do0_rg_data;""")
    sub("""                if cache_ready0 = '1' then
                    do0_rg_data <= do0_data;""",
        """                if cache_ready0 = '1' then
                    if ovr = '0' then             -- (ovr: do0_rg_data holds it already)
                        do0_rg_data <= do0_data_fast;
                    end if;""")
    sub("""                elsif tlb_hit0 = '0' then
                    do0_rg_error <= '1';
                    rd0_state <= IDLE;""",
        """                elsif tlb_hit0 = '0' then
                    do0_rg_error <= '1';
                    rd0_state <= IDLE;
                elsif mispred0 = '1' then
                    -- DWAYS=2: a load that hit the way NOT predicted. One more
                    -- CACHE cycle: the RAMs are re-read at the same address
                    -- (cache_hash0 holds a0_bus1 while not ready), the data
                    -- comes from the way that hit (ovr), the MRU bit is fixed;
                    -- the word itself is latched now, from the way that hit
                    do0_rg_data <= do0_data;""")
    sub("""            d0_ready1 <= d0_ready_i;
""",
        """            d0_ready1 <= d0_ready_i;

            -- THE SECOND WAY: the way a miss decided on is held for the FLUSH
            -- and READ that follow (independent of what the RAM shows in the
            -- cycle after its own CACHE-edge write -- see the generator), and
            -- the round-robin bit moves on every miss that chose between two
            -- valid lines
            if reset = '1' then
                vic0 <= '0'; rr <= '0';
            elsif rd0_state = CACHE then
                vic0 <= sel0;
                if cache_hit0 = '0' and do0_keys_w0(cache_valid) = '1'
                   and do0_keys_w1(cache_valid) = '1' then
                    rr <= not rr;
                end if;
            end if;
            -- way prediction: the cycle after a misprediction uses the way
            -- that hit
            if reset = '1' then
                ovr <= '0'; ovr_way <= '0';
            elsif mispred0 = '1' then
                ovr <= '1'; ovr_way <= sel0;
            else
                ovr <= '0';
            end if;
""")
    # synthesis-off: a line is never in both ways
    sub("""            assert not (rd and wr) severity failure;""",
        """            assert not (rd and wr) severity failure;
            assert not (rd0_state = CACHE and hit0_w = "11")
                report "two-way data cache: a line in BOTH ways" severity failure;
            assert not (ovr = '1' and rd0_state = CACHE and hit_sel0 /= '1')
                report "way prediction: the corrected way did not hit" severity failure;""")
    if FAST:
        # ONE-CYCLE STORES (FASTST=1, 2026-11-28). A store used to stall one
        # cycle in CACHE in every case ("A STORE IS NEVER READY IN THE CACHE
        # CYCLE", above): the absorbing write used port 0 at a0_bus1, so the
        # index could not move on to the next access. Now a store that HITS
        # THE PREDICTED WAY -- cacheable, not snooped (the snoop compare runs
        # beside the hit compare) -- is ready in CACHE like a load, and its tag
        # and data are written through the data arrays' PORT 1 at a0_bus1
        # while port 0 already serves the next access; a next access to the
        # same word gets the write through the RAM wrapper's mixed-port
        # forwarding. Every other store keeps the stalled path (other way,
        # miss, snooped, uncached). Port 1 used to read the instruction side's
        # index for dsnoop (an instruction refill looking in the data cache)
        # at cache_hash1 -- combinational, from the fetch unit; now its address
        # is the store's a0_bus1 or the instruction side's a1_bus1, both
        # registered, and dsnoop counts only when port 1 read a1_bus1 last
        # cycle and a1_bus1 has not moved (ds_ok): an instruction MISS waits
        # one cycle for it (~6 K a frame), and never decides on a stale look.
        # ONE WRITER A RAM: the first build wrote the fast stores through port 1
        # and everything else through port 0; it passed every simulation and did
        # not boot on the board, while the same build without the fast
        # completion booted -- so now port 0 only reads and port 1 takes EVERY
        # data-side write (all at a0_bus1): no true-dual-port write template,
        # whose synthesis is the suspect. Port 1 follows a0_bus1 whenever the
        # data side is not IDLE (p1_d); an instruction miss stalls the CPU, so
        # the data side reaches IDLE within a cycle or two and dsnoop follows.
        sub("""    signal rr      : std_logic := '0';   -- round-robin""",
            """    signal rr      : std_logic := '0';   -- round-robin
    -- one-cycle stores (FASTST=1)
    signal p1_store : std_logic;          -- a store is in CACHE: port 1 is the store's
    signal p1_adr   : std_logic_vector(va_cache_hash);
    signal fast0    : std_logic;          -- this store completes in CACHE, through port 1
    signal st1_we   : std_logic_vector(1 downto 0);
    signal wk1, wd1 : std_logic_vector(1 downto 0);   -- port 1's write enables (every write)
    signal p1_d     : std_logic;          -- the data side is busy: port 1 is at a0_bus1
    signal ds_ok    : std_logic := '0';   -- dsnoop: port 1 read a1_bus1, unchanged since""")
        sub("""    cache_ready0 <= hit_sel0 and not a0_write1;   -- DWAYS=2: a hit in the PREDICTED way""",
            """    -- DWAYS=2: a hit in the PREDICTED way; FASTST: a store too, if it can be
    -- absorbed through port 1 now (cacheable, not snooped)
    cache_ready0 <= hit_sel0 and (not a0_write1 or
                                  (store_ok0 and not snoop_hit and not snoop_pend));
    p1_store <= '1' when rd0_state = CACHE and a0_write1 = '1' else '0';
    -- every data-side write is at a0_bus1 and happens outside IDLE: port 1
    -- follows a0_bus1 whenever the data side is busy, a1_bus1 (dsnoop) else
    p1_d     <= '1' when rd0_state /= IDLE else '0';
    p1_adr   <= a0_bus1(va_cache_hash) when p1_d = '1' else a1_bus1(va_cache_hash);
    fast0    <= '1' when rd0_state = CACHE and a0_write1 = '1' and cache_ready0 = '1' else '0';
    st1_we(0) <= fast0 and not dsel;      -- the predicted way is the way that hit
    st1_we(1) <= fast0 and dsel;
    wk1(0) <= we0key_w(0) or st1_we(0);
    wk1(1) <= we0key_w(1) or st1_we(1);
    wd1(0) <= we0dat_w(0) or st1_we(0);
    wd1(1) <= we0dat_w(1) or st1_we(1);""")
        sub("""    we0dat <= we0 or absorb0;""",
            """    we0dat <= we0 or (absorb0 and not fast0);    -- FASTST: a fast store writes port 1""")
        sub("""    dsnoop_hit  <= ds_hit_w(0) or ds_hit_w(1);""",
            """    dsnoop_hit  <= (ds_hit_w(0) or ds_hit_w(1)) and ds_ok;   -- FASTST: only a valid look""")
        sub("""                elsif rd or wr or collision = '1' then
                    null;""",
            """                elsif rd or wr or collision = '1' or ds_ok = '0' then
                    -- (FASTST: an instruction miss waits for a valid dsnoop)
                    null;""")
        sub("""            -- way prediction: the cycle after a misprediction uses the way
            -- that hit""",
            """            -- FASTST: port 1 read a1_bus1 in this cycle and a1_bus1 stays: next
            -- cycle's dsnoop is about the instruction side's word
            if reset = '1' then
                ds_ok <= '0';
            elsif p1_d = '0' and not (stall = '0' and a1_read = '1') then
                ds_ok <= '1';
            else
                ds_ok <= '0';
            end if;
            -- way prediction: the cycle after a misprediction uses the way
            -- that hit""")
        s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE, DATA SIDE 2-WAY (DWAYS=2)',
                      '-- SPLIT INSTRUCTION/DATA CACHE, DATA SIDE 2-WAY (DWAYS=2), ONE-CYCLE STORES (FASTST=1)', 1)
        # FASTST_BISECT=nofast (a silicon bisection build, never shipped): every
        # FASTST change but the fast completion itself -- stores stall as before,
        # port 1 still follows p1_adr, dsnoop still waits for ds_ok
        if os.environ.get('FASTST_BISECT') == 'nofast':
            sub("""    cache_ready0 <= hit_sel0 and (not a0_write1 or
                                  (store_ok0 and not snoop_hit and not snoop_pend));""",
                """    cache_ready0 <= hit_sel0 and not a0_write1;   -- FASTST_BISECT=nofast""")
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE -- generated by src/mk_datacache_split.py',
                  '-- SPLIT INSTRUCTION/DATA CACHE, DATA SIDE 2-WAY (DWAYS=2) -- generated by src/mk_datacache_split.py', 1)


# ------------------------------------------------------------ BYTEST=1
# THE BYTE STORE (2026-11-29, ROADMAP direction 6). The 20K's core has a byte
# store micro-op (mem_wbyte in Kronos.mkas, register code 30 in DataStorage.vhdl):
# a0_write with a0_byte = '1' writes d0_in's LOW BYTE into byte a0_lane of the
# word at a0_bus. DOOM's drawers used to read the destination word, merge the
# pixel in with alu_sxb and write it back -- 3 or 4 micro-instructions where
# this is one. bw_ok tells the core (flag code 7) that this cache can; every
# other cache says '0' and the microcode keeps its read-merge-write loops.
# The data arrays become FOUR BYTE LANES a way (2048 x 8 each: one BSRAM a lane,
# the same count as 2048 x 32), so a store that HITS writes its lane alone, with
# no read-modify-write inside the cache -- through port 1, fast (the predicted
# way) or in the slow CACHE cycle (the other way), as a word store does; each
# lane RAM forwards its own write to a port-0 read of the same word.
# A byte store that MISSES has no line to merge into, so it reads its word first
# -- the load's path (FLUSH a dirty victim, READ), and the fill writes memory's
# word with the byte in it, marked DIRTY. Where the word must not be cached --
# not cacheable (cache_en0 = '0': I/O, above RAM_TOP) or snooped (snoop_pend:
# the fetch side holds it, so the store is written through) -- the READ does not
# allocate (rmw0) and is followed by a WRITE of memory's word with the byte
# merged in. A snooped byte store that HITS writes its line's word with the byte
# merged (bmerge_d) through, as a snooped word store writes its own word.
# sim/run_cache_checks.sh: the random test with byte stores (BYTES) and the
# negative controls; onechipbook/sim/dcol/run_dcol.sh CORE=20k runs the
# drawers on the 20K core.
BYTEST = os.environ.get('BYTEST', '0') == '1'
assert not BYTEST or (os.environ.get('DWAYS', '1') == '2' and os.environ.get('FASTST', '0') == '1'), \
    'BYTEST=1 (byte stores) is built on the one-cycle-store 2-way data side: DWAYS=2 FASTST=1'
# every geometry has the ports (the 20K's DataStorage connects them) and says
# whether it does byte stores
sub("""\ta0_write: in std_logic;
""", """\ta0_write: in std_logic;
\td0_hold : out std_logic_vector(31 downto 0);        -- the latched read word (the core's S check)
\ta0_byte : in std_logic := '0';                      -- with a0_write: a BYTE store...
\ta0_lane : in std_logic_vector(1 downto 0) := "00";  -- ...of this byte of the word
\tbw_ok   : out std_logic;                            -- '1': this cache does byte stores
""")
sub("""    lock_o <= '0'; -- TODO: implement 'lock_o'
""", """    lock_o <= '0'; -- TODO: implement 'lock_o'
    -- the read word as latched: the cycle after a load completes, d0_out shows
    -- this (the state is IDLE then); the core's S check compares it there, so
    -- that no path runs from the block RAMs into the compare (2026-11-29)
    d0_hold <= do0_rg_data;
    bw_ok <= '%s';%s
""" % (('1', '                         -- BYTEST: the byte store (see the generator)') if BYTEST else
       ('0', '                         -- no byte stores: the microcode reads, merges, writes')))
if BYTEST:
    sub("""    signal ds_ok    : std_logic := '0';   -- dsnoop: port 1 read a1_bus1, unchanged since""",
        """    signal ds_ok    : std_logic := '0';   -- dsnoop: port 1 read a1_bus1, unchanged since
    -- the byte store (BYTEST=1)
    signal a0_byte1 : std_logic := '0';   -- the store in progress is a byte store...
    signal a0_lane1 : std_logic_vector(1 downto 0) := "00";   -- ...of this byte
    signal bst1     : std_logic;          -- a byte store is in progress
    signal rmw0     : std_logic;          -- ...and reads memory only to merge and write it back
    signal lane_we  : std_logic_vector(3 downto 0);   -- the lanes a data write may change
    signal wdl0, wdl1 : std_logic_vector(3 downto 0); -- port 1's write enables, a lane each
    signal bmerge_m, bmerge_d : std_logic_vector(31 downto 0);  -- the byte in memory's / the line's word""")
    for w in (0, 1):
        old = """    data_d%d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => wd1(%d),
\t    a0    => cache_hash0,
\t    a1    => p1_adr,
\t    di0   => di0_data,
\t    di1   => di0_data,
\t    do0   => do0_data_w%d,
\t    do1   => ds_data_w%d);
""" % (w, w, w, w)
        new = "    -- BYTEST: way %d's data in four byte lanes, port 1 writing each alone\n" % w
        for j in range(4):
            sl = "(%d downto %d)" % (8 * j + 7, 8 * j)
            new += """    data_d%d_b%d : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 8)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => wdl%d(%d),
\t    a0    => cache_hash0,
\t    a1    => p1_adr,
\t    di0   => di0_data%s,
\t    di1   => di0_data%s,
\t    do0   => do0_data_w%d%s,
\t    do1   => ds_data_w%d%s);
""" % (w, j, w, j, sl, sl, w, sl, w, sl)
        sub(old, new)
    sub("""    di0_data <= dat_i when rd0_state = READ else d0_in1;""",
        """    -- BYTEST: a byte store's byte (d0_in1's low byte) goes into lane a0_lane1 --
    -- alone in CACHE (lane_we), over memory's word when its line fills (READ)
    bst1 <= a0_write1 and a0_byte1;
    rmw0 <= bst1 and (not cache_en0 or snoop_pend);
    byte_lanes : for j in 0 to 3 generate
        di0_data(8 * j + 7 downto 8 * j) <=
            d0_in1(7 downto 0) when bst1 = '1' and a0_lane1 = conv_std_logic_vector(j, 2) else
            dat_i(8 * j + 7 downto 8 * j) when rd0_state = READ else
            d0_in1(8 * j + 7 downto 8 * j);
        lane_we(j) <= '0' when bst1 = '1' and rd0_state = CACHE
                               and a0_lane1 /= conv_std_logic_vector(j, 2) else '1';
        wdl0(j) <= wd1(0) and lane_we(j);
        wdl1(j) <= wd1(1) and lane_we(j);
        bmerge_m(8 * j + 7 downto 8 * j) <=
            d0_in1(7 downto 0) when a0_lane1 = conv_std_logic_vector(j, 2) else dat_i(8 * j + 7 downto 8 * j);
        bmerge_d(8 * j + 7 downto 8 * j) <=
            d0_in1(7 downto 0) when a0_lane1 = conv_std_logic_vector(j, 2) else do0_data(8 * j + 7 downto 8 * j);
    end generate;""")
    # a byte store absorbs only into the line it HIT (a miss fills first)
    sub("""               '1' when store_ok0 = '1' and
                        ((rd0_state = CACHE and (cache_hit0 = '1' or
                                                 do0_keys(cache_dirty) = '0'))
                         or (rd0_state = FLUSH and ack_any = '1'))""",
        """               '1' when store_ok0 = '1' and
                        ((rd0_state = CACHE and (cache_hit0 = '1' or
                                                 (do0_keys(cache_dirty) = '0' and bst1 = '0')))
                         or (rd0_state = FLUSH and ack_any = '1' and bst1 = '0'))""")
    # ...the CACHE-state tag write of a byte store that misses invalidates the
    # victim, as a load's does; its fill makes the line valid and DIRTY
    sub("""                             '0' when snoop_hit = '1' else
                             tlb_hit0 and cache_en0 and a0_write1;""",
        """                             '0' when snoop_hit = '1' else
                             '0' when bst1 = '1' and cache_hit0 = '0' else   -- BYTEST: fills first
                             tlb_hit0 and cache_en0 and a0_write1;""")
    sub("""    di0_keys(cache_dirty) <= '0' when rd0_state = READ else di0_keys(cache_valid);""",
        """    di0_keys(cache_dirty) <= bst1 when rd0_state = READ else di0_keys(cache_valid);   -- BYTEST: a filled byte store is dirty""")
    sub("""    we0 <= ack_any and cache_en0 when rd0_state = READ else '0';""",
        """    we0 <= ack_any and cache_en0 and not rmw0 when rd0_state = READ else '0';   -- BYTEST: rmw0 does not allocate""")
    sub("""                if a0_write = '1' then
                    d0_in1 <= d0_in;
                end if;
                a0_write1 <= a0_write;""",
        """                if a0_write = '1' then
                    d0_in1 <= d0_in;
                    a0_lane1 <= a0_lane;
                end if;
                a0_write1 <= a0_write;
                a0_byte1 <= a0_write and a0_byte;""")
    # the FSM: CACHE -- a byte store that misses reads its word first (after the
    # FLUSH branch above it, for a dirty victim)
    sub("""                elsif snoop_hit = '1' then
                    -- This store overwrites a word the fetch side has cached.""",
        """                elsif bst1 = '1' and cache_hit0 = '0' then
                    -- BYTEST: a byte store with no line to merge into: its word
                    -- from memory first -- the fill merges the byte (cacheable),
                    -- or the READ is only the first half of a read-merge-write
                    -- (rmw0: not cacheable, or snooped)
                    rd0_state <= READ;
                    ae_a0 := true;
                    rd := true;
                elsif snoop_hit = '1' then
                    -- This store overwrites a word the fetch side has cached.""")
    # FLUSH (only ever for a miss): a byte store then reads its word
    sub("""                if ack_any = '0' then
                    wr := true;
                elsif a0_write1 = '1' and snoop_pend = '1' then""",
        """                if ack_any = '0' then
                    wr := true;
                elsif bst1 = '1' then
                    -- BYTEST: a byte store missed: its word next
                    rd0_state <= READ;
                    ae_a0 := true;
                    rd := true;
                elsif a0_write1 = '1' and snoop_pend = '1' then""")
    # READ: the read-merge-write's write
    sub("""            elsif rd0_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd0_state <= IDLE;
                    do0_rg_data <= dat_i;""",
        """            elsif rd0_state = READ then
                if ack_any = '0' then
                    rd := true;
                elsif rmw0 = '1' and err_i = '0' then
                    -- BYTEST: not cached (or snooped): memory's word with the
                    -- byte merged in, back to memory (a snooped one invalidates
                    -- the instruction line on this write's ack)
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_rmw := true;
                    wr := true;
                else
                    rd0_state <= IDLE;
                    do0_rg_data <= dat_i;""")
    sub("""        variable de_in : boolean;
""", """        variable de_in : boolean;
        variable de_rmw : boolean;
""")
    sub("""            de_in := false;
""", """            de_in := false;
            de_rmw := false;
""")
    sub("""            if de_in then
                dat_o <= d0_in1;
            end if;""",
        """            if de_in then
                if bst1 = '1' then
                    dat_o <= bmerge_d;    -- BYTEST: a snooped byte store that hit: its line's word, merged
                else
                    dat_o <= d0_in1;
                end if;
            end if;
            if de_rmw then
                dat_o <= bmerge_m;        -- BYTEST: memory's word, merged
            end if;""")
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE', '-- SPLIT INSTRUCTION/DATA CACHE, BYTE STORES (BYTEST=1)', 1)


# ------------------------------------------------------------ NOTLB=1
# NO TLB (2026-11-29, timing headroom). This OS never turns the TLB on -- it
# never writes rg_base, so `base` stays 0 and the cache always runs tlb_off
# (ROADMAP direction 4 q. 6, 2026-10-26) -- but the TLB's hardware was on the
# critical path: the fetch-address adder f + pc/4 drives the TLB RAM's address
# with its bits 20..12 (va_tlb_hash), and synthesis broke the adder's carry
# chain there into ~10 ns of LUTs (the jump-target path: a loaded word -> PC ->
# fetch address -> a1_bus1), while the TLB RAMs' outputs sat in front of the
# tag compares (tlb_frame0/1). With NOTLB the cache is tlb_off by construction
# -- the two TLB RAMs and every TLB term are gone; a write to rg_tlb or rg_base
# is ignored. Not for an OS that pages.
if os.environ.get('NOTLB', '0') == '1':
    sub("""    tlb_off <= '1' when base = (base'range => '0') else '0';""",
        """    tlb_off <= '1';                       -- NOTLB: the OS never turns the TLB on""")
    for k, lo, hi in (('0', 0, 31), ('1', 32, 63)):
        sub("""    tlb%s : entity work.BlockRam
\tport map (
\t    clock => clock,
\t    en0   => tlb_en,
\t    en1   => a1_stb,
\t    we0   => a0_wtlb,
\t    we1   => '0',
\t    a0    => a0_bus(va_tlb_hash),
\t    a1    => a1_bus(va_tlb_hash),
\t    di0   => tlb_in(%d downto %d),
\t    di1   => (31 downto 0 => '0'),
\t    do0   => tlb_data0(%d downto %d),
\t    do1   => tlb_data1(%d downto %d));""" % (k, hi, lo, hi, lo, hi, lo),
            """    -- NOTLB: no TLB RAM %s
    tlb_data0(%d downto %d) <= (others => '0');
    tlb_data1(%d downto %d) <= (others => '0');""" % (k, hi, lo, hi, lo))
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE', '-- SPLIT INSTRUCTION/DATA CACHE, NO TLB (NOTLB=1)', 1)

# ---------------------------------------------------------------- debug
# DEBUG (2026-11-29, the 54 MHz hang): the two ports' states as an OUTPUT --
# left open by every instantiation that does not look (the core's hang report
# on the 20K reads it). Changes no logic.
sub("\treset   : in std_logic);\nend DataCache;",
    "\treset   : in std_logic;\n"
    "        dbg_st  : out std_logic_vector(7 downto 0));   -- snoop_pend, 0, port 1's state, port 0's\n"
    "end DataCache;")
sub("    signal rd1_state   : STATE_TYPE;",
    "    signal rd1_state   : STATE_TYPE;\n"
    "    signal dbg_s0, dbg_s1 : std_logic_vector(2 downto 0);")
sub("    d1_ready_i <= '1' when rd1_state = IDLE",
    "    with rd0_state select dbg_s0 <= \"000\" when IDLE, \"001\" when CACHE, \"010\" when FLUSH,\n"
    "                                  \"011\" when WRITE, \"100\" when others;\n"
    "    with rd1_state select dbg_s1 <= \"000\" when IDLE, \"001\" when CACHE, \"010\" when FLUSH,\n"
    "                                  \"011\" when WRITE, \"100\" when others;\n"
    "    -- bit 6 (was a constant '0'): the way mispredict, for perf_ctr's bank 1\n"
    "    -- (2026-12-01, direction 8 phase 0); the top level counts rising edges\n"
    "    dbg_st <= snoop_pend & dbg_mispred & dbg_s1 & dbg_s0;\n"
    "    d1_ready_i <= '1' when rd1_state = IDLE")
# DWAYS=1 has no mispred0 signal; name the bit through an alias each flavor sets
sub("    signal dbg_s0, dbg_s1 : std_logic_vector(2 downto 0);",
    "    signal dbg_s0, dbg_s1 : std_logic_vector(2 downto 0);\n"
    "    signal dbg_mispred : std_logic := '0';")

# ------------------------------------------------------------ DCLEAN=1
# THE CLEAN WALK (2026-11-30, DOOM on the panel). A store to the clean register
# (the top level raises clean_req while the bus write to it is on the bus; on
# the 20K, I/O word 058h) does not complete until the cache has written EVERY
# dirty word back to memory: on that store's ack port 0 walks the 2048 sets
# instead of going IDLE, so the CPU, stalled on its store, does nothing
# meanwhile. Afterwards memory holds everything the CPU has stored, so a DMA
# reader -- the GPU's blitter copying DOOM's frame out of the OS's RAM into the
# frame buffer in bursts -- reads current data. (Measured on the card: the
# CPU's own copy, one MOVE, is 15.2 cycles a word = 4.8 ms of every frame.)
#
#   CLN_WAIT  the RAMs read the set at a0_bus1's index (cache_hash0 follows
#             a0_bus1 whenever port 0 is not ready)
#   CLN_CHK   way 0 valid and dirty -> write it back (CLN_WB), else way 1, else
#             the next set (CLN_WAIT), or after the last one IDLE: the store
#             completes. Waits while the fetch side's refill has the bus.
#   CLN_WB    the write; on its ack the way's tag is written through port 1 --
#             the same key (a0_bus1 holds the word's whole address now), valid,
#             NOT dirty -- then CLN_WAIT re-reads the set (port 0 sees port 1's
#             write a cycle later), so way 1 is looked at next.
# Lines stay valid: nothing has to be refetched. 2 clocks a clean set, ~9 a
# dirty word. No path from the CPU's address into the RAMs changes: the walk
# owns a0_bus1, which nothing else loads while the CPU is stalled. The port is
# there in every variant (DataStorage connects it); the walk needs the shipped
# data side: two ways, one-cycle stores (port 1 writes the tags).
sub("\treset   : in std_logic;\n        dbg_st  : out",
    "\treset   : in std_logic;\n"
    "        clean_req : in std_logic := '0';   -- DCLEAN: the store on the bus is to the clean register\n"
    "        clean_ok  : out std_logic;         -- '1': this cache has the walk\n"
    "        dbg_st  : out")
sub("    ack_any <= ack_i or err_i;",
    "    ack_any <= ack_i or err_i;\n"
    "    clean_ok <= '%s';                     -- DCLEAN: the clean walk" % ('1' if os.environ.get('DCLEAN', '0') == '1' else '0'))
if os.environ.get('DCLEAN', '0') == '1':
    assert os.environ.get('DWAYS', '1') == '2' and os.environ.get('FASTST', '0') == '1', \
        'DCLEAN=1 needs DWAYS=2 FASTST=1 (the tags are written through port 1)'
    sub("    type STATE_TYPE is (IDLE, CACHE, FLUSH, WRITE, READ);",
        "    type STATE_TYPE is (IDLE, CACHE, FLUSH, WRITE, READ, CLN_WAIT, CLN_CHK, CLN_WB);")
    sub("    signal rr      : std_logic := '0';   -- round-robin",
        "    signal rr      : std_logic := '0';   -- round-robin\n"
        "    -- the clean walk (DCLEAN=1)\n"
        "    signal cln_d   : std_logic_vector(1 downto 0);   -- way w at the walk's set: valid and dirty\n"
        "    signal cln_way : std_logic := '0';                -- the way being written back\n"
        "    signal cln_wk  : std_logic_vector(1 downto 0);   -- its tag write, the dirty bit cleared\n"
        "    constant CLN_LAST : std_logic_vector(va_cache_hash) := (others => '1');")
    sub("    wk1(0) <= we0key_w(0) or st1_we(0);\n    wk1(1) <= we0key_w(1) or st1_we(1);",
        "    wk1(0) <= we0key_w(0) or st1_we(0) or cln_wk(0);\n"
        "    wk1(1) <= we0key_w(1) or st1_we(1) or cln_wk(1);\n"
        "    -- DCLEAN: the walk's view of the set, and its tag write on the write-back's ack\n"
        "    cln_d(0) <= do0_keys_w0(cache_valid) and do0_keys_w0(cache_dirty);\n"
        "    cln_d(1) <= do0_keys_w1(cache_valid) and do0_keys_w1(cache_dirty);\n"
        "    cln_wk(0) <= '1' when rd0_state = CLN_WB and ack_any = '1' and cln_way = '0' else '0';\n"
        "    cln_wk(1) <= '1' when rd0_state = CLN_WB and ack_any = '1' and cln_way = '1' else '0';")
    sub("    di0_keys(cache_valid) <= ack_i when rd0_state = READ else",
        "    di0_keys(cache_valid) <= '1' when rd0_state = CLN_WB else       -- DCLEAN: still valid...\n"
        "                             ack_i when rd0_state = READ else")
    assert s.count("    di0_keys(cache_dirty) <= ") == 1
    s = s.replace("    di0_keys(cache_dirty) <= ",
                  "    di0_keys(cache_dirty) <= '0' when rd0_state = CLN_WB else     -- DCLEAN: ...and clean\n"
                  "                             ", 1)
    sub("""            elsif rd0_state = WRITE then
                if ack_any = '0' then
                    wr := true;
                else
                    rd0_state <= IDLE;
                    do0_rg_error <= err_i;
                end if;
            end if;
""", """            elsif rd0_state = WRITE then
                if ack_any = '0' then
                    wr := true;
                elsif clean_req = '1' then
                    -- DCLEAN: the store to the clean register -- it completes
                    -- only once every dirty word is in memory (set 0 first)
                    rd0_state <= CLN_WAIT;
                    do0_rg_error <= err_i;
                    a0_bus1 <= (others => '0');
                else
                    rd0_state <= IDLE;
                    do0_rg_error <= err_i;
                end if;
            elsif rd0_state = CLN_WAIT then
                rd0_state <= CLN_CHK;              -- the RAMs read the set now
            elsif rd0_state = CLN_CHK then
                if rd1_state = READ or rd1_state = FLUSH then
                    null;                          -- the fetch side's refill has the bus
                elsif cln_d(0) = '1' then
                    rd0_state <= CLN_WB; cln_way <= '0'; wr := true;
                    adr_o <= do0_keys_w0(cache_key) & a0_bus1(va_cache_hash);
                    dat_o <= do0_data_w0;
                    a0_bus1(va_cache_key) <= do0_keys_w0(cache_key);   -- the tag write's key
                elsif cln_d(1) = '1' then
                    rd0_state <= CLN_WB; cln_way <= '1'; wr := true;
                    adr_o <= do0_keys_w1(cache_key) & a0_bus1(va_cache_hash);
                    dat_o <= do0_data_w1;
                    a0_bus1(va_cache_key) <= do0_keys_w1(cache_key);
                elsif a0_bus1(va_cache_hash) = CLN_LAST then
                    rd0_state <= IDLE;             -- every set clean: the store completes
                else
                    a0_bus1(va_cache_hash) <= a0_bus1(va_cache_hash) + 1;
                    rd0_state <= CLN_WAIT;
                end if;
            elsif rd0_state = CLN_WB then
                if ack_any = '0' then
                    wr := true;
                else
                    rd0_state <= CLN_WAIT;         -- (cln_wk writes the clean tag now) the set again
                end if;
            end if;
""")
    sub('''    with rd0_state select dbg_s0 <= "000" when IDLE, "001" when CACHE, "010" when FLUSH,
                                  "011" when WRITE, "100" when others;''',
        '''    with rd0_state select dbg_s0 <= "000" when IDLE, "001" when CACHE, "010" when FLUSH,
                                  "011" when WRITE, "101" when CLN_WAIT | CLN_CHK | CLN_WB, "100" when others;''')
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE', '-- SPLIT INSTRUCTION/DATA CACHE, CLEAN WALK (DCLEAN=1)', 1)
# IWAYS=2 (build.sh IWAYS=2, direction 8 phase 2 step 4): the instruction
# side becomes TWO-WAY, 1024 sets x 2 ways of one-word lines -- the same 8
# BSRAM as 2048 x 1 (+1 for the LRU bits). Sized on a 64M-access DOOM demo1
# trace (tools/cachemodel20k.c lineage): as built 51K misses per 1M fetched
# words, 1024 x 2 = 26K -- the I side's misses are CONFLICTS, and on silicon
# they are ~20 % of DOOM's frame (89 % of its stall cycles). An XOR-hashed
# index was tried first and bought only 14 %.
# The port-1 FSM is untouched: cache_hit1 / do1_keys / do1_data keep their
# names and become way-muxes. The I tag keeps its own field layout (one more
# index bit moves into the key); its valid bit sits at bit 23 so that bit 22
# -- where the FSM reads the D layout's cache_dirty -- is written ZERO, which
# keeps the port-1 FLUSH arm provably dead (I lines are never dirty, see
# di1_keys(cache_dirty) <= '0').
if os.environ.get('IWAYS', '1') == '2':
    sub("""    signal rr      : std_logic := '0';   -- round-robin""",
        """    signal rr      : std_logic := '0';   -- round-robin

    -- ---- THE INSTRUCTION SIDE'S SECOND WAY (IWAYS=2, see the generator) --
    signal do1_ikeys_w0, do1_ikeys_w1 : std_logic_vector(31 downto 0);
    signal do1_idata_w0, do1_idata_w1 : std_logic_vector(31 downto 0);
    signal isnoop_do_w0, isnoop_do_w1 : std_logic_vector(31 downto 0);
    signal di1_ikeys   : std_logic_vector(31 downto 0);
    signal ihit_w      : std_logic_vector(1 downto 0);
    signal isnp_w      : std_logic_vector(1 downto 0);
    signal iwe1_w      : std_logic_vector(1 downto 0);
    signal isnoop_wr_w : std_logic_vector(1 downto 0);
    signal ihash0, ihash1 : std_logic_vector(icache_hash_bits - 1 downto 0);
    signal icollision  : std_logic;
    signal ivic        : std_logic;      -- the victim a refill would take now
    signal ivic1       : std_logic := '0';   -- ...latched leaving CACHE
    signal iway1       : std_logic;      -- the way a port-1 write targets
    signal snp_way     : std_logic := '0';   -- the way the snoop hit
    signal imru_do, imru_di : std_logic_vector(0 downto 0);
    signal imru_we     : std_logic;
    signal imru_wa     : std_logic_vector(icache_hash_bits - 1 downto 0);
    -- way prediction (the data side's pattern): the fetch is served from the
    -- MRU way; when only the OTHER way holds the line, the port stays in
    -- CACHE one cycle and the override serves it then -- the hit and data
    -- muxes select on a register/RAM bit, never on the tag compare
    signal dsel1       : std_logic;      -- the way this fetch is served from
    signal imis1       : std_logic;      -- predicted way missed, other hit
    signal ovr1        : std_logic := '0';
    signal ovr1_way    : std_logic := '0';""")

    sub("""    constant cache_hash_bits : integer := 11;""",
        """    constant cache_hash_bits : integer := 11;
    -- IWAYS=2: the instruction side's own geometry -- half the sets, two ways
    constant icache_hash_bits : integer := cache_hash_bits - 1;""")

    sub("""    -- Cache entry fields:
    subtype cache_key is integer range va_cache_key'high - va_cache_key'low downto 0;""",
        """    -- IWAYS=2: the instruction side's slices and tag fields
    subtype va_icache_hash is integer range icache_hash_bits - 1 downto 0;
    subtype va_idf is integer range page_offs_bits - 1 downto icache_hash_bits;
    subtype va_icache_key is integer range address_size - 1 downto icache_hash_bits;
    subtype icache_key is integer range va_icache_key'high - va_icache_key'low downto 0;
    constant icache_valid : integer := icache_key'high + 2;   -- bit 23; bit 22
    -- (the D layout's dirty position, still read by the port-1 FSM) stays 0

    -- Cache entry fields:
    subtype cache_key is integer range va_cache_key'high - va_cache_key'low downto 0;""")

    sub("""    keys_i : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => snoop_wr,
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
            di0   => snoop_di,
            di1   => di1_keys,
            do0   => snoop_do,
            do1   => do1_keys);""",
        """    keys_i_w0 : entity work.BlockRam
        generic map (ADDR_W => icache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => isnoop_wr_w(0),
\t    we1   => iwe1_w(0),
\t    a0    => ihash0,
\t    a1    => ihash1,
            di0   => snoop_di,
            di1   => di1_ikeys,
            do0   => isnoop_do_w0,
            do1   => do1_ikeys_w0);

    keys_i_w1 : entity work.BlockRam
        generic map (ADDR_W => icache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => isnoop_wr_w(1),
\t    we1   => iwe1_w(1),
\t    a0    => ihash0,
\t    a1    => ihash1,
            di0   => snoop_di,
            di1   => di1_ikeys,
            do0   => isnoop_do_w1,
            do1   => do1_ikeys_w1);

    -- the way's LRU bit: read beside the tags, written on hits and refills
    -- at the request's (registered) index. A cross-port read-during-write
    -- can only return a stale bit, which only flips a victim choice.
    imru_ram : entity work.BlockRam
        generic map (ADDR_W => icache_hash_bits, DATA_W => 1)
\tport map (
\t    clock => clock,
\t    en0   => '1',
\t    en1   => '1',
\t    we0   => imru_we,
\t    we1   => '0',
\t    a0    => imru_wa,
\t    a1    => ihash1,
            di0   => imru_di,
            di1   => (others => '0'),
            do0   => open,
            do1   => imru_do);""")

    sub("""    data_i : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '0',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => we1,
\t    a0    => cache_hash0,
\t    a1    => cache_hash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => open,
\t    do1   => do1_data);""",
        """    data_i_w0 : entity work.BlockRam
        generic map (ADDR_W => icache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '0',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => iwe1_w(0),
\t    a0    => ihash0,
\t    a1    => ihash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => open,
\t    do1   => do1_idata_w0);

    data_i_w1 : entity work.BlockRam
        generic map (ADDR_W => icache_hash_bits, DATA_W => 32)
\tport map (
\t    clock => clock,
\t    en0   => '0',
\t    en1   => '1',
\t    we0   => '0',
\t    we1   => iwe1_w(1),
\t    a0    => ihash0,
\t    a1    => ihash1,
\t    di0   => di0_data,
\t    di1   => di1_data,
\t    do0   => open,
\t    do1   => do1_idata_w1);""")

    sub("""    snoop_hit <= '1' when a0_write1 = '1' and rd0_state = CACHE
                          and snoop_do(cache_valid) = '1'
                          and snoop_do(cache_key) = di0_keys(cache_key)
                 else '0';""",
        """    -- (IWAYS=2: the store's key gains the index bit that moved into the
    -- instruction tag; the hit way is latched with snoop_pend so the acked
    -- invalidate clears the right tag)
    isnp_w(0) <= '1' when a0_write1 = '1' and rd0_state = CACHE
                          and isnoop_do_w0(icache_valid) = '1'
                          and isnoop_do_w0(icache_key)
                              = (di0_keys(cache_key) & a0_bus1(icache_hash_bits))
                 else '0';
    isnp_w(1) <= '1' when a0_write1 = '1' and rd0_state = CACHE
                          and isnoop_do_w1(icache_valid) = '1'
                          and isnoop_do_w1(icache_key)
                              = (di0_keys(cache_key) & a0_bus1(icache_hash_bits))
                 else '0';
    snoop_hit <= isnp_w(0) or isnp_w(1);""")

    sub("""    snoop_di <= (others => '0');""",
        """    snoop_di <= (others => '0');
    snoop_do <= (others => '0');         -- unused with two instruction ways
    isnoop_wr_w(0) <= snoop_wr and not snp_way;
    isnoop_wr_w(1) <= snoop_wr and snp_way;

    -- the instruction side's own index muxes (one bit narrower), hit way,
    -- victim choice and port-collision gate -- the port-1 FSM reads the
    -- same cache_hit1 / do1_keys / do1_data it always has
    ihash0 <= a0_bus(va_icache_hash) when d0_ready_i = '1' else a0_bus1(va_icache_hash);
    ihash1 <= a1_bus(va_icache_hash) when d1_ready_i = '1' else a1_bus1(va_icache_hash);
    icollision <= collision;             -- ONE term for the hit suppression
    ihit_w(0) <= cache_en1 and do1_ikeys_w0(icache_valid) and not icollision
                 when do1_ikeys_w0(icache_key) = di1_ikeys(icache_key) else '0';
    ihit_w(1) <= cache_en1 and do1_ikeys_w1(icache_valid) and not icollision
                 when do1_ikeys_w1(icache_key) = di1_ikeys(icache_key) else '0';
    dsel1 <= ovr1_way when ovr1 = '1' else imru_do(0);
    do1_keys <= do1_ikeys_w1 when dsel1 = '1' else do1_ikeys_w0;
    do1_data <= do1_idata_w1 when dsel1 = '1' else do1_idata_w0;
    imis1 <= '1' when rd1_state = CACHE and cache_hit1 = '0'
                      and (ihit_w(0) = '1' or ihit_w(1) = '1') else '0';
    ivic <= '0' when do1_ikeys_w0(icache_valid) = '0' else
            '1' when do1_ikeys_w1(icache_valid) = '0' else
            not imru_do(0);
    iway1 <= ivic when rd1_state = CACHE else ivic1;
    iwe1_w(0) <= we1 and not iway1;
    iwe1_w(1) <= we1 and iway1;
    di1_ikeys(icache_key) <= tlb_frame1 & a1_bus1(va_idf);
    di1_ikeys(icache_key'high + 1) <= '0';   -- the D layout's dirty slot
    di1_ikeys(icache_valid) <= ack_i when rd1_state = READ else '1';
    di1_ikeys(31 downto icache_valid + 1) <= (others => '0');
    imru_wa <= a1_bus1(va_icache_hash);
    imru_we <= '1' when (rd1_state = CACHE and cache_hit1 = '1') or we1 = '1' else '0';
    imru_di(0) <= dsel1 when cache_hit1 = '1' else iway1;

    iway_latch : process (clock)
    begin
        if clock'event and clock = '1' then
            if snoop_hit = '1' then
                snp_way <= isnp_w(1);
            end if;
            if rd1_state = CACHE then
                ivic1 <= ivic;
            end if;
            -- exactly one corrected cycle per misprediction
            if imis1 = '1' then
                ovr1 <= '1'; ovr1_way <= not dsel1;
            else
                ovr1 <= '0';
            end if;
        end if;
    end process;""")

    sub("""    cache_hit1 <= cache_en1 and do1_keys(cache_valid) and not collision when do1_keys(cache_key) = di1_keys(cache_key) else '0';""",
        """    cache_hit1 <= ihit_w(1) when dsel1 = '1' else ihit_w(0);   -- IWAYS=2: the predicted way""")

    sub("""                elsif dsnoop_hit = '1' and cache_en1 = '1'
                       and do1_keys(cache_dirty) = '0' then""",
        """                elsif imis1 = '1' then
                    -- IWAYS=2: the OTHER way holds the line; the override
                    -- serves it next cycle -- no refill may start now
                    null;
                elsif dsnoop_hit = '1' and cache_en1 = '1'
                       and do1_keys(cache_dirty) = '0' then""")

    # we1's dsnoop-update arm is concurrent with the FSM: during a
    # mispredicted cycle it must not allocate a line the other way holds
    # (the store snoop makes that case structurally dead -- a dirty D copy
    # means any I copy was invalidated -- but the assert deserves a gate,
    # not an argument)
    sub("""           dsnoop_hit and cache_en1 when rd1_state = CACHE
                                         and cache_hit1 = '0'
                                         and do1_keys(cache_dirty) = '0'
           else '0';""",
        """           dsnoop_hit and cache_en1 and not imis1 when rd1_state = CACHE
                                         and cache_hit1 = '0'
                                         and do1_keys(cache_dirty) = '0'
           else '0';""")

    sub("""            assert not (rd0_state = CACHE and hit0_w = "11")
                report "two-way data cache: a line in BOTH ways" severity failure;""",
        """            assert not (rd0_state = CACHE and hit0_w = "11")
                report "two-way data cache: a line in BOTH ways" severity failure;
            assert not (rd1_state = CACHE and ihit_w = "11")
                report "two-way instruction cache: a line in BOTH ways" severity failure;""")

    sub("""    collision <= '1' when a0_bus1(va_cache_hash) = a1_bus1(va_cache_hash) and
        (rd0_state = CACHE or d0_ready1 = '0') else '0';""",
        """    -- IWAYS=2: the INSTRUCTION side's index slice -- one bit narrower, so
    -- this is the conservative superset. The refill arms and the hit
    -- suppression MUST share one term: with the FSM gating on an 11-bit
    -- compare while the hit was suppressed on 10 bits, a refill could
    -- allocate a line already valid in the other way -- a duplicate, one
    -- copy stale. Direct-mapped survived that by overwriting in place.
    collision <= '1' when a0_bus1(va_icache_hash) = a1_bus1(va_icache_hash) and
        (rd0_state = CACHE or d0_ready1 = '0') else '0';""")

    # the dsnoop-update write never checked collision (in-place overwrite
    # made that safe); with two ways it must not allocate on untrusted tags
    sub("""           dsnoop_hit and cache_en1 and not imis1 when rd1_state = CACHE""",
        """           dsnoop_hit and cache_en1 and not imis1 and not icollision when rd1_state = CACHE""")

    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE',
                  '-- SPLIT INSTRUCTION/DATA CACHE, TWO-WAY INSTRUCTION SIDE (IWAYS=2)', 1)


# ---------------------------------------------------- port-1 delivery strobes
# (2026-12-02, the SDRAM refill path.) The fetch unit now lands words on an
# explicit per-word strobe instead of inferring one word per request from
# d1_ready: d1_vld marks each cycle d1_out carries a word of the CURRENT
# port-1 request, d1_last its final word. A miss's word is served from
# do1_rg_data the cycle AFTER its ack -- the OLD landing timing. (Serving
# dat_i LIVE on the ack cycle was tried 2026-12-02 and cost ~6 MHz: it
# chains the top's dat_i address mux into Decode's dispatch cone.)
# The BURST variant below delivers blen+1 words on a miss, one a cycle.
sub("""	d1_out  : out std_logic_vector(31 downto 0);""",
    """	d1_out  : out std_logic_vector(31 downto 0);
        -- the per-word delivery strobes and the burst request (see the
        -- generator); a1_blen asks for a burst on a port-1 refill, bl_o
        -- carries it to the bus, clamped to the SDRAM row
        a1_blen : in std_logic_vector(1 downto 0) := "00";
        bl_o    : out std_logic_vector(1 downto 0);
        d1_vld  : out std_logic;
        d1_last : out std_logic;""")

sub("""    d1_out <= do1_data when rd1_state = CACHE else do1_rg_data;""",
    """    d1_out <= do1_data when rd1_state = CACHE else do1_rg_data;
    bl_o    <= "00";
    d1_vld  <= '1' when (rd1_state = CACHE and cache_ready1 = '1')
                        or rg1_vld = '1' else '0';
    d1_last <= '1' when (rd1_state = CACHE and cache_ready1 = '1')
                        or (rg1_vld = '1' and rg1_last = '1') else '0';""")

sub("""    signal ack_any     : std_logic;""",
    """    signal ack_any     : std_logic;
    -- the registered delivery strobes: a refill word is served from
    -- do1_rg_data the cycle AFTER its ack, so dat_i never reaches the
    -- fetch combinationally
    signal rg1_vld     : std_logic := '0';
    signal rg1_last    : std_logic := '0';""")

# the defaults sit AHEAD of the rd1 FSM so its serve arms can override
# them: EVERY completed port-1 read must strobe d1_vld exactly once --
# including the serves with no bus cycle (the dsnoop hit and the TLB-miss
# error), which the old level protocol (d1_ready = '1' at IDLE) covered for
# free. Missing those strobes desynced the fetch at the kernel handoff,
# where freshly-loaded driver code is still dirty in the data cache
# (found on silicon 2026-12-03: a one-byte stream slip at a fused literal).
sub("""            if reset = '1' then
                rd1_state <= IDLE;
                do1_rg_error <= '0';
            elsif rd1_state = IDLE then""",
    """            rg1_vld <= '0'; rg1_last <= '0';
            if reset = '1' then
                rd1_state <= IDLE;
                do1_rg_error <= '0';
            elsif rd1_state = IDLE then""")

sub("""                elsif tlb_hit1 = '0' then
                    do1_rg_error <= '1';
                    rd1_state <= IDLE;""",
    """                elsif tlb_hit1 = '0' then
                    do1_rg_error <= '1';
                    rd1_state <= IDLE;
                    rg1_vld <= '1'; rg1_last <= '1';""")

sub("""                    rd1_state <= IDLE;
                    do1_rg_data <= dsnoop_data;
                    do1_rg_error <= '0';""",
    """                    rd1_state <= IDLE;
                    do1_rg_data <= dsnoop_data;
                    do1_rg_error <= '0';
                    rg1_vld <= '1'; rg1_last <= '1';""")

sub("""            elsif rd1_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd1_state <= IDLE;
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                end if;
            end if;""",
    """            elsif rd1_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd1_state <= IDLE;
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                end if;
            end if;
            -- the refill strobe, one cycle behind the ack
            if rd1_state = READ and ack_any = '1' then
                rg1_vld <= '1';
                rg1_last <= '1';
            end if;""")

# PREFETCH=1 (build.sh FETCH=1, direction 8 phase 2 step 1): the port-1
# variant src/Fetch.vhdl's FetchUnit needs. The core no longer stalls on the
# fetch side (DataStorage's ready takes the unit's i_ready, not d1_ready), so
# port 1 must accept and run requests WHILE the core runs -- which breaks two
# invariants the lockstep protocol provided for free (doc/PIPELINE.md 4.1):
#   * a1_stb = not stall and a1_read deadlocks: a dispatch stalled on an empty
#     buffer would gate its own refill. Acceptance and the a1_bus1 latch go
#     stall-free (the unit presents one-cycle pulses with a stable address,
#     only when d1_ready proves the port free, so the latch never moves
#     mid-refill), and ds_ok's "a1_bus1 is about to move" term follows.
#   * the data side never deferred to the fetch side's refill, because stall
#     covered it: a D access could not be ACCEPTED while port 1 held the bus.
#     Now it can, so rd0's CACHE state waits while rd1 is in FLUSH or READ
#     before taking the bus itself -- exactly as CLN_CHK always has. D hits
#     and store absorbs still complete during a fetch refill; only bus
#     operations wait.
if os.environ.get('PREFETCH'):
    assert os.environ.get('FASTST', '0') == '1', \
        'PREFETCH=1 is built on the shipped cache: DWAYS=2 FASTST=1 (ds_ok)'
    sub("    a1_stb <= not stall and a1_read;",
        """    a1_stb <= a1_read;   -- PREFETCH: acceptance is stall-free (see the header)
    rd1_owns <= '1' when rd1_state = FLUSH or rd1_state = READ else '0';""")
    sub("    signal d1_ready_i  : std_logic;",
        """    signal d1_ready_i  : std_logic;
    signal rd1_owns    : std_logic;   -- PREFETCH: the fetch refill has the bus""")
    # THE ATOMICITY RULE. In lockstep, an rd0 CACHE cycle that is not ready is
    # always the DECISION cycle: we0key smashes the victim's tag in that very
    # cycle, and the FLUSH/READ/WRITE decision reads the pre-smash keys
    # combinationally in the same cycle -- atomic by construction. The defer
    # below makes rd0 WAIT in CACHE, and a key (or write-allocate data) write
    # that fires during the wait destroys the dirty victim's tag cycles before
    # the decision reads it: the dirty line is orphaned and its data lost (the
    # dcol bench caught exactly that -- one span word's write-back vanished).
    # So while the fetch side owns the bus, the CACHE-state key and
    # write-allocate data writes freeze too, and the whole smash-and-decide
    # happens in the single cycle after rd1 frees, as in lockstep.
    sub("    we0dat <= we0 or (absorb0 and not fast0);    -- FASTST: a fast store writes port 1",
        "    we0dat <= we0 or (absorb0 and not fast0 and not rd1_owns);    -- FASTST (PREFETCH: atomic with the decision)")
    sub("    we0key <= (not d0_ready_i and not mispred0) when rd0_state = CACHE else we0;",
        "    we0key <= (not d0_ready_i and not mispred0 and not rd1_owns) when rd0_state = CACHE else we0;")
    sub("""            if stall = '0' then
                if a0_wbase = '1' then
                    base <= d0_in(base'range);
                end if;
                if a1_read = '1' then
                    a1_bus1 <= a1_bus;
                end if;""",
        """            if a1_read = '1' then
                -- PREFETCH: latched on the request pulse, stall-free; the
                -- pulse discipline keeps it still until the word lands
                a1_bus1 <= a1_bus;
            end if;
            if stall = '0' then
                if a0_wbase = '1' then
                    base <= d0_in(base'range);
                end if;""")
    sub("            elsif p1_d = '0' and not (stall = '0' and a1_read = '1') then",
        "            elsif p1_d = '0' and a1_read = '0' then   -- PREFETCH: the latch moves on the pulse")
    sub("""                -- cache_hit0 = '0' is now REQUIRED here. Previously a store""",
        """                elsif rd1_state = FLUSH or rd1_state = READ then
                    -- PREFETCH: the fetch side's refill has the bus. Every
                    -- branch below either takes the bus or is a rare store
                    -- completion; hits and absorbs completed above, so they
                    -- never wait here.
                    null;
                -- cache_hit0 = '0' is now REQUIRED here. Previously a store""")
    sub("            assert we1 = '0' or stall = '1' severity failure;",
        """            -- (PREFETCH: the fetch side's refill write happens while the
            -- core RUNS -- that is the point. The byte stream is served from
            -- the fetch unit's slots, never from the array mid-refill, so the
            -- lockstep assert `we1 = '0' or stall = '1'` is retired here.)""")
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE', '-- SPLIT INSTRUCTION/DATA CACHE, PREFETCH PORT 1 (PREFETCH=1)', 1)

# BURST=1 (build.sh BURST=1, needs PREFETCH): the port-1 refill asks the
# SDRAM for a1_blen+1 sequential words in one transaction (the controller's
# wb burst), forwards each on d1_vld as it arrives, and allocates only the
# REQUESTED word in the instruction cache -- the tail lands in the fetch
# unit's slots, whose staleness window is the accepted relaxation of
# PIPELINE.md 4.1. One row opening instead of up to four: the DOOM trace
# prices refill transactions at -65 % (doc/PIPELINE.md step 4/5).
if os.environ.get('BURST', '0') == '1':
    assert os.environ.get('PREFETCH'), 'BURST=1 rides the prefetching fetcher'
    sub("""    signal ack_any     : std_logic;""",
        """    signal ack_any     : std_logic;
    -- the burst refill: the latched ask, the clamped count still to ack
    -- after the current one, and "the next ack is beat 0" (the only beat
    -- allocated into the cache)
    signal a1_blen1    : std_logic_vector(1 downto 0) := "00";
    signal br1_len     : integer range 0 to 3 := 0;
    signal br1_cnt     : integer range 0 to 3 := 0;
    signal br1_fst     : std_logic := '0';""")

    sub("""            if a1_read = '1' then
                -- PREFETCH: latched on the request pulse, stall-free; the
                -- pulse discipline keeps it still until the word lands
                a1_bus1 <= a1_bus;
            end if;""",
        """            if a1_read = '1' then
                -- PREFETCH: latched on the request pulse, stall-free; the
                -- pulse discipline keeps it still until the word lands
                a1_bus1 <= a1_bus;
                a1_blen1 <= a1_blen;
            end if;""")

    sub("""                    ae_o1 := true;
                    de_o1 := true;
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                end if;""",
        """                    ae_o1 := true;
                    de_o1 := true;
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                    -- the burst ask, clamped to the SDRAM row's end and to
                    -- cacheable targets (an uncacheable fetch never bursts)
                    v_bl := conv_integer(a1_blen1);
                    if cache_en1 = '0' then
                        v_bl := 0;
                    elsif conv_integer(a1_bus1(7 downto 0)) + v_bl > 255 then
                        v_bl := 255 - conv_integer(a1_bus1(7 downto 0));
                    end if;
                    br1_len <= v_bl;
                    br1_cnt <= v_bl;
                    br1_fst <= '1';
                end if;""")

    sub("""            elsif rd1_state = FLUSH then
                if ack_any = '0' then
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                end if;""",
        """            elsif rd1_state = FLUSH then
                if ack_any = '0' then
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                    br1_len <= 0; br1_cnt <= 0; br1_fst <= '1';
                end if;""")

    sub("""            elsif rd1_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd1_state <= IDLE;
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                end if;
            end if;""",
        """            elsif rd1_state = READ then
                if ack_any = '0' then
                    rd := true;
                elsif br1_cnt /= 0 then
                    -- a burst beat: EVERY beat lands in do1_rg_data (the
                    -- fetch reads it on the registered strobe); the request
                    -- stays on the bus until the final ack
                    rd := true;
                    br1_cnt <= br1_cnt - 1;
                    br1_fst <= '0';
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                else
                    rd1_state <= IDLE;
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                end if;
            end if;""")

    # the clamp variable in the port FSM's process
    sub("""        variable de_o1 : boolean;""",
        """        variable de_o1 : boolean;
        variable v_bl  : integer range 0 to 3;""")

    # the bus sees the clamped ask while the refill runs
    sub("""    bl_o    <= "00";""",
        """    bl_o    <= conv_std_logic_vector(br1_len, 2) when rd1_state = READ else "00";""")

    # only beat 0 allocates into the instruction cache
    sub("""    we1 <= ack_any and cache_en1 when rd1_state = READ else""",
        """    we1 <= ack_any and cache_en1 and br1_fst when rd1_state = READ else""")

    # the registered strobe marks the final beat only, and the TAIL is
    # delivered only once the coherence scan has proven it (see below);
    # beat 0 always delivers, and carries d1_last when the tail is dropped
    sub("""            if rd1_state = READ and ack_any = '1' then
                rg1_vld <= '1';
                rg1_last <= '1';
            end if;""",
        """            if rd1_state = READ and ack_any = '1' then
                if br1_fst = '1' then
                    -- the delivery decision FREEZES with the first word:
                    -- a tail_ok that rises later must not reopen a run
                    -- whose first strobe already carried d1_last
                    rg1_vld <= '1';
                    run_live <= tail_ok;
                    if br1_cnt = 0 or tail_ok = '0' then rg1_last <= '1'; end if;
                elsif run_live = '1' then
                    rg1_vld <= '1';
                    if br1_cnt = 0 then rg1_last <= '1'; end if;
                end if;
            end if;""")

    # ---- THE TAIL-COHERENCE SCAN (2026-12-03). A burst's tail words come
    # straight from the SDRAM, which BYPASSES the per-word dsnoop guarantee:
    # a word DIRTY in the data cache has a STALE memory copy, and the kernel
    # jumps into freshly-loaded driver code in exactly that state (found on
    # silicon: the handoff dies while plain TAKE boots). While the SDRAM
    # opens the row, the data side's snoop port -- when free -- walks the
    # tail addresses through the EXISTING dirty-hit comparators; only if
    # every tail word misses the dirty lines is the tail delivered.
    # Pessimistic by construction: a busy snoop port, a verdict that would
    # arrive too late, anything incomplete -> the tail is dropped, the run
    # ends at its first word, and the fetch's re-ask is served by the
    # normal dsnoop-hit arm. The scan stays in-page (the row clamp), so
    # tlb_frame1 holds for every scanned address.
    sub("""    signal br1_fst     : std_logic := '0';""",
        """    signal br1_fst     : std_logic := '0';
    -- the tail-coherence scan (see the generator)
    signal sc_lo       : std_logic_vector(11 downto 0) := (others => '0');
    signal sc_lo_q     : std_logic_vector(11 downto 0) := (others => '0');
    signal sc_run      : std_logic := '0';   -- issuing scan lookups
    signal sc_cmp      : std_logic := '0';   -- a scan verdict is on ds_hit
    signal sc_left     : integer range 0 to 3 := 0;
    signal tail_ok     : std_logic := '0';   -- every tail word proven clean
    signal run_live    : std_logic := '0';   -- ...and the decision, frozen at beat 0
    signal ds_cmpk     : std_logic_vector(cache_key);""")

    sub("""    p1_adr   <= a0_bus1(va_cache_hash) when p1_d = '1' else a1_bus1(va_cache_hash);""",
        """    p1_adr   <= a0_bus1(va_cache_hash) when p1_d = '1' else
                sc_lo(va_cache_hash) when sc_run = '1' else a1_bus1(va_cache_hash);""")

    sub("""                            and ds_keys_w0(cache_key) = di1_keys(cache_key) else '0';""",
        """                            and ds_keys_w0(cache_key) = ds_cmpk else '0';""")
    sub("""                            and ds_keys_w1(cache_key) = di1_keys(cache_key) else '0';""",
        """                            and ds_keys_w1(cache_key) = ds_cmpk else '0';""")
    sub("""    dsnoop_hit  <= (ds_hit_w(0) or ds_hit_w(1)) and ds_ok;   -- FASTST: only a valid look""",
        """    dsnoop_hit  <= (ds_hit_w(0) or ds_hit_w(1)) and ds_ok;   -- FASTST: only a valid look
    -- the scanned word's key while its tags are on the port, the request's else
    ds_cmpk     <= tlb_frame1 & sc_lo_q(va_df) when sc_cmp = '1'
                   else di1_keys(cache_key);""")

    sub("""            elsif p1_d = '0' and a1_read = '0' then   -- PREFETCH: the latch moves on the pulse""",
        """            elsif p1_d = '0' and a1_read = '0' and sc_run = '0' then
                -- PREFETCH: the latch moves on the pulse (BURST: a scan
                -- cycle reads the scanned word's tags, not a1_bus1's)""")

    sub("""                    br1_len <= v_bl;
                    br1_cnt <= v_bl;
                    br1_fst <= '1';""",
        """                    br1_len <= v_bl;
                    br1_cnt <= v_bl;
                    br1_fst <= '1';
                    -- the tail-coherence scan starts with the refill
                    tail_ok <= '0';
                    sc_cmp  <= '0';
                    if v_bl /= 0 then
                        sc_run <= '1';
                        sc_left <= v_bl;
                        sc_lo <= a1_bus1(11 downto 0) + 1;
                    else
                        sc_run <= '0';
                    end if;""")

    sub("""                    br1_len <= 0; br1_cnt <= 0; br1_fst <= '1';""",
        """                    br1_len <= 0; br1_cnt <= 0; br1_fst <= '1';
                    sc_run <= '0'; sc_cmp <= '0'; tail_ok <= '0';""")

    sub("""            -- the refill strobe, one cycle behind the ack
            if rd1_state = READ and ack_any = '1' then""",
        """            -- the tail scan: one lookup per free snoop-port cycle,
            -- verdicts one cycle behind; a dirty hit or a lost port
            -- cycle leaves tail_ok low and the tail is dropped
            if rd1_state = READ then
                if sc_cmp = '1' and (ds_hit_w(0) = '1' or ds_hit_w(1) = '1') then
                    sc_run <= '0'; sc_cmp <= '0';        -- a dirty tail word
                elsif sc_run = '1' then
                    if p1_d = '1' then
                        sc_run <= '0'; sc_cmp <= '0';    -- the port was taken
                    elsif sc_left /= 0 then
                        sc_lo_q <= sc_lo;
                        sc_lo <= sc_lo + 1;
                        sc_left <= sc_left - 1;
                        sc_cmp <= '1';
                    else
                        -- the last verdict read clean at THIS edge
                        sc_run <= '0'; sc_cmp <= '0';
                        tail_ok <= '1';
                    end if;
                elsif sc_cmp = '1' then
                    sc_cmp <= '0';
                end if;
            end if;
            -- the refill strobe, one cycle behind the ack
            if rd1_state = READ and ack_any = '1' then""")


# DLINE=1 (direction 8 cycle cuts, 2026-12-03): FOUR-WORD DATA LINES.
#
# WHY. The stall split (doc/PIPELINE.md 6) put DOOM's stall pool at 15.6 % of
# the frame in D-cache waits -- the data side's SDRAM transactions, one word
# each. vm/int/tools/cachemodel_dline.c, calibrated against silicon (380 K
# modelled vs 391 K measured D-wait cycles a frame), prices 512 sets x 2 ways x
# 4-word lines at the SAME 4096 words (8192 does not fit the BSRAM): fills
# 37.3 K -> 17.1 K, write-backs 18.3 K -> 6.3 K a frame, -3.2 % of the frame
# with the write-back as four single writes (as here), -6.8 % once a write
# buffer hides it.
#
# THE GEOMETRY. The data arrays keep their 2048 words a way at the same index
# a(10..0); only the tags and the MRU bits shrink to 512 sets at a(10..2). The
# tag keeps its format (key = address bits above 10: bit 11 is now stored
# redundantly), so the hit compare, the snoop and the dsnoop are unchanged.
#
# NO NEW MUX ON A RAM ADDRESS. The words of a line are stepped by rewriting
# a0_bus1(1 downto 0) -- which already IS the data RAMs' address while the
# data side is busy (cache_hash0 on port 0, p1_adr on port 1) -- and the
# access's own word is kept in tgt_w and put back when the fill ends. The
# address paths into the RAMs are the 57.86 MHz critical cone.
#
# THE RULES.
#   any cacheable MISS: the tag is invalidated in CACHE (the victim's key is
#     latched in vkey); a DIRTY victim is written back word by word (FLUSH),
#     then the line is filled by ONE 4-beat burst (bl_o = "11"); each beat is
#     written through port 1, a store merged into its word (byte stores too),
#     and the tag is written on the last beat -- dirty when it was a store.
#     A store miss is a fill now: a 4-word line cannot be allocated around
#     one word.
#   a SNOOPED store (the fetch side holds its word): written THROUGH; when it
#     also hit the data side it is absorbed there as well and the line stays
#     valid -- invalidating it, as the 1-word cache did, would lose the line's
#     other dirty words. A snooped miss allocates nothing (a byte one is the
#     read-merge-write).
#   non-cacheable accesses never touch the tags (the 1-word cache invalidated
#     the victim way, and flushed it first when dirty).
#   the CLEAN WALK steps the 512 sets and writes a dirty line back through the
#     same word-by-word FLUSH.
if os.environ.get('DLINE', '0') == '1':
    assert (os.environ.get('DWAYS') == '2' and os.environ.get('FASTST') == '1' and
            os.environ.get('BYTEST') == '1' and os.environ.get('DCLEAN') == '1'), \
        'DLINE=1 is built on the shipped data side: DWAYS=2 FASTST=1 BYTEST=1 DCLEAN=1'
    import re
    s = s.replace('-- SPLIT INSTRUCTION/DATA CACHE', '-- SPLIT INSTRUCTION/DATA CACHE, 4-WORD DATA LINES (DLINE=1)', 1)

    sub("""    signal rr      : std_logic := '0';   -- round-robin""",
        """    signal rr      : std_logic := '0';   -- round-robin
    -- ---- FOUR-WORD DATA LINES (DLINE=1, see mk_datacache_split.py) ----------
    -- the data side's SET is a(10..2): its tags and MRU bits; its data stays a
    -- word array at a(10..0), the words of a line stepped through a0_bus1(1..0)
    constant dline_bits : integer := 2;
    subtype va_dset is integer range cache_hash_bits - 1 downto dline_bits;
    signal vkey    : std_logic_vector(cache_key);            -- the victim line's key
    signal tgt_w   : std_logic_vector(1 downto 0) := "00";   -- the word the access wants
    signal rdl0    : std_logic := '0';   -- a line fill is on the bus
    signal fl_n    : integer range 0 to 3 := 0;   -- the write-back word on the bus
    signal fl_iss  : std_logic := '0';   -- ...is issued
    signal fl_ok   : std_logic := '0';   -- the RAMs show the word at a0_bus1(1..0)
    signal fl_cln  : std_logic := '0';   -- the write-back is the clean walk's
    signal lastb   : std_logic;           -- the fill's final beat""")

    # the tag and MRU arrays: 512 sets
    for blk in ('keys_d0', 'keys_d1', 'mru_d'):
        m = re.search(r'    %s : entity work\.BlockRam\n.*?\);\n' % blk, s, re.S)
        assert m, blk
        b = m.group(0)
        b2 = b.replace('ADDR_W => cache_hash_bits,', 'ADDR_W => cache_hash_bits - dline_bits,')
        b2 = b2.replace('a0    => cache_hash0,', 'a0    => cache_hash0(va_dset),')
        b2 = b2.replace('a1    => p1_adr,', 'a1    => p1_adr(va_dset),')
        b2 = b2.replace('a1    => cache_hash1,', 'a1    => cache_hash1(va_dset),')
        assert b2.count('va_dset') == 2 and 'dline_bits' in b2, blk
        s = s.replace(b, b2)

    # the victim's word for the write-back; the fill's last beat
    sub("""    do0_data <= do0_data_w1 when sel0 = '1' else do0_data_w0;""",
        """    do0_data <= do0_data_w1 when sel0 = '1' else do0_data_w0;
    -- DLINE: the write-back reads do0_data, the way sel0 selects. That IS the
    -- victim: CACHE has invalidated its tag, and a miss's set holds no copy of
    -- the new key, so sel0 falls to vic_c -- the first invalid way, the victim
    -- (a valid way 0 was not chosen over an invalid one). In the clean walk the
    -- key is the cleaned way's, so sel0 is the way that hits. A third mux on the
    -- data RAMs' outputs (the CPU's load cone) cost ~5 MHz: none is added.
    lastb <= '1' when a0_bus1(1 downto 0) = "11" else '0';""")

    # the tag write: in CACHE only for a cacheable access that is not a
    # snooped miss; in READ on the line's last beat
    m = re.search(r"    we0key <= \(not d0_ready_i and not mispred0( and not rd1_owns)?\) when rd0_state = CACHE else we0;", s)
    assert m
    s = s.replace(m.group(0),
        "    we0key <= (not d0_ready_i and not mispred0%s and cache_en0\n"
        "               and not (snoop_hit and not cache_hit0)) when rd0_state = CACHE else\n"
        "              we0 and lastb;                -- DLINE: the line's tag on its last beat" % (m.group(1) or ''))

    sub("""    di0_keys(cache_valid) <= '1' when rd0_state = CLN_WB else       -- DCLEAN: still valid...
                             ack_i when rd0_state = READ else
                             '0' when snoop_hit = '1' else
                             '0' when bst1 = '1' and cache_hit0 = '0' else   -- BYTEST: fills first
                             tlb_hit0 and cache_en0 and a0_write1;""",
        """    di0_keys(cache_valid) <= '1' when fl_cln = '1' else             -- DCLEAN: still valid...
                             ack_i when rd0_state = READ else
                             -- DLINE: a store HIT (snooped too) keeps its line;
                             -- a miss invalidates the victim until the fill
                             tlb_hit0 and cache_en0 and a0_write1 and cache_hit0;""")
    sub("""    di0_keys(cache_dirty) <= '0' when rd0_state = CLN_WB else     -- DCLEAN: ...and clean
                             bst1 when rd0_state = READ else di0_keys(cache_valid);   -- BYTEST: a filled byte store is dirty""",
        """    di0_keys(cache_dirty) <= '0' when fl_cln = '1' else            -- DCLEAN: ...and clean
                             a0_write1 when rd0_state = READ else di0_keys(cache_valid);   -- DLINE: a filled store is dirty""")

    sub("""    absorb0 <= '0' when snoop_hit = '1' or snoop_pend = '1' else
               '1' when store_ok0 = '1' and
                        ((rd0_state = CACHE and (cache_hit0 = '1' or
                                                 (do0_keys(cache_dirty) = '0' and bst1 = '0')))
                         or (rd0_state = FLUSH and ack_any = '1' and bst1 = '0'))
               else '0';""",
        """    -- DLINE: only a HIT is absorbed in CACHE (a snooped one as well -- it is
    -- also written through); a miss's store is merged into its fill
    absorb0 <= '1' when store_ok0 = '1' and rd0_state = CACHE and cache_hit0 = '1' else '0';""")

    # the fill's beats: memory's word, the store merged into the wanted one
    sub("""        di0_data(8 * j + 7 downto 8 * j) <=
            d0_in1(7 downto 0) when bst1 = '1' and a0_lane1 = conv_std_logic_vector(j, 2) else
            dat_i(8 * j + 7 downto 8 * j) when rd0_state = READ else
            d0_in1(8 * j + 7 downto 8 * j);""",
        """        di0_data(8 * j + 7 downto 8 * j) <=
            dat_i(8 * j + 7 downto 8 * j) when rd0_state = READ
                                           and (a0_write1 = '0' or a0_bus1(1 downto 0) /= tgt_w) else
            d0_in1(7 downto 0) when bst1 = '1' and a0_lane1 = conv_std_logic_vector(j, 2) else
            dat_i(8 * j + 7 downto 8 * j) when rd0_state = READ and bst1 = '1' else
            d0_in1(8 * j + 7 downto 8 * j);""")

    # the burst ask
    m = re.search(r'    bl_o    <= (.*);\n', s)
    assert m
    s = s.replace(m.group(0), '    bl_o    <= "11" when rd0_state = READ and rdl0 = \'1\' else   -- DLINE: the line fill\n'
                              '               %s;\n' % m.group(1))

    # the clean walk's write-back is the FLUSH's
    sub("""    cln_wk(0) <= '1' when rd0_state = CLN_WB and ack_any = '1' and cln_way = '0' else '0';
    cln_wk(1) <= '1' when rd0_state = CLN_WB and ack_any = '1' and cln_way = '1' else '0';""",
        """    cln_wk(0) <= '1' when rd0_state = FLUSH and fl_cln = '1' and fl_iss = '1' and fl_n = 3
                          and ack_any = '1' and cln_way = '0' else '0';
    cln_wk(1) <= '1' when rd0_state = FLUSH and fl_cln = '1' and fl_iss = '1' and fl_n = 3
                          and ack_any = '1' and cln_way = '1' else '0';""")

    sub("""        variable de_o1 : boolean;""",
        """        variable de_o1 : boolean;
        variable ae_l0 : boolean;""")
    sub("""            ae_o1 := false;
""",
        """            ae_o1 := false;
            ae_l0 := false;
""")
    sub("""            if ae_o1 then
                adr_o <= do1_keys(cache_key) & a1_bus1(va_cache_hash);
            end if;""",
        """            if ae_o1 then
                adr_o <= do1_keys(cache_key) & a1_bus1(va_cache_hash);
            end if;
            if ae_l0 then
                adr_o <= tlb_frame0 & a0_bus1(page_offs_bits - 1 downto dline_bits) & "00";
            end if;""")

    # ---- the port-0 state machine: a miss, the write-back, the fill
    a = s.index("""                -- cache_hit0 = '0' is now REQUIRED here.""")
    b = s.index("""            elsif rd0_state = READ then""")
    s = s[:a] + """                elsif snoop_hit = '1' then
                    -- DLINE: a snooped store goes THROUGH to memory, so that the
                    -- fetch side's refill finds it; when it hit here, absorb0
                    -- has put it in its line as well (the line stays valid: its
                    -- other words may be dirty). A miss allocates nothing.
                    if bst1 = '1' and cache_hit0 = '0' then
                        rd0_state <= READ;            -- rmw0: memory's word, merged, back
                        ae_a0 := true;
                        rd := true;
                    else
                        rd0_state <= WRITE;
                        ae_a0 := true;
                        de_in := true;
                        wr := true;
                    end if;
                elsif cache_hit0 = '1' then
                    -- a store that hit off the fast path: absorbed in this
                    -- cycle (absorb0, the tag dirty)
                    rd0_state <= IDLE;
                    do0_rg_error <= '0';
                elsif cache_en0 = '1' then
                    -- DLINE: a miss brings its whole line, a store's included
                    -- (the fill merges it); a dirty victim goes out first
                    tgt_w <= a0_bus1(1 downto 0);
                    a0_bus1(1 downto 0) <= "00";
                    vkey <= do0_keys(cache_key);
                    if do0_keys(cache_valid) = '1' and do0_keys(cache_dirty) = '1' then
                        rd0_state <= FLUSH;
                        fl_n <= 0; fl_iss <= '0'; fl_ok <= '0'; fl_cln <= '0';
                    else
                        rd0_state <= READ;
                        ae_l0 := true;
                        rd := true;
                        rdl0 <= '1';
                    end if;
                elsif a0_write1 = '1' and bst1 = '1' then
                    rd0_state <= READ;                -- rmw0: not cacheable
                    ae_a0 := true;
                    rd := true;
                elsif a0_write1 = '1' then
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_in := true;
                    wr := true;
                else
                    rd0_state <= READ;
                    ae_a0 := true;
                    rd := true;
                end if;
            elsif rd0_state = FLUSH then
                -- DLINE: the victim line goes out word by word. a0_bus1(1..0)
                -- is the word the data RAMs read (fl_ok: it is on their outputs
                -- now), fl_n the word on the bus; the next word is read while
                -- the current one is written, and goes out on its ack.
                if fl_iss = '1' and ack_any = '0' then
                    wr := true;
                    fl_ok <= '1';
                elsif fl_iss = '1' and fl_n = 3 then
                    -- the line is in memory (a0_bus1(1..0) is back at 0)
                    fl_iss <= '0';
                    if fl_cln = '1' then
                        rd0_state <= CLN_WAIT;        -- (cln_wk writes the clean tag now)
                        fl_cln <= '0';
                    else
                        rd0_state <= READ;
                        ae_l0 := true;
                        rd := true;
                        rdl0 <= '1';
                    end if;
                elsif fl_ok = '1' and rd1_state /= READ and rd1_state /= FLUSH then
                    -- (the CACHE cycle that chose FLUSH put nothing on the bus while
                    -- ds_ok was still high, so the fetch side may have started a
                    -- refill in it: the first word waits for that to end. Checked
                    -- here, on a register, not by holding the fetch side off in
                    -- CACHE -- that put the miss compare into the fetch side's start
                    -- decision and cost 4.6 MHz. Later words cannot meet a refill:
                    -- ds_ok is low from the first FLUSH cycle on.)
                    if fl_iss = '1' then fl_n <= fl_n + 1; end if;
                    fl_iss <= '1';
                    wr := true;
                    adr_o <= vkey & a0_bus1(cache_hash_bits - 1 downto 0);
                    dat_o <= do0_data;
                    a0_bus1(1 downto 0) <= a0_bus1(1 downto 0) + 1;
                    fl_ok <= '0';
                else
                    -- (the first word's read, or an ack before the next one's)
                    if fl_iss = '1' then fl_n <= fl_n + 1; end if;
                    fl_iss <= '0';
                    fl_ok <= '1';
                end if;
""" + s[b:]

    sub("""                elsif rmw0 = '1' and err_i = '0' then
                    -- BYTEST: not cached (or snooped): memory's word with the
                    -- byte merged in, back to memory (a snooped one invalidates
                    -- the instruction line on this write's ack)
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_rmw := true;
                    wr := true;
                else""",
        """                elsif rmw0 = '1' and err_i = '0' then
                    -- BYTEST: not cached (or snooped): memory's word with the
                    -- byte merged in, back to memory (a snooped one invalidates
                    -- the instruction line on this write's ack)
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_rmw := true;
                    wr := true;
                elsif rdl0 = '1' then
                    -- DLINE: a beat of the line fill (we0 writes it through port
                    -- 1 at a0_bus1); the wanted word is the CPU's, and the last
                    -- beat writes the tag and puts the wanted word back
                    if a0_bus1(1 downto 0) = tgt_w then
                        do0_rg_data <= dat_i;
                        do0_rg_error <= err_i;
                    end if;
                    if lastb = '1' then
                        rd0_state <= IDLE;
                        rdl0 <= '0';
                        a0_bus1(1 downto 0) <= tgt_w;
                    else
                        rd := true;
                        a0_bus1(1 downto 0) <= a0_bus1(1 downto 0) + 1;
                    end if;
                else""")

    # the clean walk: 512 sets, a dirty line through FLUSH
    for w in ('0', '1'):
        sub("""                elsif cln_d(%s) = '1' then
                    rd0_state <= CLN_WB; cln_way <= '%s'; wr := true;
                    adr_o <= do0_keys_w%s(cache_key) & a0_bus1(va_cache_hash);
                    dat_o <= do0_data_w%s;
                    a0_bus1(va_cache_key) <= do0_keys_w%s(cache_key)""" % (w, w, w, w, w),
            """                elsif cln_d(%s) = '1' then
                    -- DLINE: the line goes out through FLUSH
                    rd0_state <= FLUSH; cln_way <= '%s'; vic0 <= '%s'; fl_cln <= '1';
                    fl_n <= 0; fl_iss <= '0'; fl_ok <= '0';
                    vkey <= do0_keys_w%s(cache_key);
                    a0_bus1(va_cache_key) <= do0_keys_w%s(cache_key)""" % (w, w, w, w, w))
    sub("""                elsif a0_bus1(va_cache_hash) = CLN_LAST then""",
        """                elsif a0_bus1(va_dset) = CLN_LAST(va_dset) then""")
    sub("""                    a0_bus1(va_cache_hash) <= a0_bus1(va_cache_hash) + 1;
                    rd0_state <= CLN_WAIT;""",
        """                    a0_bus1(va_dset) <= a0_bus1(va_dset) + 1;
                    rd0_state <= CLN_WAIT;""")

    # the 1-word write-back is gone; nothing may reach it
    sub("""            assert not (rd and wr) severity failure;""",
        """            assert not (rd and wr) severity failure;
            assert rd0_state /= CLN_WB report "DLINE: the 1-word clean write-back reached" severity failure;
            assert not (rd0_state = CACHE and d0_ready_i = '0' and mispred0 = '0' and cache_hit0 = '1'
                        and a0_write1 = '0' and tlb_hit0 = '1')
                report "DLINE: a load hit neither ready nor mispredicted" severity failure;""")


# WBUF=1 (direction 8, data cache stage B, 2026-12-03): A ONE-LINE WRITE
# BUFFER behind the 4-word lines (needs DLINE=1).
#
# WHY. On silicon DLINE's write-back -- four single writes IN FRONT of the
# refill -- ate most of its gain (model -79 K D-wait cycles a frame, silicon
# -46 K). vm/int/tools/cachemodel_dline.c: parking the dirty victim and filling
# first takes the lines from -3.2 % to -6.6 % of the frame, even under the
# strict rule below (-6.8 % if clean misses could pass the buffer: 0.16 % is not
# worth a line comparator in the miss decision).
#
# THE DESIGN.
#   a miss over a DIRTY victim issues its burst fill AT ONCE, exactly as over a
#     clean one; while the first beat is on its way the victim's four words are
#     read through port 0 into wbuf (stepped by a0_bus1(1..0), cp_k), so the
#     copy costs nothing. Word k is read in the fill's cycle k, its beat cannot
#     land before cycle k+1 (a beat is acked at the earliest the cycle after the
#     request is seen). The fill's beats therefore address port 1 with their
#     own counter, br0.
#   the buffer drains on its own, four writes back to back, whenever the bus is
#     free.
#   THE STRICT RULE: while the buffer holds a line (wb_hold, from the copy's
#     start to the last write's ack) NOTHING ELSE STARTS A BUS CYCLE -- no data
#     miss, no uncached access, no snooped store, no fetch refill (the clean walk
#     starts from a store, which waits too). Hits and store hits never wait.
#     Coherence is then free: nobody can read the buffered line's stale memory
#     copy, a burst tail included, and the clean walk finds the buffer empty.
#     And the control is REGISTERS ONLY (wb_hold) -- the miss decision and the
#     fetch side's start decision are the cone that cost MHz twice already.
#   a waiting miss must not invalidate its victim (the copy needs the dirty
#     victim's tag); only a miss that proceeds writes the tag in CACHE.
if os.environ.get('WBUF', '0') == '1':
    assert os.environ.get('DLINE') == '1', 'WBUF=1 is the 4-word lines\' write buffer: needs DLINE=1'
    s = s.replace('4-WORD DATA LINES (DLINE=1)', '4-WORD DATA LINES (DLINE=1), WRITE BUFFER (WBUF=1)', 1)

    sub("""    signal lastb   : std_logic;           -- the fill's final beat""",
        """    signal lastb   : std_logic;           -- the fill's final beat
    -- ---- THE WRITE BUFFER (WBUF=1, see mk_datacache_split.py) -------------
    -- (four plain words: an array type of 32-bit vectors makes every `&` of two
    -- vectors ambiguous under std_logic_unsigned)
    signal wb0, wb1, wb2, wb3 : std_logic_vector(31 downto 0);   -- the parked victim line
    signal wb_cur  : std_logic_vector(31 downto 0);   -- word dr_k + 1 / word 0
    signal wb_key  : std_logic_vector(cache_key);
    signal wb_set  : std_logic_vector(va_dset);
    signal wb_hold : std_logic := '0';        -- the buffer is in use: nobody else starts a bus cycle
    signal wb_full : std_logic := '0';        -- ...and holds the whole line (the copy is done)
    signal cp_on   : std_logic := '0';        -- the copy runs (during the fill)
    signal cp_k    : integer range 0 to 4 := 0;
    signal dr_iss  : std_logic := '0';        -- a buffered word is on the bus
    signal dr_k    : integer range 0 to 3 := 0;
    signal br0     : std_logic_vector(1 downto 0) := "00";   -- the fill's beat
    signal p1_a0   : std_logic_vector(va_cache_hash);         -- port 1's address while the data side is busy""")

    # the fill's beats: br0, not a0_bus1(1..0) (that steps the copy on port 0)
    sub("""    lastb <= '1' when a0_bus1(1 downto 0) = "11" else '0';""",
        """    lastb <= '1' when br0 = "11" else '0';
    wb_cur <= wb1 when dr_k = 0 else wb2 when dr_k = 1 else wb3;   -- the drain's next word
    p1_a0 <= a0_bus1(cache_hash_bits - 1 downto dline_bits) & br0 when rdl0 = '1' else
             a0_bus1(va_cache_hash);""")
    m = re.search(r"    p1_adr   <= a0_bus1\(va_cache_hash\) when p1_d = '1' else", s)
    assert m and s.count(m.group(0)) == 1
    s = s.replace(m.group(0), "    p1_adr   <= p1_a0 when p1_d = '1' else")
    sub("""                                           and (a0_write1 = '0' or a0_bus1(1 downto 0) /= tgt_w) else""",
        """                                           and (a0_write1 = '0' or br0 /= tgt_w) else""")

    # a miss's tag write only when it proceeds (store hits are not held)
    sub("""               and not (snoop_hit and not cache_hit0)) when rd0_state = CACHE else""",
        """               and not (snoop_hit and not cache_hit0)
               and (cache_hit0 or not wb_hold)) when rd0_state = CACHE else""")

    # CACHE: a store hit completes; anything else waits for the buffer
    sub("""                elsif snoop_hit = '1' then
                    -- DLINE: a snooped store goes THROUGH to memory, so that the""",
        """                elsif cache_hit0 = '1' and snoop_hit = '0' then
                    -- WBUF: a store that hit off the fast path never waits
                    rd0_state <= IDLE;
                    do0_rg_error <= '0';
                elsif wb_hold = '1' then
                    -- WBUF: the buffer holds a line -- no bus cycle starts
                    null;
                elsif snoop_hit = '1' then
                    -- DLINE: a snooped store goes THROUGH to memory, so that the""")
    sub("""                    if do0_keys(cache_valid) = '1' and do0_keys(cache_dirty) = '1' then
                        rd0_state <= FLUSH;
                        fl_n <= 0; fl_iss <= '0'; fl_ok <= '0'; fl_cln <= '0';
                    else
                        rd0_state <= READ;
                        ae_l0 := true;
                        rd := true;
                        rdl0 <= '1';
                    end if;""",
        """                    -- WBUF: the fill goes out at once; a dirty victim is
                    -- copied into the buffer meanwhile
                    rd0_state <= READ;
                    ae_l0 := true;
                    rd := true;
                    rdl0 <= '1';
                    br0 <= "00";
                    if do0_keys(cache_valid) = '1' and do0_keys(cache_dirty) = '1' then
                        cp_on <= '1'; cp_k <= 0; wb_hold <= '1';
                        wb_key <= do0_keys(cache_key);
                        wb_set <= a0_bus1(va_dset);
                    end if;""")

    # the beats count on br0
    sub("""                    if a0_bus1(1 downto 0) = tgt_w then
                        do0_rg_data <= dat_i;
                        do0_rg_error <= err_i;
                    end if;
                    if lastb = '1' then
                        rd0_state <= IDLE;
                        rdl0 <= '0';
                        a0_bus1(1 downto 0) <= tgt_w;
                    else
                        rd := true;
                        a0_bus1(1 downto 0) <= a0_bus1(1 downto 0) + 1;
                    end if;""",
        """                    if br0 = tgt_w then
                        do0_rg_data <= dat_i;
                        do0_rg_error <= err_i;
                    end if;
                    if lastb = '1' then
                        rd0_state <= IDLE;
                        rdl0 <= '0';
                        a0_bus1(1 downto 0) <= tgt_w;
                    else
                        rd := true;
                        br0 <= br0 + 1;
                    end if;""")

    # the fetch side waits for the buffer too -- through ds_ok, a register it
    # already waits on: ds_ok rises only the cycle after a cycle with wb_hold
    # low. Exact: wb_hold is set only from CACHE (p1_d high, so ds_ok is low
    # the next cycle), hence ds_ok = '1' implies wb_hold = '0' in the same
    # cycle. (The first build put wb_hold into the fetch side's start
    # decision itself -- the cone that cost MHz before; 57.86 placements
    # topped out at 61.52 reported, 1344137.)
    m = re.search(r"(            elsif p1_d = '0' and [^\n]*?)( then(?:   --[^\n]*)?\n(?:[^\n]*--[^\n]*\n)*                ds_ok <= '1';)", s)
    assert m and s.count(m.group(0)) == 1
    s = s.replace(m.group(0), m.group(1) + " and wb_hold = '0'" + m.group(2))

    # the copy and the drain, after both port FSMs (they see rd/wr)
    sub("""            -- synthesis translate_off
            assert not (rd and wr) severity failure;""",
        """            -- WBUF: the copy -- the victim's words through port 0, a0_bus1(1..0)
            -- presenting word cp_k (its data the next cycle)
            if reset = '1' then
                cp_on <= '0';
            elsif cp_on = '1' then
                case cp_k is
                    when 1 => wb0 <= do0_data;
                    when 2 => wb1 <= do0_data;
                    when 3 => wb2 <= do0_data;
                    when 4 => wb3 <= do0_data;
                    when others => null;
                end case;
                if cp_k < 3 then a0_bus1(1 downto 0) <= a0_bus1(1 downto 0) + 1; end if;
                if cp_k = 4 then
                    cp_on <= '0'; wb_full <= '1';
                else
                    cp_k <= cp_k + 1;
                end if;
            end if;
            -- WBUF: the drain -- whenever the bus is free, the four words back to back
            if reset = '1' then
                wb_full <= '0'; wb_hold <= '0'; dr_iss <= '0';
            elsif wb_full = '1' then
                if dr_iss = '1' then
                    if ack_any = '0' then
                        wr := true;
                    elsif dr_k = 3 then
                        dr_iss <= '0'; wb_full <= '0'; wb_hold <= '0';
                    else
                        wr := true;
                        dr_k <= dr_k + 1;
                        adr_o <= wb_key & wb_set & conv_std_logic_vector(dr_k + 1, 2);
                        dat_o <= wb_cur;
                    end if;
                elsif not rd and not wr and rd0_state /= READ and rd0_state /= WRITE
                      and rd0_state /= FLUSH and rd1_state /= READ and rd1_state /= FLUSH then
                    dr_iss <= '1';
                    dr_k <= 0;
                    wr := true;
                    adr_o <= wb_key & wb_set & "00";
                    dat_o <= wb0;
                end if;
            end if;

            -- synthesis translate_off
            assert not (rd and wr) severity failure;
            assert not (rd0_state = READ and rdl0 = '1' and ack_any = '1' and cp_on = '1'
                        and cp_k <= conv_integer(br0))
                report "WBUF: a fill beat overtook the copy of its word" severity failure;
            assert not (wb_hold = '1' and (rd0_state = WRITE or rd0_state = FLUSH or
                        (rd0_state = READ and rdl0 = '0') or rd1_state = READ or rd1_state = FLUSH))
                report "WBUF: a bus cycle started while the buffer held a line" severity failure;
            assert not (wb_hold = '1' and ds_ok = '1')
                report "WBUF: ds_ok high while the buffer held a line" severity failure;""")


# SPY=1 (a debugging aid, simulation only): print every port-0 access as the
# CPU sees it complete -- "P0 R adr data" / "P0 W adr data lane" -- so two caches
# can be diffed on the core's own stream (capture, don't infer: the first
# divergence names the access, the bus streams of two geometries never match).
if os.environ.get('SPY', '0') == '1':
    sub("""end architecture Variant1;""",
        """    -- synthesis translate_off
    spy0 : process (clock)
        variable pend : boolean := false;
        variable padr, pdat : std_logic_vector(31 downto 0);
        variable pwr, pby : std_logic;
        variable plane : std_logic_vector(1 downto 0);
        variable ln : line;
        variable dbg_n : integer := 0;
    begin
        if rising_edge(clock) then
            if pend and d0_ready_i = '1' then
                write(ln, string'("P0 "));
                if pwr = '1' then write(ln, string'("W ")); else write(ln, string'("R ")); end if;
                hwrite(ln, padr); write(ln, string'(" "));
                if pwr = '1' then hwrite(ln, pdat);
                elsif rd0_state = CACHE and ovr = '0' then hwrite(ln, do0_data_fast);   -- (d0_out, an out port)
                else hwrite(ln, do0_rg_data); end if;
                if pwr = '1' and pby = '1' then write(ln, string'(" b")); write(ln, conv_integer(plane)); end if;
                writeline(output, ln);
                pend := false;
            end if;
            if ack_any = '1' and dbg_n < 400 then   -- the first bus beats too
                write(ln, string'("BUS st0=")); write(ln, STATE_TYPE'image(rd0_state));
                write(ln, string'(" st1=")); write(ln, STATE_TYPE'image(rd1_state));
                write(ln, string'(" a0b1=")); hwrite(ln, a0_bus1); write(ln, string'(" dat_i="));
                hwrite(ln, dat_i); write(ln, string'(" en0=")); write(ln, std_logic'image(cache_en0));
                write(ln, string'(" rmw0=")); write(ln, std_logic'image(rmw0));
                writeline(output, ln);
                dbg_n := dbg_n + 1;
            end if;
            if a0_stb = '1' then
                pend := true; padr := a0_bus; pwr := a0_write; pdat := d0_in;
                pby := a0_byte; plane := a0_lane;
            end if;
        end if;
    end process;
    -- synthesis translate_on
end architecture Variant1;""")


open(OUT, 'w').write(s)
print('wrote %s (%d lines)' % (OUT, len(s.split('\n'))))
