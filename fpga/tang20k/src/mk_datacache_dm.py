#!/usr/bin/env python3
"""Generate src/DataCacheFM_dm_fixed.vhdl from vm/vhdl/5.0/cpu/DataCacheFM.vhdl.

A GENERATOR rather than a hand-edited fork, for the same reason
src/KronosALU.vhdl is one: a copy that can be edited in place drifts from its
parent silently, and this parent is the file where two vendors' worth of
block-RAM hazards were beaten. Every substitution below is asserted to match
exactly once, so an upstream change breaks this loudly instead of producing a
quietly wrong cache.

The 5.0 file is CRLF; the output is normalised to LF.

    cd vm/vhdl/tang_nano_9k && python3 src/mk_datacache_dm.py
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PARENT = os.path.join(HERE, '..', '..', '..', 'vm', 'vhdl', '5.0', 'cpu', 'DataCacheFM.vhdl')

# Optional args: <ram_top_blk> <output path>. The boundary must match the top
# level's RAM_TOP_BLK -- see the cacheable gate below -- and simulation shrinks
# it so that memory sizing finishes in minutes rather than days.
TOP_BLK = int(sys.argv[1]) if len(sys.argv) > 1 else 31

# Cache index bits: 9 = 512 words (2 KB, as originally built), 11 = 2048 words
# (8 KB). MEASURED on a real dhrystone trace (vm/int/trace_dry.py, 16.7M
# accesses, 12.9 KB working set): 512 -> 2048 words cuts the miss rate from
# 14.78% to 9.96% and memory stall time by 1.60x. 4096 words gains a further
# 0.3% and is NOT USABLE anyway -- the index must stay strictly inside the
# 12-bit page offset or `va_df` becomes a null range and the virtually-indexed,
# physically-tagged scheme loses its no-aliasing property. So 11 is both the
# sweet spot and the ceiling.
HASH_BITS = int(os.environ.get('CACHE_HASH_BITS', '11'))
assert 9 <= HASH_BITS <= 11, 'index must stay inside the 12-bit page offset'
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, 'DataCacheFM_dm_fixed.vhdl')

src = open(PARENT).read().replace('\r\n', '\n').split('\n')

# The debug trace process cannot be compiled by GHDL (a std_logic_textio
# write() overload ambiguity) and is dead code in synthesis. The OneChipBook
# copy deleted it for the same reason.
a = next(i for i, l in enumerate(src) if 'print_trace : process' in l)
b = next(i for i, l in enumerate(src) if 'end process print_trace;' in l)
lo = a - 1 if 'translate_off' in src[a - 1] else a
hi = b + 1 if 'translate_on' in src[b + 1] else b
s = '\n'.join(src[:lo] + src[hi + 1:])


# NOTE ON ORDER: the header is inserted LAST. It quotes the very code lines it
# documents, so inserting it first would make those patterns match twice and
# the assertions below would fire on a file that is perfectly fine.
def sub(old, new):
    global s
    assert s.count(old) == 1, 'pattern not found exactly once:\n%s' % old
    s = s.replace(old, new)


sub("    signal we0         : std_logic;",
    """    -- Blocks of 64K words below which memory is CACHEABLE. MUST MATCH the
    -- top level's RAM_TOP_BLK.
    constant ram_top_blk : integer := %d;

    signal mem_cacheable0 : std_logic;   -- address is below RAM_TOP
    signal we0         : std_logic;""" % TOP_BLK)

sub("    cache_en0 <= (tlb_off and not a0_bus1(31)) or (tlb_hit0 and tlb_data0(tlb_tag_ce));",
    """    -- ---- NON-CACHEABLE ABOVE RAM_TOP -- LOAD-BEARING, NOT BELT-AND-BRACES.
    -- memory_top() sizes RAM by storing past the top of it and reading back,
    -- expecting the read to MISMATCH (the top level answers out-of-range reads
    -- with zero and drops the writes). Under write-back with no such gate the
    -- cache absorbs that store and answers the read from the line it just
    -- wrote, so the probe matches and sizing runs past the end of memory.
    --
    -- MEASURED, not theorised: with the gate absent the cached machine printed
    -- `1024KB memory` where the bypassed one printed `512KB memory`, and then
    -- `illegal SYSTEM.BOOT file` -- it had been told it has twice the RAM it
    -- has. The stock 5.0 cache has no equivalent; the OneChipBook's copy grew
    -- one for exactly this reason and calls it mandatory under write-back.
    cache_en0 <= ((tlb_off and not a0_bus1(31))
                  or (tlb_hit0 and tlb_data0(tlb_tag_ce))) and mem_cacheable0;

    -- The compare spans every address bit the top level decodes (address_size
    -- is the top's ADDR_BITS: 21 on the 9K, 22 on the 20K since the IGD480
    -- planes), so the pages above the SDRAM are non-cacheable too.
    mem_cacheable0 <= '0' when a0_bus1(address_size - 1 downto 16) >=
                               conv_std_logic_vector(ram_top_blk, address_size - 16)
                      else '1';""")

sub('    constant cache_hash_bits : integer := 9;',
    '    constant cache_hash_bits : integer := %d;' % HASH_BITS)

# The cache RAMs are instantiated with NO generic map, so they take BlockRam's
# default depth of 2**9. Widening the index without widening them would index
# 2048 sets into a 512-entry RAM -- silent aliasing. The TLB instances are
# deliberately left alone: tlb_hash_bits is unchanged.
sub('''    cache_keys : entity work.BlockRam
	port map (''',
    '''    cache_keys : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
	port map (''')

sub('''    cache_data : entity work.BlockRam
	port map (''',
    '''    cache_data : entity work.BlockRam
        generic map (ADDR_W => cache_hash_bits, DATA_W => 32)
	port map (''')

sub('    signal we0         : std_logic;',
    '''    signal store_ok0   : std_logic;   -- cacheable store to a mapped page
    signal absorb0     : std_logic;   -- write the store into its line NOW
    signal we0         : std_logic;''')

sub('    we0dat <= we0 or (a0_write and not stall);',
    '''    -- ---- STORE ABSORB, DEFERRED UNTIL THE OUTCOME IS KNOWN --------------
    -- Was: we0dat <= we0 or (a0_write and not stall) -- write the store into
    -- the line in the cycle the CPU presents it, one cycle BEFORE the tag
    -- comparison in CACHE. That destroys a dirty victim before the write-back
    -- reads it. See the header.
    --
    -- A store may be absorbed only where the line is genuinely its target: in
    -- CACHE when it HIT or the victim is clean, and in FLUSH on the ack, once
    -- the dirty victim is safely in memory. store_ok0 carries the same terms
    -- the FSM uses to choose its absorb branch, so the two cannot disagree.
    -- Written with explicit '1' comparisons rather than `and` chains so that
    -- these can never be 'U' or 'X'. That is not tidiness: tlb_hit0 and the
    -- TLB's cacheable bit are undefined until the OS sets the translation base
    -- (the 5.0 cache does not reset `base`), and an 'U' reaching we0dat makes
    -- the RAM write enable undefined for the whole of early boot. The stock
    -- code was immune by accident, because it drove we0dat from a0_write --
    -- a clean CPU strobe. Reproduced: an `and`-chain version diverged from the
    -- bypass reference at architectural event 37.
    -- cache_en0, NOT the TLB's cacheable bit (here, in the valid bit and
    -- twice in the FSM): a store is absorbed -- the line goes dirty, written
    -- back on eviction -- exactly when its address is cacheable, which is the
    -- condition loads already use: with the TLB off, RAM below the top with
    -- bit 31 clear; with the TLB on, the page's bit plus the RAM-top gate. The
    -- 5.0 code read tlb_data0(tlb_tag_ce) unconditionally. With the TLB off
    -- nobody ever writes the TLB RAM, so that bit is 'U' in GHDL -- every
    -- '= 1' test fails and the sim ran write-through -- but on silicon it
    -- read 1: the hardware ran a write-back mode no simulation ever did, I/O
    -- stores were written through only because the RAM happened to read 0 at
    -- their index, and the split cache lost a store that snoop-hits an
    -- instruction line over a dirty victim. Found on the Tang Nano 20K
    -- 2026-10-26 (ROADMAP direction 4 q. 6). WRITETHROUGH=1 in
    -- mk_datacache_split.py (build.sh CACHE=wt) restores write-through.
    store_ok0 <= '1' when a0_write1 = '1' and tlb_hit0 = '1' and cache_en0 = '1'
                 else '0';

    absorb0 <= '1' when store_ok0 = '1' and
                        ((rd0_state = CACHE and (cache_hit0 = '1' or
                                                 do0_keys(cache_dirty) = '0'))
                         or (rd0_state = FLUSH and ack_any = '1'))
               else '0';

    we0dat <= we0 or absorb0;''')

sub("    cache_ready0 <= cache_hit0 and (not a0_write1 or do0_keys(cache_dirty));",
    """    -- A STORE IS NEVER "READY" IN THE CACHE CYCLE.
    --
    -- Was: cache_hit0 and (not a0_write1 or do0_keys(cache_dirty)) -- so a
    -- store that hit an already-dirty line completed in this very cycle. That
    -- is what makes deferring the absorb impossible, because
    --
    --     cache_hash0 <= a0_bus(...) when d0_ready_i = '1' else a0_bus1(...)
    --
    -- switches the RAM index to the NEXT access the moment d0_ready_i rises.
    -- Absorbing then writes the store into some other line. (Observed: the
    -- deferred-absorb cache diverged from the bypass reference at
    -- architectural event 37 until this changed.)
    --
    -- Holding stores un-ready for one cycle keeps the index on a0_bus1 while
    -- the line is written, and costs one cycle only for repeated stores to an
    -- already-dirty line. This is what the OneChipBook cache does --
    -- `cache_ready0 <= cache_hit0 and not a0_write1` -- and for this reason.
    cache_ready0 <= cache_hit0 and not a0_write1;""")

sub("""                elsif do0_keys(cache_dirty) = '1' then
                    rd0_state <= FLUSH;""",
    """                -- cache_hit0 = '0' is now REQUIRED here. Previously a store
                -- that hit a dirty line was caught by the cache_ready0 branch
                -- above and never reached this test; with stores no longer
                -- ready in CACHE it would fall through to here and FLUSH the
                -- very line it just hit. Only a MISS evicts.
                elsif cache_hit0 = '0' and do0_keys(cache_dirty) = '1' then
                    rd0_state <= FLUSH;""")

sub('    di0_data <= dat_i when rd0_state = READ else d0_in;',
    '''    -- d0_in1, not d0_in: the absorb now happens one or more cycles after the
    -- CPU issued the store, so it must use the LATCHED store data. d0_in1 is
    -- held for the whole stalled access, which is exactly the window needed.
    di0_data <= dat_i when rd0_state = READ else d0_in1;''')

sub('library ieee;', '''-- ===========================================================================
-- TANG NANO 9K FORK of ../../../vm/vhdl/5.0/cpu/DataCacheFM.vhdl -- direct-mapped,
-- write-back, with the STORE-ABSORB ORDER CORRECTED.
--
-- THE BUG THIS FIXES (found 2026-07-28, reproduced twice)
--
-- The 5.0 cache writes a store's data into cache_data in the cycle the CPU
-- presents it:
--
--     we0dat <= we0 or (a0_write and not stall);
--
-- That is one cycle BEFORE the tag comparison, which happens in state CACHE.
-- So the resident line's data is destroyed before the FSM knows whether the
-- store hit it. If the victim was DIRTY, the write-back that follows reads a
-- line whose data is already the new store's -- and sends the WRONG DATA to
-- the RIGHT ADDRESS. Silent memory corruption, at a location the program is
-- not writing.
--
-- Reproduced in sim/tb_datacache_dm.vhdl:
--
--     store SRC = 5555AAAA    (hit, absorbed, line now dirty)
--     store DST = 12345678    (same set, different tag -> evicts SRC)
--     -> write-back: adr = SRC, dat = 12345678   <-- SRC clobbered in memory
--
-- And in a full boot: sim/ab_cpu_stream.sh runs the cached and the truly
-- bypassed machine side by side and compares the CPU-side stream event for
-- event. They agree for 196,655 events and then the cached machine reads
-- 00000000 where the bypassed one reads 000000A0 -- inside a block copy whose
-- source and destination differ by 0x10000 and therefore collide in every set.
--
-- THE FIX. Absorb the store only once the outcome is known:
--
--   store HIT                -> absorb in CACHE (the line IS the target)
--   store MISS, clean victim -> absorb in CACHE (allocate over it; the line is
--                               one word, so there is nothing to refill)
--   store MISS, dirty victim -> DO NOT absorb yet. FLUSH reads the victim
--                               intact; absorb on the flush's ack.
--   non-cacheable / faulting -> never absorbed; goes to memory as before
--
-- The data source becomes d0_in1, the store data LATCHED when the CPU issued
-- it, because by the time it is written the CPU has been stalled for cycles.
--
-- This is the discipline the OneChipBook's 2-way cache adopted (its we0upd and
-- MARK states), applied to the direct-mapped design because the 2-way version
-- costs 9,414 logic units on Gowin against 636 (doc/DESIGN.md section 4b), so
-- the 9K cannot simply inherit that file.
--
-- The fork exists so 5.0/cpu/DataCacheFM.vhdl stays untouched for the other
-- ports -- the same reason onechipbook keeps its own copy. NOTE: the
-- bug is in the 5.0 file too. Whether a platform ever reaches it depends on
-- its TLB use: with base = 0 the cache runs in tlb_off mode, where stores are
-- written through and invalidate their line, so no line is ever dirty and the
-- fault cannot be expressed.
--
-- GENERATED by src/mk_datacache_dm.py -- run that rather than editing this
-- file, so the fork cannot silently drift from its parent.
-- ===========================================================================

library ieee;''')


# `base` starts at zero: on silicon every register powers up 0, so the TLB is
# off from the first cycle; in GHDL it was 'U', so tlb_off was '0' and every
# boot sim ran a mode the hardware never did. Same init for both now.
sub("""    signal base        : std_logic_vector(address_size - 1 downto va_page'low);""",
    """    signal base        : std_logic_vector(address_size - 1 downto va_page'low) := (others => '0');""")

# With the TLB off, the TLB's cacheable bit must not steer stores (see the
# comment at store_ok0): the two FSM branches that end a store without a
# memory write, and the valid bit a store writes into its line.
fsm_old = """                elsif a0_write1 = '1' and (tlb_hit0 = '0' or tlb_data0(tlb_tag_ce) = '1') then"""
fsm_new = """                elsif a0_write1 = '1' and (tlb_hit0 = '0' or cache_en0 = '1') then"""
assert s.count(fsm_old) == 2, 'expected the store branch twice (CACHE and FLUSH), found %d' % s.count(fsm_old)
s = s.replace(fsm_old, fsm_new)
sub("""    di0_keys(cache_valid) <= ack_i when rd0_state = READ else tlb_hit0 and tlb_data0(tlb_tag_ce) and a0_write1;""",
    """    di0_keys(cache_valid) <= ack_i when rd0_state = READ else tlb_hit0 and cache_en0 and a0_write1;""")

open(OUT, 'w').write(s)
print('wrote %s (%d lines)' % (OUT, len(s.split('\n'))))
