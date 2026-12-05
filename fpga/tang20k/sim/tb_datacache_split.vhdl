library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- ===========================================================================
-- TANG NANO 20K COPY of the 9K's tb_datacache_dm.vhdl (branch tang-nano-9k-psram)
-- for the SPLIT cache in the mode the machine really runs -- the TLB OFF --
-- which the original never tested (its first act is setbase/settlb). Added in
-- front of the original sequence, on their own addresses so the original is
-- untouched: (A) TLB-off write-back: a store hit is absorbed, a colliding
-- store writes the dirty victim back to ITS address with ITS data, the absorbed
-- store stays readable; (B) a store to the I/O page is written through at
-- once, never absorbed; (C) a store that snoop-hits an instruction line while
-- its victim is dirty: the victim is written back, the store reaches memory
-- and the next fetch sees it (the lost-store defect found on silicon on
-- 2026-10-26, ROADMAP direction 4 q. 6). sim/run_cache_checks.sh runs it with
-- its negative controls.
--
-- Unit test for the 5.0 DIRECT-MAPPED write-back DataCache -- the one the Tang
-- Nano 9K builds, because the OneChipBook's 2-way version costs 9,414 logic
-- units on Gowin against 636 (doc/DESIGN.md section 4b).
--
-- WHY THIS EXISTS. A full-boot A/B (sim/ab_cpu_stream.sh) ran the cached and
-- the truly-bypassed machine side by side and compared the CPU-side access
-- stream event for event. They agree for 196,655 architectural events and then
-- the cached machine reads the WRONG VALUE:
--
--     196655  R 000001BB            R 000001BB
--     196656  D 000000A0            D 00000000     <-- cache returns zero
--
-- The surrounding events are a block copy -- read 0x1B8, write 0x101B8, read
-- 0x1B9, write 0x101B9 ... The two streams differ by 0x10000, and the cache
-- index is the low 9 bits, so EVERY source word and its destination word land
-- in the SAME SET with different tags. The copy therefore evicts on every
-- single word, which is what makes this pattern find the bug so reliably.
--
-- THE MECHANISM under test: the direct-mapped cache absorbs a store into
-- cache_data BEFORE it knows whether the store hit --
--
--     we0dat <= we0 or (a0_write and not stall);
--
-- is asserted in the cycle the CPU presents the store, at cache_hash0 =
-- a0_bus, while the tag comparison only happens in the NEXT cycle (state
-- CACHE). If the resident line was dirty, its data is already gone by the time
-- the FSM decides to evict it -- so the write-back carries the NEW store's
-- data to the OLD line's address. That is silent memory corruption, and it
-- corrupts the SOURCE of a copy loop, which is exactly the observed symptom:
-- a word that read 0xA0 before reads 0 afterwards.
--
-- The checks below are about that machinery, not about "does a load return
-- what was stored" -- the corrupting cache passes that test easily.
--
-- This is vendor-neutral. It runs against BlockRam_sim (Cyclone-faithful) and
-- BlockRam_gowin_sim (Gowin-faithful) alike: the victim's data is destroyed in
-- the RAM ARRAY, so no read-during-write mode can recover it.
-- ===========================================================================

entity tb_datacache_split is
    -- WAYS = 2 (the DWAYS=2 cache, 2026-11-28): the nine checks that need a
    -- collision to EVICT are skipped -- with two ways the colliding line goes
    -- beside the other one; sim/tb_datacache_rand.vhdl covers that geometry's
    -- evictions and write-backs
    generic (WAYS : integer := 1);
end tb_datacache_split;

architecture test of tb_datacache_split is

    constant PERIOD : time := 20 ns;

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal stall : std_logic;
    signal done  : boolean := false;

    signal adr_o : std_logic_vector(31 downto 0);
    signal dat_i : std_logic_vector(31 downto 0) := (others => '0');
    signal dat_o : std_logic_vector(31 downto 0);
    signal we_o, cyc_o, stb_o, lock_o : std_logic;
    signal ack_i : std_logic := '0';
    signal bl_o  : std_logic_vector(1 downto 0);
    signal err_i : std_logic := '0';

    signal a0_bus  : std_logic_vector(31 downto 0) := (others => '0');
    signal a0_read, a0_write, a0_wtlb, a0_wbase : std_logic := '0';
    signal d0_in   : std_logic_vector(31 downto 0) := (others => '0');
    signal d0_out  : std_logic_vector(31 downto 0);
    signal d0_error, d0_ready : std_logic;

    signal a1_bus  : std_logic_vector(31 downto 0) := (others => '0');
    signal a1_read : std_logic := '0';
    signal d1_out  : std_logic_vector(31 downto 0);
    signal d1_error, d1_ready : std_logic;

    signal bus_reads   : integer := 0;
    signal bus_writes  : integer := 0;
    signal last_wr_adr : std_logic_vector(31 downto 0) := (others => '0');
    signal last_wr_dat : std_logic_vector(31 downto 0) := (others => '0');

    -- The real addresses from the boot trace. SRC and DST differ only in bit
    -- 16, so with a 9-bit index they are the same set and different tags --
    -- direct-mapped, so they cannot both be resident.
    constant SRC : std_logic_vector(31 downto 0) := x"000001BB";
    constant DST : std_logic_vector(31 downto 0) := x"000101BB";
    -- A third word, for the coherence test. It must be initialised in init_mem
    -- like the others: driving `mem` from the stimulus process adds a SECOND
    -- DRIVER to a resolved signal, which does not overwrite it but resolves
    -- against it -- every read then comes back 'X' and unrelated checks fail.
    constant CODE : std_logic_vector(31 downto 0) := x"000002BB";
    -- A word that is STORED first and only then fetched -- the order the OS
    -- actually uses when it loads a program and jumps to it, and the one that
    -- the first split-cache attempt failed on hardware.
    -- Low 9 bits must differ from SRC/DST/CODE: the folded `mem` model indexes
    -- on a(8:0) plus bit 16, so 0x3BB would alias onto SRC's 0x1BB and the
    -- test would silently be reading the wrong word.
    constant CODE2 : std_logic_vector(31 downto 0) := x"000000C7";
    -- The TLB-off tests' own words (folded indexes 460/972, 221/733, 535 --
    -- all distinct from SRC/DST/CODE/CODE2 and from each other).
    constant SRC2  : std_logic_vector(31 downto 0) := x"000001CC";
    constant DST2  : std_logic_vector(31 downto 0) := x"000101CC";
    constant CODE3 : std_logic_vector(31 downto 0) := x"000002DD";
    constant CODE3A: std_logic_vector(31 downto 0) := x"000102DD";   -- same set as CODE3
    constant IOREG : std_logic_vector(31 downto 0) := x"FFFFF017";   -- the disk DATA register

    -- Memory is FOLDED to 1024 words: the cache index (bits 8:0) plus bit 16,
    -- the only bit in which SRC and DST differ. A flat 0x40000-word array would
    -- be a 262,144-element signal array, and an oversized signal array is how
    -- sdram_model tried to allocate 31 GB (cyclone-cache-cannot-work). This
    -- keeps SRC and DST distinct, which is all the test needs.
    constant MEM_WORDS : integer := 1024;
    type mem_t is array (0 to MEM_WORDS - 1) of std_logic_vector(31 downto 0);

    function idx(a : std_logic_vector(31 downto 0)) return integer is
    begin
        return conv_integer(unsigned(a(8 downto 0)))
             + 512 * conv_integer(unsigned(a(16 downto 16)));
    end function;

    -- Initialised at declaration, NOT from the stimulus process: `mem` is
    -- driven by the memory process, and a second driver on a resolved signal
    -- does not overwrite it, it resolves against it -- which shows up as 'X'
    -- data and reads as a cache bug that is really a testbench bug.
    function init_mem return mem_t is
        variable m : mem_t := (others => (others => '0'));
    begin
        m(idx(SRC)) := x"000000A0";     -- the value the boot trace expects
        m(idx(DST)) := x"DEAD0000";
        m(idx(CODE)) := x"11112222";
        m(idx(CODE2)) := x"0BAD0BAD";     -- the STALE value in memory
        m(idx(SRC2))  := x"000000A1";
        m(idx(DST2))  := x"DEAD0001";
        m(idx(CODE3)) := x"33334444";
        return m;
    end function;

    signal mem : mem_t := init_mem;

    -- Hex formatter: the failing checks are about WHICH address and WHICH data
    -- a write-back carried, and "FAIL" without the observed value says nothing.
    function hexs(v : std_logic_vector) return string is
        constant D : string(1 to 16) := "0123456789ABCDEF";
        variable r : string(1 to v'length / 4);
        variable n : integer;
        variable b : std_logic_vector(v'length - 1 downto 0) := v;
    begin
        for i in r'range loop
            n := 0;
            for j in 0 to 3 loop
                n := n * 2;
                if b(v'length - 1 - (i - 1) * 4 - j) = '1' then n := n + 1; end if;
            end loop;
            r(i) := D(n + 1);
        end loop;
        return r;
    end function;

    signal errors : integer := 0;

begin

    clk <= not clk after PERIOD / 2 when not done else '0';

    -- Mirrors Kronos.vhdl.
    stall <= (not d0_ready) or (not d1_ready);

    uut : entity work.DataCache
        generic map (address_size => 32)
        port map (
            adr_o => adr_o, dat_i => dat_i, dat_o => dat_o,
            we_o => we_o, cyc_o => cyc_o, stb_o => stb_o, lock_o => lock_o,
            ack_i => ack_i, err_i => err_i, bl_o => bl_o,
            a0_bus => a0_bus, a0_read => a0_read, a0_write => a0_write,
            a0_wtlb => a0_wtlb, a0_wbase => a0_wbase,
            d0_in => d0_in, d0_out => d0_out,
            d0_error => d0_error, d0_ready => d0_ready,
            a1_bus => a1_bus, a1_read => a1_read,
            d1_out => d1_out, d1_error => d1_error, d1_ready => d1_ready,
            stall => stall, clock => clk, reset => reset);

    -- (a read with bl_o /= 0 is a BURST, as the SDRAM controller answers it:
    -- bl_o + 1 sequential words, one ack a cycle -- the 4-word data lines,
    -- DLINE=1; a burst counts as one bus read)
    memory : process (clk)
        variable a : integer;
        variable beat, blen : integer := 0;
    begin
        if rising_edge(clk) then
            ack_i <= '0';
            if cyc_o = '1' and stb_o = '1' and (ack_i = '0' or beat > 0) then
                if beat = 0 then
                    blen := 0;
                    if we_o = '0' and bl_o /= "UU" then blen := conv_integer(unsigned(bl_o)); end if;
                end if;
                a := idx(adr_o) + beat;
                if we_o = '1' then
                    mem(a)      <= dat_o;
                    last_wr_adr <= adr_o;
                    last_wr_dat <= dat_o;
                    bus_writes  <= bus_writes + 1;
                else
                    dat_i     <= mem(a);
                    if beat = 0 then bus_reads <= bus_reads + 1; end if;
                end if;
                ack_i <= '1';
                if beat < blen then beat := beat + 1; else beat := 0; end if;
            end if;
        end if;
    end process;

    stimulus : process

        procedure tick is
        begin
            wait until falling_edge(clk);
        end procedure;

        -- Completion is `stall = '0'`, NOT `d0_ready = '1'`: d0_ready reads '1'
        -- whenever port 0 is merely IDLE, so a d0_ready test would call an
        -- access complete that was never issued.
        procedure access0 (
            constant addr : in  std_logic_vector(31 downto 0);
            constant wr   : in  boolean;
            constant wdat : in  std_logic_vector(31 downto 0);
            variable rdat : out std_logic_vector(31 downto 0)) is
        begin
            a0_bus   <= addr;
            d0_in    <= wdat;
            a0_read  <= '0';
            a0_write <= '0';
            if wr then a0_write <= '1'; else a0_read <= '1'; end if;
            tick;                       -- the rising edge in between took it
            -- Deassert NOW: the 9K's driver held the request through a second
            -- wait, which re-issued every access once it had completed. A
            -- cacheable store's second issue merely hits; an I/O store's goes
            -- to the bus a second time, and the "written through exactly
            -- once" check could not be stated. One request, one access.
            a0_read  <= '0';
            a0_write <= '0';
            while stall = '1' loop tick; end loop;
            rdat := d0_out;
            tick;
        end procedure;

        procedure setbase (
            constant b : in std_logic_vector(31 downto 0)) is
        begin
            a0_wbase <= '1';
            d0_in    <= b;
            tick;
            while stall = '1' loop tick; end loop;
            a0_wbase <= '0';
            tick;
        end procedure;

        -- d0_in carries the physical frame in bits 31:12 and the permission
        -- flags in bits 2:0 (read | write | CACHEABLE), which is the layout
        -- tlb_in destructures.
        procedure settlb (
            constant addr : in std_logic_vector(31 downto 0);
            constant ent  : in std_logic_vector(31 downto 0)) is
        begin
            a0_bus  <= addr;
            d0_in   <= ent;
            a0_wtlb <= '1';
            tick;
            while stall = '1' loop tick; end loop;
            a0_wtlb <= '0';
            tick;
        end procedure;

        procedure load0 (
            constant addr : in  std_logic_vector(31 downto 0);
            variable rdat : out std_logic_vector(31 downto 0)) is
        begin
            access0(addr, false, (31 downto 0 => '0'), rdat);
        end procedure;

        procedure store0 (
            constant addr : in std_logic_vector(31 downto 0);
            constant wdat : in std_logic_vector(31 downto 0)) is
            variable junk : std_logic_vector(31 downto 0);
        begin
            access0(addr, true, wdat, junk);
        end procedure;

        procedure check (
            constant ok  : in boolean;
            constant msg : in string) is
        begin
            if ok then
                report "PASS: " & msg;
            else
                report "FAIL: " & msg severity error;
                errors <= errors + 1;
            end if;
        end procedure;

        -- a check that needs a direct-mapped eviction
        procedure check_ev (
            constant ok  : in boolean;
            constant msg : in string) is
        begin
            if WAYS = 1 then check(ok, msg);
            else report "SKIP (" & integer'image(WAYS) & " ways, no eviction): " & msg; end if;
        end procedure;

        variable v      : std_logic_vector(31 downto 0);
        variable w0     : integer;
    begin
        reset <= '1';
        tick; tick; tick;
        reset <= '0';
        tick; tick;

        -- ---------------------------------------------------------------
        -- Bring the cache up the way the OS does: a non-zero translation base
        -- and TLB entries that mark these pages CACHEABLE.
        --
        -- This is not ceremony, it is the precondition for the bug. With
        -- base = 0 the cache runs in tlb_off mode, where tlb_data0(tlb_tag_ce)
        -- is zero and every store is written straight through to memory and
        -- invalidates its line -- no dirty bit is ever set, so write-back
        -- never happens and nothing can be corrupted. The write-back path only
        -- comes alive once translation is on and a page is marked cacheable,
        -- which is the state the machine is in by the time the boot A/B
        -- diverges. A unit test run in tlb_off mode would pass and prove
        -- nothing.
        --
        -- Note also that reset does NOT clear `base` in the 5.0 cache -- it
        -- starts as 'U' -- whereas the OneChipBook copy initialises it at
        -- declaration.
        -- ===============================================================
        -- (A) THE TLB OFF -- the mode this OS runs (it never writes rg_tlb or
        --     rg_base). Write-back for cacheable RAM, by the address alone.
        -- ===============================================================
        load0(SRC2, v);
        check(v = x"000000A1", "TLB off: load of SRC2 returns memory's value");
        store0(SRC2, x"5555AAA1");
        check(mem(idx(SRC2)) = x"000000A1",
              "TLB off: a store hit is ABSORBED (memory still holds the old value)");
        w0 := bus_writes;
        store0(DST2, x"12345671");
        check_ev(bus_writes > w0, "TLB off: the dirty victim is written back");
        check_ev(idx(last_wr_adr) = idx(SRC2), "TLB off: write-back went to SRC2's address");
        check_ev(last_wr_dat = x"5555AAA1", "TLB off: write-back carried SRC2's data");
        check_ev(mem(idx(SRC2)) = x"5555AAA1", "TLB off: SRC2 in memory holds what was stored");
        load0(DST2, v);
        check(v = x"12345671", "TLB off: the store absorbed after a FLUSH is readable");
        -- ===============================================================
        -- (B) A store to the I/O page (bit 31 set, above the RAM top) must
        --     reach the bus at once -- the devices live there.
        -- ===============================================================
        w0 := bus_writes;
        store0(IOREG, x"000000AB");
        check(bus_writes = w0 + 1, "TLB off: an I/O store is written through at once");
        check(last_wr_adr = IOREG and last_wr_dat = x"000000AB",
              "TLB off: the I/O store carried its own address and data");
        w0 := bus_reads;
        load0(IOREG, v);
        check(bus_reads = w0 + 1, "TLB off: an I/O load goes to the bus (never served from a line)");
        -- ===============================================================
        -- (C) THE LOST STORE: a store that snoop-hits an instruction line
        --     while its data-cache victim is dirty.
        -- ===============================================================
        a1_bus  <= CODE3;
        a1_read <= '1';
        tick;
        while stall = '1' loop tick; end loop;
        tick;
        while stall = '1' loop tick; end loop;
        v := d1_out;
        a1_read <= '0';
        check(v = x"33334444", "snoop/dirty: fetch of CODE3 reads memory's value");
        store0(CODE3A, x"A11A5A5A");       -- same set, other tag: absorbed, DIRTY
        check(mem(idx(CODE3A)) = x"00000000", "snoop/dirty: CODE3A's store is absorbed (dirty)");
        w0 := bus_writes;
        store0(CODE3, x"C0DE0003");        -- snoop hit on CODE3 + dirty victim CODE3A
        report "OBSERVED after the snooped store over a dirty victim: mem(CODE3A)="
             & hexs(mem(idx(CODE3A))) & " mem(CODE3)=" & hexs(mem(idx(CODE3)))
             & " bus writes +" & integer'image(bus_writes - w0);
        check_ev(mem(idx(CODE3A)) = x"A11A5A5A", "snoop/dirty: the dirty victim CODE3A was written back");
        check(mem(idx(CODE3)) = x"C0DE0003", "snoop/dirty: THE SNOOPED STORE REACHED MEMORY (not lost)");
        tick; tick; tick;
        a1_bus  <= CODE3;
        a1_read <= '1';
        tick;
        while stall = '1' loop tick; end loop;
        tick;
        while stall = '1' loop tick; end loop;
        v := d1_out;
        a1_read <= '0';
        check(v = x"C0DE0003", "snoop/dirty: THE NEXT FETCH OF CODE3 SEES THE STORE");
        -- ===============================================================
        -- The original sequence, with the TLB on, unchanged from here.
        -- ===============================================================
        setbase(x"00001000");
        settlb(SRC, x"00000007");    -- frame 0x00000, re|we|ce
        settlb(DST, x"00010007");    -- frame 0x00010, re|we|ce

        -- ---------------------------------------------------------------
        -- THE COPY LOOP, one word of it, exactly as the boot trace does it.
        -- ---------------------------------------------------------------

        -- 1. Read the source word. This allocates SRC into the set, clean.
        load0(SRC, v);
        check(v = x"000000A0", "load of SRC returns memory's value");

        -- 2. Store to the destination. Same set, different tag, so this MISSES
        --    on the resident SRC line. SRC is clean, so nothing may be written
        --    back -- and above all SRC's memory word must not be touched.
        w0 := bus_writes;
        store0(DST, x"000000A0");
        check(mem(idx(SRC)) = x"000000A0",
              "SRC IN MEMORY IS UNTOUCHED by a store to a colliding address");

        -- 3. Read the source word again -- the next iteration of a copy loop
        --    that revisits, or simply any later reader. This is the read that
        --    returned 0 instead of 0xA0 in the full-boot A/B.
        load0(SRC, v);
        check(v = x"000000A0", "SRC still reads 0xA0 after the colliding store");

        -- ---------------------------------------------------------------
        -- The same collision with a DIRTY victim -- the corrupting case.
        -- ---------------------------------------------------------------

        -- 4. Make the SRC line dirty by storing to it (a store that HITS is
        --    absorbed into the cache and the line is marked dirty).
        store0(SRC, x"5555AAAA");
        report "OBSERVED after store-hit on SRC: mem(SRC)=" & hexs(mem(idx(SRC)))
             & " mem(DST)=" & hexs(mem(idx(DST)))
             & " last_wr adr=" & hexs(last_wr_adr) & " dat=" & hexs(last_wr_dat);
        check(mem(idx(SRC)) = x"000000A0",
              "absorbed store leaves memory holding the OLD value (line is dirty)");

        -- 5. Now store to DST. It misses on a DIRTY victim, so the victim must
        --    be written back -- to SRC's address, with SRC's data (0x5555AAAA).
        --    If the cache absorbed the DST store into the line before checking
        --    the tag, the write-back carries DST's data instead, and SRC is
        --    silently corrupted in memory.
        w0 := bus_writes;
        store0(DST, x"12345678");
        report "OBSERVED after colliding store to DST: last_wr adr=" & hexs(last_wr_adr)
             & " dat=" & hexs(last_wr_dat)
             & " mem(SRC)=" & hexs(mem(idx(SRC))) & " mem(DST)=" & hexs(mem(idx(DST)));
        check_ev(bus_writes > w0, "dirty victim is written back");
        check_ev(idx(last_wr_adr) = idx(SRC),
              "write-back went to SRC's address");
        check_ev(last_wr_dat = x"5555AAAA",
              "WRITE-BACK CARRIED SRC's DATA, not the colliding store's");
        check_ev(mem(idx(SRC)) = x"5555AAAA",
              "SRC in memory holds what was stored to SRC");

        -- 6. And the value is still readable afterwards.
        load0(SRC, v);
        check(v = x"5555AAAA", "SRC reads back what was stored to it");

        -- 7. THE STORE ABSORBED VIA THE FLUSH PATH MUST BE READABLE.
        --    Step 5's store to DST missed on a dirty victim, so it was absorbed
        --    only after the write-back completed. If that absorb wrote the
        --    wrong line -- or never happened -- this load misses and returns
        --    MEMORY's stale value instead, which is precisely the symptom seen
        --    in the full boot: one word of a copy loop reading the value that
        --    was in memory rather than the one the program stored.
        w0 := bus_reads;
        load0(DST, v);
        report "OBSERVED load of DST: got " & hexs(v)
             & " (memory holds " & hexs(mem(idx(DST))) & ")";
        check(v = x"12345678",
              "the store absorbed after a FLUSH is readable (not lost)");

        -- (No "still dirty in the cache" check here: step 6's load of SRC
        -- misses and evicts DST, so by this point memory legitimately holds
        -- DST's value. An earlier version of this test asserted the opposite
        -- and failed on a cache that was behaving correctly.)

        -- 9. I/D COHERENCE -- the property the unified cache gave for free and
        --    a split one must earn. Fetch a word through port 1 so it is
        --    cached there, then STORE to that same address through port 0, and
        --    fetch it again: the new value must come back. Without the snoop
        --    the instruction side keeps the stale line, and this OS loads code
        --    as data -- so the failure is a crash, not a slowdown.
        a1_bus  <= CODE;
        a1_read <= '1';
        tick;
        while stall = '1' loop tick; end loop;
        tick;
        while stall = '1' loop tick; end loop;
        v := d1_out;
        report "OBSERVED fetch of CODE: " & hexs(v);
        check(v = x"11112222", "instruction fetch reads memory's value");

        store0(CODE, x"CAFEF00D");       -- data side overwrites that word
        tick; tick; tick;

        a1_bus  <= CODE;
        a1_read <= '1';
        tick;
        while stall = '1' loop tick; end loop;
        tick;
        while stall = '1' loop tick; end loop;
        v := d1_out;
        a1_read <= '0';
        report "OBSERVED fetch of CODE after a data store: " & hexs(v);
        check(v = x"CAFEF00D",
              "SPLIT-CACHE COHERENCE: the fetch side sees the data store");

        -- 10. LOAD-THEN-EXECUTE. The booter stores code into memory long
        --     before any of it is fetched, so the store is never snooped --
        --     there is nothing in the instruction cache to snoop against yet.
        --     The word sits DIRTY in the data cache while memory holds the old
        --     one. A fetch must still see the new value, which means the
        --     instruction refill has to look in the data cache. Without that,
        --     hardware printed "Loaded OK" and stopped.
        store0(CODE2, x"C0DE0001");
        tick; tick; tick;

        a1_bus  <= CODE2;
        a1_read <= '1';
        tick;
        while stall = '1' loop tick; end loop;
        tick;
        while stall = '1' loop tick; end loop;
        v := d1_out;
        a1_read <= '0';
        report "OBSERVED fetch of freshly stored CODE2: " & hexs(v)
             & "  (memory still holds " & hexs(mem(idx(CODE2))) & ")";
        check(v = x"C0DE0001",
              "LOAD-THEN-EXECUTE: a fetch sees code that is still dirty in the data cache");

        report "=== errors: " & integer'image(errors) & " ===";
        assert errors = 0
            report "tb_datacache_split FAILED" severity failure;
        done <= true;
        wait;
    end process;

end architecture test;
