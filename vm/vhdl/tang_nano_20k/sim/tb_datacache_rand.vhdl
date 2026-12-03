library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- ===========================================================================
-- tb_datacache_rand -- the split cache against a flat memory model, with the
-- TLB off (the machine's mode), for ANY data-side geometry (2026-11-28, written
-- for the second data way, DWAYS=2 in src/mk_datacache_split.py).
--
-- tb_datacache_split.vhdl's directed checks are built on collisions that
-- evict, so with two ways some of them legitimately cannot happen. This test
-- does not care WHICH line is replaced: random loads, stores, I/O loads and
-- stores on port 0 over a pool of 6 tags x 4 sets (so both the 2-way data side
-- and the direct-mapped instruction side evict all the time), while port 1
-- keeps fetching another pool word, as the CPU's fetch unit does; the memory
-- answers after a random 0..4 cycles. Every load and every fetch must return
-- the last value stored to its word (coherence included: code is stored as
-- data and then fetched); an I/O store must reach the bus at once; and at the
-- end every pool line is forced out and memory must hold every stored value --
-- a write-back to the wrong address, with the wrong data, or never, fails it.
-- sim/run_cache_checks.sh runs it on both geometries and against mutated
-- caches (the negative controls).
-- BURSTS (2026-11-28, for the one-cycle stores): one op in ten is a burst of
-- 2..8 back-to-back loads and stores issued as the CPU issues them -- the next
-- request goes out in the very cycle the previous one completes (stall low),
-- each load's data checked in its completion cycle -- which the one-op-at-a-
-- time procedure never produces: it waits a cycle after every completion.
-- BYTES (2026-11-29, for the byte store, BYTEST=1): half the stores -- single,
-- in bursts and to I/O -- are BYTE stores (a0_byte, a random lane, garbage in
-- d0_in's upper 24 bits): the word must change in that byte alone, and an I/O
-- byte store must read its word from the bus and write it back merged, once.
-- CLEAN (2026-11-30, for the clean walk, DCLEAN=1): one op in fifty, the fetch
-- port busy meanwhile, is a store to the clean register (clean_req raised while
-- it is on the bus, as the 20K's top does for I/O word 058h); once it completes,
-- memory must hold the last value stored to EVERY pool word, and a second clean
-- at once must write nothing but its own register. One pool set (5E1h) is in
-- the upper half of the 2048 sets, so a walk that stops halfway is caught.
-- LINE (2026-12-03, for the 4-word data lines, DLINE=1): the memory answers a
-- read with bl_o /= 0 as the SDRAM controller does -- bl_o + 1 sequential words,
-- one ack a cycle, the request held through the last -- and the pool puts two
-- words in one line (1B8h, 1BBh), covers every word offset (1B8h 0, 3E1h 1,
-- 2C6h 2, 1BBh 3: a write-back that gets its FIRST word wrong is seen only at
-- offset 0), keeps every line's neighbours apart in the folded memory (the
-- default pool's 0C7h line would fold onto 2C4h), and moves the I/O register
-- into the 1B8h line's set, where an I/O access touching a tag is seen.
-- ===========================================================================

entity tb_datacache_rand is
    generic (N_OPS : integer := 4000; SEED : integer := 20261128; BURSTS : boolean := true;
             BYTES : boolean := false; CLEAN : boolean := false; LINE : boolean := false);
end tb_datacache_rand;

architecture test of tb_datacache_rand is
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
    signal err_i : std_logic := '0';
    signal bl_o  : std_logic_vector(1 downto 0);

    signal a0_bus  : std_logic_vector(31 downto 0) := (others => '0');
    signal a0_read, a0_write, a0_wtlb, a0_wbase : std_logic := '0';
    signal a0_byte : std_logic := '0';
    signal clean_req : std_logic;
    signal a0_lane : std_logic_vector(1 downto 0) := "00";
    signal bw_ok   : std_logic;
    signal d0_in   : std_logic_vector(31 downto 0) := (others => '0');
    signal d0_out  : std_logic_vector(31 downto 0);
    signal d0_error, d0_ready : std_logic;
    signal a1_bus  : std_logic_vector(31 downto 0) := (others => '0');
    signal a1_read : std_logic := '0';
    signal d1_out  : std_logic_vector(31 downto 0);
    signal d1_error, d1_ready : std_logic;

    signal bus_reads, bus_writes : integer := 0;
    signal last_wr_adr, last_wr_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal last_rd_dat : std_logic_vector(31 downto 0) := (others => '0');
    -- the I/O register's own traffic: the I/O checks count these, not all bus
    -- cycles (a write buffer, WBUF=1, may drain before an I/O access starts)
    signal io_reads, io_writes : integer := 0;
    signal io_wr_dat, io_rd_dat : std_logic_vector(31 downto 0) := (others => '0');

    -- memory folded to 8192 words: the low 9 bits (each pool set is distinct
    -- there) and bits 19..16 (the tags)
    constant MEM_WORDS : integer := 8192;
    type mem_t is array (0 to MEM_WORDS - 1) of std_logic_vector(31 downto 0);
    function idx(a : std_logic_vector(31 downto 0)) return integer is
    begin
        return conv_integer(unsigned(a(8 downto 0))) + 512 * conv_integer(unsigned(a(19 downto 16)));
    end function;
    function initv(k : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(k, 16) & conv_std_logic_vector((k * 40503 + 977) mod 65536, 16);
    end function;
    function init_mem return mem_t is
        variable m : mem_t;
    begin
        for k in 0 to MEM_WORDS - 1 loop m(k) := initv(k); end loop;
        return m;
    end function;
    signal mem : mem_t := init_mem;

    type sets_t is array (0 to 3) of integer;
    function set3 return integer is      -- CLEAN: a set the walk reaches only after 1024
    begin
        if CLEAN then return 16#5E1#; else return 16#3E1#; end if;
    end function;
    function sets_of return sets_t is
    begin
        if LINE then return (16#1B8#, 16#1BB#, 16#2C6#, set3); end if;
        return (16#1BB#, 16#2C4#, 16#0C7#, set3);
    end function;
    constant SETS : sets_t := sets_of;
    constant NTAG : integer := 6;
    function ioreg_of return std_logic_vector is
    begin
        if LINE then return x"FFFFF1BA"; end if;     -- the 1B8h line's set
        return x"FFFFF017";
    end function;
    constant IOREG : std_logic_vector(31 downto 0) := ioreg_of;
    constant CLEANREG : std_logic_vector(31 downto 0) := x"FFFFF058";

    function pool(k : integer) return std_logic_vector is     -- k in 0 .. 4*NTAG-1
    begin
        return conv_std_logic_vector(SETS(k mod 4) + (k / 4) * 65536, 32);
    end function;

    -- the word w with byte `lane` replaced by b's low byte (byte 0 = bits 7..0)
    function bmerge(w, b : std_logic_vector(31 downto 0); lane : integer) return std_logic_vector is
        variable r : std_logic_vector(31 downto 0) := w;
    begin
        r(8 * lane + 7 downto 8 * lane) := b(7 downto 0);
        return r;
    end function;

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
begin
    clk <= not clk after PERIOD / 2 when not done else '0';
    stall <= (not d0_ready) or (not d1_ready);           -- as Kronos.vhdl
    clean_req <= '1' when cyc_o = '1' and stb_o = '1' and we_o = '1' and adr_o = CLEANREG else '0';

    uut : entity work.DataCache
        generic map (address_size => 32)
        port map (
            adr_o => adr_o, dat_i => dat_i, dat_o => dat_o,
            we_o => we_o, cyc_o => cyc_o, stb_o => stb_o, lock_o => lock_o,
            ack_i => ack_i, err_i => err_i, bl_o => bl_o,
            a0_bus => a0_bus, a0_read => a0_read, a0_write => a0_write,
            a0_wtlb => a0_wtlb, a0_wbase => a0_wbase,
            a0_byte => a0_byte, a0_lane => a0_lane, bw_ok => bw_ok,
            d0_in => d0_in, d0_out => d0_out, d0_error => d0_error, d0_ready => d0_ready,
            a1_bus => a1_bus, a1_read => a1_read,
            d1_out => d1_out, d1_error => d1_error, d1_ready => d1_ready,
            stall => stall, clock => clk, reset => reset, clean_req => clean_req);

    -- the memory: answers after 0..4 extra cycles, then one idle cycle (as the
    -- SDRAM controller's S_GAP)
    memory : process (clk)
        variable a : integer;
        variable busy : boolean := false;
        variable wait_n : integer := 0;
        variable beat, blen : integer := 0;     -- a burst read: the beat, the words - 1
        variable lf : std_logic_vector(15 downto 0) := x"ACE1";
    begin
        if rising_edge(clk) then
            ack_i <= '0';
            if cyc_o = '1' and stb_o = '1' and (ack_i = '0' or beat > 0) then
                if not busy then
                    busy := true;
                    lf := lf(14 downto 0) & (lf(15) xor lf(13) xor lf(12) xor lf(10));
                    wait_n := conv_integer(unsigned(lf(2 downto 0))) mod 5;
                    beat := 0; blen := 0;
                    if we_o = '0' and bl_o /= "UU" then blen := conv_integer(unsigned(bl_o)); end if;
                end if;
                if wait_n > 0 then
                    wait_n := wait_n - 1;
                else
                    a := idx(adr_o) + beat;
                    if we_o = '1' then
                        mem(a) <= dat_o;
                        last_wr_adr <= adr_o; last_wr_dat <= dat_o;
                        bus_writes <= bus_writes + 1;
                        if adr_o = IOREG then io_writes <= io_writes + 1; io_wr_dat <= dat_o; end if;
                    else
                        dat_i <= mem(a);
                        last_rd_dat <= mem(a);
                        if adr_o = IOREG then io_reads <= io_reads + 1; io_rd_dat <= mem(a); end if;
                        if beat = 0 then bus_reads <= bus_reads + 1; end if;   -- a burst is one read
                    end if;
                    ack_i <= '1';
                    if beat < blen then beat := beat + 1; else beat := 0; busy := false; end if;
                end if;
            end if;
        end if;
    end process;

    stimulus : process
        type sh_t is array (0 to 4 * NTAG - 1) of std_logic_vector(31 downto 0);
        variable shadow : sh_t;
        variable seedv  : std_logic_vector(31 downto 0) := conv_std_logic_vector(SEED, 32);
        variable r, k, fk, op, nerr, nfetch, nload, nstore, nio, nburst, nbyte, lane, ncl : integer := 0;
        variable r0 : integer := 0;
        variable v, v1, wv : std_logic_vector(31 downto 0);
        variable w0 : integer;

        impure function rnd return integer is            -- an LFSR, 16 steps a draw: 24 bits
        begin
            for i in 1 to 16 loop
                seedv := seedv(30 downto 0) & (seedv(31) xor seedv(21) xor seedv(1) xor seedv(0));
            end loop;
            return conv_integer(unsigned(seedv(23 downto 0)));
        end function;

        procedure tick is begin wait until falling_edge(clk); end procedure;

        procedure fail(msg : string) is
        begin
            nerr := nerr + 1;
            if nerr <= 12 then report "FAIL: " & msg severity error; end if;
        end procedure;

        -- one port-0 access (the fetch port as it is set by the caller)
        procedure access0(addr : std_logic_vector(31 downto 0); wr : boolean;
                          wdat : std_logic_vector(31 downto 0); rdat : out std_logic_vector(31 downto 0);
                          byte : boolean := false; bl : integer := 0) is
        begin
            a0_bus <= addr; d0_in <= wdat;
            if wr then a0_write <= '1'; a0_read <= '0'; else a0_read <= '1'; a0_write <= '0'; end if;
            if byte then a0_byte <= '1'; else a0_byte <= '0'; end if;
            a0_lane <= conv_std_logic_vector(bl, 2);
            tick;
            a0_read <= '0'; a0_write <= '0'; a0_byte <= '0';
            while stall = '1' loop tick; end loop;
            rdat := d0_out;
            tick;
        end procedure;

        -- a burst of n back-to-back port-0 ops, the fetch port on pool(fk) meanwhile
        procedure burst(n : integer; fk : integer) is
            variable left : integer := n;
            variable infl, infl_load : boolean := false;
            variable infl_k, kk, r2, guard : integer := 0;
            variable want, bv : std_logic_vector(31 downto 0);
        begin
            loop
                if stall = '0' then
                    if infl then                    -- completes at the coming edge
                        if infl_load and d0_out /= want then
                            fail("burst load " & hexs(pool(infl_k)) & " got " & hexs(d0_out) & " want " & hexs(want));
                        end if;
                        infl := false;
                    end if;
                    if left > 0 then                -- the next one goes out now
                        r2 := rnd;
                        kk := r2 mod (4 * NTAG);
                        if kk = fk then kk := (kk + 1) mod (4 * NTAG); end if;
                        a0_bus <= pool(kk);
                        if (r2 / 64) mod 2 = 0 then
                            a0_read <= '1'; a0_write <= '0'; a0_byte <= '0';
                            infl_load := true; want := shadow(kk);
                            nload := nload + 1;
                        else
                            bv := conv_std_logic_vector(rnd mod 65536, 16) & conv_std_logic_vector(rnd mod 65536, 16);
                            d0_in <= bv; a0_write <= '1'; a0_read <= '0';
                            if BYTES and (r2 / 128) mod 2 = 1 then        -- a byte store
                                a0_byte <= '1'; a0_lane <= conv_std_logic_vector((r2 / 256) mod 4, 2);
                                shadow(kk) := bmerge(shadow(kk), bv, (r2 / 256) mod 4);
                                nbyte := nbyte + 1;
                            else
                                a0_byte <= '0';
                                shadow(kk) := bv;
                            end if;
                            infl_load := false;
                            nstore := nstore + 1;
                        end if;
                        infl := true; infl_k := kk; left := left - 1;
                    else
                        a0_read <= '0'; a0_write <= '0'; a0_byte <= '0';
                        exit when not infl;
                    end if;
                end if;
                tick;
                guard := guard + 1;
                if guard > 4000 then fail("burst hung"); exit; end if;
            end loop;
            a0_read <= '0'; a0_write <= '0'; a0_byte <= '0';
        end procedure;

        -- the fetch port's word, re-fetched after the port-0 access is over
        procedure fetch_result(rdat : out std_logic_vector(31 downto 0)) is
        begin
            tick;
            while stall = '1' loop tick; end loop;
            tick;
            while stall = '1' loop tick; end loop;
            rdat := d1_out;
        end procedure;
    begin
        for i in 0 to 4 * NTAG - 1 loop shadow(i) := initv(idx(pool(i))); end loop;
        reset <= '1'; tick; tick; tick; reset <= '0'; tick; tick;

        for n in 1 to N_OPS loop
            r := rnd;
            op := r mod 100;
            k := (r / 100) mod (4 * NTAG);
            fk := (r / 3000) mod (4 * NTAG);
            if op < 90 then
                -- the fetch port works on another pool word meanwhile
                if op < 80 and fk = k then fk := (fk + 1) mod (4 * NTAG); end if;
                a1_bus <= pool(fk); a1_read <= '1';
            else
                a1_read <= '0';                 -- I/O: the bus counts must be its own
            end if;
            if op < 40 then                                         -- load
                access0(pool(k), false, x"00000000", v);
                nload := nload + 1;
                if v /= shadow(k) then
                    fail("op " & integer'image(n) & " load " & hexs(pool(k)) & " got " & hexs(v) & " want " & hexs(shadow(k)));
                end if;
            elsif op < 80 then                                      -- store
                wv := conv_std_logic_vector(rnd mod 65536, 16) & conv_std_logic_vector(rnd mod 65536, 16);
                if BYTES and (r / 700000) mod 2 = 1 then                -- a byte store
                    lane := rnd mod 4;
                    access0(pool(k), true, wv, v, true, lane);
                    shadow(k) := bmerge(shadow(k), wv, lane);
                    nbyte := nbyte + 1;
                else
                    access0(pool(k), true, wv, v);
                    shadow(k) := wv;
                end if;
                nstore := nstore + 1;
            elsif op >= 88 and op < 90 and CLEAN then               -- a clean, the fetch port busy
                access0(CLEANREG, true, x"00000000", v);
                tick;
                for i in 0 to 4 * NTAG - 1 loop
                    if mem(idx(pool(i))) /= shadow(i) then
                        fail("op " & integer'image(n) & " after a clean, memory at " & hexs(pool(i))
                             & " holds " & hexs(mem(idx(pool(i)))) & " want " & hexs(shadow(i)));
                    end if;
                end loop;
                w0 := bus_writes;
                access0(CLEANREG, true, x"00000000", v);
                tick;
                if bus_writes /= w0 + 1 then
                    fail("op " & integer'image(n) & " a second clean wrote " & integer'image(bus_writes - w0 - 1)
                         & " words besides its register");
                end if;
                ncl := ncl + 1;
            elsif op < 90 then                                      -- fetch only, or a burst
                if BURSTS then
                    burst(2 + rnd mod 7, fk);
                    nburst := nburst + 1;
                end if;
            elsif op < 95 and BYTES and (r / 700000) mod 2 = 1 then -- I/O byte store: read, merge, write
                w0 := io_writes; r0 := io_reads;
                wv := conv_std_logic_vector(rnd mod 65536, 16) & conv_std_logic_vector(rnd mod 65536, 16);
                lane := rnd mod 4;
                access0(IOREG, true, wv, v, true, lane);
                tick;
                if io_reads /= r0 + 1 or io_writes /= w0 + 1
                   or io_wr_dat /= bmerge(io_rd_dat, wv, lane) then
                    fail("op " & integer'image(n) & " I/O byte store not read, merged and written once: wrote "
                         & hexs(io_wr_dat) & " over " & hexs(io_rd_dat) & " lane " & integer'image(lane));
                end if;
                nio := nio + 1; nbyte := nbyte + 1;
            elsif op < 95 then                                      -- I/O store: through, at once
                w0 := io_writes;
                wv := conv_std_logic_vector(rnd mod 65536, 32);
                access0(IOREG, true, wv, v);
                tick;
                if io_writes /= w0 + 1 or last_wr_adr /= IOREG or io_wr_dat /= wv then
                    fail("op " & integer'image(n) & " I/O store not written through once");
                end if;
                nio := nio + 1;
            else                                                    -- I/O load: from the bus
                w0 := io_reads;
                access0(IOREG, false, x"00000000", v);
                if io_reads /= w0 + 1 then
                    fail("op " & integer'image(n) & " I/O load not from the bus");
                end if;
                nio := nio + 1;
            end if;
            if op < 90 then
                fetch_result(v1);
                a1_read <= '0';
                nfetch := nfetch + 1;
                if v1 /= shadow(fk) then
                    fail("op " & integer'image(n) & " fetch " & hexs(pool(fk)) & " got " & hexs(v1) & " want " & hexs(shadow(fk)));
                end if;
                tick;
            end if;
        end loop;

        -- force every pool line out -- four new tags per set: an invalid way
        -- takes the first, and two misses with both ways valid replace both
        -- (round-robin) -- then memory must hold the last value stored to
        -- every word
        a1_read <= '0';
        for s in 0 to 3 loop
            for t in NTAG to NTAG + 3 loop
                access0(conv_std_logic_vector(SETS(s) + t * 65536, 32), false, x"00000000", v);
            end loop;
        end loop;
        tick; tick;
        for i in 0 to 4 * NTAG - 1 loop
            if mem(idx(pool(i))) /= shadow(i) then
                fail("memory at " & hexs(pool(i)) & " holds " & hexs(mem(idx(pool(i)))) & " want " & hexs(shadow(i)));
            end if;
        end loop;

        report "RANDOM: " & integer'image(N_OPS) & " ops (" & integer'image(nload) & " loads, "
             & integer'image(nstore) & " stores (" & integer'image(nbyte) & " byte), " & integer'image(nfetch) & " fetches, "
             & integer'image(nio) & " I/O, " & integer'image(nburst) & " bursts, " & integer'image(ncl) & " cleans), bus " & integer'image(bus_reads) & " reads "
             & integer'image(bus_writes) & " writes: " & integer'image(nerr) & " errors";
        if nerr = 0 then report "PASS: random ops against the memory model";
        else report "FAIL: " & integer'image(nerr) & " errors in the random test" severity error; end if;
        done <= true;
        wait;
    end process;
end architecture test;
