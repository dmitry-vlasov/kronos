library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.psram_cfg.all;

-- ============================================================================
-- Directed correctness test for psram_controller against the behavioural model.
--
-- What it proves, and what it CANNOT prove:
--
--   CAN  -- the Wishbone contract, burst-buffer hit/miss behaviour, buffer
--           coherence on a write hit, channel selection, and that the minimum
--           command period is respected (the model corrupts the transaction if
--           it is not, exactly as the board does).
--   CANNOT -- anything about the PHY. The real core is encrypted and this model
--           is only as good as the phase-1 measurements it encodes. Simulation
--           passing here is NOT evidence the design works on silicon; that is
--           what phase 3 is for. capture-dont-infer, learned the hard way.
--
-- Run via run_psram_checks.sh, which also runs the negative controls. A green
-- result from this file ALONE is not evidence -- run_cache_checks.sh exists in
-- the OneChipBook tree for exactly that reason.
-- ============================================================================

entity tb_psram_ctrl is
end tb_psram_ctrl;

architecture tb of tb_psram_ctrl is
    constant ADDR_BITS : integer := 21;
    -- 8 = 32 B burst, 16 = 64 B. Both must pass; the IP is generated at one of
    -- them and the controller must not silently assume either.
    constant WORDS_BURST : integer := 8;

    signal clk      : std_logic := '0';   -- 27 MHz CPU clock
    signal memclk   : std_logic := '0';   -- 2x the IP user clock
    signal reset    : std_logic := '1';

    signal wb_adr   : std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
    signal wb_dat_i : std_logic_vector(31 downto 0) := (others => '0');
    signal wb_dat_o : std_logic_vector(31 downto 0);
    signal wb_we    : std_logic := '0';
    signal wb_stb   : std_logic := '0';
    signal wb_cyc   : std_logic := '0';
    signal wb_ack   : std_logic;
    signal ready    : std_logic;
    signal s_req, s_hit : std_logic_vector(31 downto 0);

    signal dq   : std_logic_vector(15 downto 0);
    signal rwds : std_logic_vector(1 downto 0);
    signal ck, ckn, csn, rstn : std_logic_vector(1 downto 0);

    signal done  : boolean := false;
    signal fails : integer := 0;

    -- deliberately distinctive so a wrong word is obvious in a dump
    function payload(a : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(16#5A00_0000# + a, 32));
    end function;
begin

    clk    <= not clk    after 18.5 ns  when not done else '0';   -- 27 MHz
    memclk <= not memclk after 3.014 ns when not done else '0';   -- ~165.9 MHz

    dut : entity work.psram_controller
        generic map (ADDR_BITS => ADDR_BITS, BUF_ENTRIES => 2,
                     WORDS_BURST => WORDS_BURST)
        port map (
            clk => clk, reset => reset, memory_clk => memclk, pll_lock => '1',
            wb_adr => wb_adr, wb_dat_i => wb_dat_i, wb_dat_o => wb_dat_o,
            wb_we => wb_we, wb_stb => wb_stb, wb_cyc => wb_cyc,
            wb_ack => wb_ack, ready => ready,
            stat_req => s_req, stat_hit => s_hit,
            O_psram_ck => ck, O_psram_ck_n => ckn, O_psram_cs_n => csn,
            O_psram_reset_n => rstn, IO_psram_dq => dq, IO_psram_rwds => rwds);

    stim : process
        variable got : std_logic_vector(31 downto 0);
        variable t_miss, t_hit, t_wr : integer := 0;

        procedure wb_write(a : integer; d : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            while wb_ack /= '0' loop wait until rising_edge(clk); end loop;
            wb_adr   <= std_logic_vector(to_unsigned(a, ADDR_BITS));
            wb_dat_i <= d; wb_we <= '1'; wb_stb <= '1'; wb_cyc <= '1';
            loop wait until rising_edge(clk); exit when wb_ack = '1'; end loop;
            wb_stb <= '0'; wb_cyc <= '0'; wb_we <= '0';
        end procedure;

        procedure wb_write_t(a : integer; d : std_logic_vector(31 downto 0);
                             cyc : out integer) is
            variable n : integer := 0;
        begin
            wait until rising_edge(clk);
            while wb_ack /= '0' loop wait until rising_edge(clk); end loop;
            wb_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS));
            wb_dat_i <= d; wb_we <= '1'; wb_stb <= '1'; wb_cyc <= '1';
            loop
                wait until rising_edge(clk); n := n + 1;
                exit when wb_ack = '1';
            end loop;
            cyc := n;
            wb_stb <= '0'; wb_cyc <= '0'; wb_we <= '0';
        end procedure;

        procedure wb_read_t(a : integer; res : out std_logic_vector(31 downto 0);
                            cyc : out integer) is
            variable n : integer := 0;
        begin
            wait until rising_edge(clk);
            while wb_ack /= '0' loop wait until rising_edge(clk); end loop;
            wb_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS));
            wb_we  <= '0'; wb_stb <= '1'; wb_cyc <= '1';
            loop
                wait until rising_edge(clk); n := n + 1;
                exit when wb_ack = '1';
            end loop;
            res := wb_dat_o; cyc := n;
            wb_stb <= '0'; wb_cyc <= '0';
        end procedure;

        procedure wb_read(a : integer; res : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            while wb_ack /= '0' loop wait until rising_edge(clk); end loop;
            wb_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS));
            wb_we  <= '0'; wb_stb <= '1'; wb_cyc <= '1';
            loop wait until rising_edge(clk); exit when wb_ack = '1'; end loop;
            res := wb_dat_o;
            wb_stb <= '0'; wb_cyc <= '0';
        end procedure;

        procedure check(what : string; got_v, exp_v : std_logic_vector(31 downto 0)) is
        begin
            if got_v /= exp_v then
                report "FAIL " & what & ": got " & integer'image(to_integer(unsigned(got_v)))
                     & " expected " & integer'image(to_integer(unsigned(exp_v)))
                     severity error;
                fails <= fails + 1;
            end if;
        end procedure;
    begin
        -- The model's burst width comes from psram_cfg, the controller's from a
        -- generic. If they drift, the simulation models a machine that does not
        -- exist -- so refuse to run rather than report a meaningless result.
        assert WORDS_BURST = work.psram_cfg.BURST_W
            report "WORDS_BURST (" & integer'image(WORDS_BURST)
                 & ") /= psram_cfg.BURST_W (" & integer'image(work.psram_cfg.BURST_W)
                 & ") -- model and IP disagree" severity failure;
        wait for 200 ns; reset <= '0';
        wait until ready = '1';
        wait until rising_edge(clk);

        -- 1. write then read back the same word
        wb_write(16#100#, payload(16#100#));
        wb_read (16#100#, got);
        check("readback @100", got, payload(16#100#));

        -- 2. Fill one burst word by word, then read all 8 back. Words 1..7 must
        --    come from the BURST BUFFER, not from new transactions -- this is
        --    the property the whole module exists for.
        for i in 0 to 7 loop
            wb_write(16#200# + i, payload(16#200# + i));
        end loop;
        for i in 0 to 7 loop
            wb_read(16#200# + i, got);
            check("burst word", got, payload(16#200# + i));
        end loop;

        -- 3. A write to a word already buffered must update the buffer, or a
        --    later read hands back stale data.
        wb_write(16#204#, payload(16#999#));
        wb_read (16#204#, got);
        check("write-hit coherence", got, payload(16#999#));

        -- 4. Second channel. With write-combining the store is absorbed by the
        --    buffer and a read hits it again, so the channel bit never reaches
        --    the device and a wrong-channel bug hides completely -- the
        --    negative-control suite caught exactly that. EVICT between write
        --    and read so the data really has to round-trip through memory.
        wb_write(2**(ADDR_BITS-1) + 16#100#, payload(16#ABC#));
        wb_write(16#1000#, payload(16#1000#));      -- evict
        wb_write(16#1100#, payload(16#1100#));      -- evict
        wb_read (2**(ADDR_BITS-1) + 16#100#, got);
        check("channel 1 through memory", got, payload(16#ABC#));
        wb_read (16#100#, got);
        check("channel 0 not aliased", got, payload(16#100#));

        -- 4b. PER-WORD VALID. A write miss allocates WITHOUT a fill read, so
        --     every word nobody wrote holds garbage. Reading one of those must
        --     fetch from memory, not hand back buffer contents. Without this
        --     the whole write-combining design is a silent-corruption engine.
        for i in 0 to 7 loop                        -- lay down known memory
            wb_write(16#600# + i, payload(16#600# + i));
        end loop;
        wb_write(16#1200#, payload(16#1200#));      -- evict -> flush to memory
        wb_write(16#1300#, payload(16#1300#));      -- evict
        wb_write(16#603#, payload(16#EEE#));        -- write miss: allocates,
                                                    -- only word 3 valid
        wb_read (16#605#, got);                     -- word 5 was never written
        check("per-word valid", got, payload(16#605#));
        wb_read (16#603#, got);
        check("written word survives", got, payload(16#EEE#));

        -- 5. Evict: with BUF_ENTRIES=2, touching three bursts must push the
        --    first out, and re-reading it must still return correct data.
        wb_write(16#300#, payload(16#300#));
        wb_write(16#400#, payload(16#400#));
        wb_write(16#500#, payload(16#500#));
        wb_read (16#300#, got);
        check("after eviction", got, payload(16#300#));

        -- ---- what a miss and a hit actually COST, in CPU cycles ----
        -- The whole performance case rests on this: phase 1 measured 205 ns to
        -- the first word at the PSRAM, but the CPU also pays the Wishbone
        -- handshake and a full CDC round trip through the 82.93 MHz domain and
        -- back. If that round trip dominates, the burst buffer has to carry
        -- even more of the design than section 2.4 already assumes.
        wb_write(16#800#, payload(16#800#));
        wb_read_t(16#900#, got, t_miss);        -- cold burst: a real miss
        wb_read_t(16#901#, got, t_hit);         -- same burst: must be a hit
        -- Writes matter more than I assumed: the boot trace is 98% writes
        -- while the disk DMA loads the OS image, and this controller serves
        -- NO write hits -- every store is a full masked burst to the device.
        wb_write_t(16#A00#, payload(16#A00#), t_wr);
        report "MISS cost = " & integer'image(t_miss) & " CPU cycles ("
             & integer'image(t_miss * 37) & " ns at 27 MHz), HIT cost = "
             & integer'image(t_hit) & " cycles, WRITE cost = "
             & integer'image(t_wr) & " cycles ("
             & integer'image(t_wr * 37) & " ns)";

        report "stat_req=" & integer'image(to_integer(unsigned(s_req)))
             & " stat_hit=" & integer'image(to_integer(unsigned(s_hit)));

        -- WITHOUT THIS CHECK the suite passes even if the burst buffer never
        -- hits once -- a controller that works perfectly and delivers none of
        -- the speedup it exists for. Step 2 reads 8 consecutive words of one
        -- burst, so at least 7 must be served from the buffer.
        if to_integer(unsigned(s_hit)) < 7 then
            report "FAIL burst buffer never hit: stat_hit="
                 & integer'image(to_integer(unsigned(s_hit)))
                 severity error;
            fails <= fails + 1;
            wait for 1 ns;
        end if;

        if fails = 0 then
            report "tb_psram_ctrl: PASS" severity note;
        else
            report "tb_psram_ctrl: FAIL (" & integer'image(fails) & " checks)"
                severity failure;
        end if;
        done <= true;
        wait;
    end process;

end architecture tb;
