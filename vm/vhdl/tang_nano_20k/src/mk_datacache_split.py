#!/usr/bin/env python3
"""Generate src/DataCacheFM_split.vhdl -- SPLIT instruction/data cache.

Post-processes the output of mk_datacache_dm.py, so the unified cache stays the
single source of the store-absorb fix, the store-not-ready rule and the
non-cacheable gate, and this file only adds the split. The unified generator is
untouched and remains what the shipped bitstream is built from.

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

s = s.replace('-- TANG NANO 9K FORK of ../../5.0/cpu/DataCacheFM.vhdl -- direct-mapped,',
              '''-- SPLIT INSTRUCTION/DATA CACHE -- generated by src/mk_datacache_split.py
-- from the unified fork below. See that script for why the split exists and
-- how coherence is maintained (write through on a snoop hit).
--
-- TANG NANO 9K FORK of ../../5.0/cpu/DataCacheFM.vhdl -- direct-mapped,''', 1)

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

open(OUT, 'w').write(s)
print('wrote %s (%d lines)' % (OUT, len(s.split('\n'))))
