library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

-- ============================================================================
-- Replays the real boot trace through the ACTUAL psram_controller RTL.
--
-- analyse_trace.py models the buffer POLICY and can sweep configurations in
-- seconds, which is how the design space gets explored. But a policy model that
-- quietly disagreed with the RTL would be worse than no model at all -- it
-- would produce a confident hit-rate number for a controller that does
-- something else. So this bench runs one configuration through the real thing
-- and prints stat_req/stat_hit straight out of the controller's own counters.
--
-- The two must agree. If they do not, believe the RTL.
--
-- Trace format is trace_boot.sh's: "<word-address> R|W" per line, tapped at the
-- arbitrated Wishbone feeding the memory controller during a real Excelsior
-- boot with the direct-mapped cache.
--
-- Addresses are masked to ADDR_BITS. The trace is 23-bit because it came from
-- the OneChipBook; the OS uses under 2 MB so every address fits the 9K's 21
-- bits and the mask is a no-op in practice -- but it is applied rather than
-- assumed, because an address that did NOT fit would otherwise alias silently.
-- ============================================================================

entity tb_psram_replay is
    generic (
        TRACE_FILE : string  := "psram_trace.txt";
        MAX_ACC    : integer := 200000
    );
end tb_psram_replay;

architecture tb of tb_psram_replay is
    constant ADDR_BITS : integer := 21;

    signal clk      : std_logic := '0';
    signal memclk   : std_logic := '0';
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
    signal done : boolean := false;
begin
    clk    <= not clk    after 18.5 ns  when not done else '0';
    memclk <= not memclk after 3.014 ns when not done else '0';

    dut : entity work.psram_controller
        generic map (ADDR_BITS => ADDR_BITS, BUF_ENTRIES => 2)
        port map (
            clk => clk, reset => reset, memory_clk => memclk, pll_lock => '1',
            wb_adr => wb_adr, wb_dat_i => wb_dat_i, wb_dat_o => wb_dat_o,
            wb_we => wb_we, wb_stb => wb_stb, wb_cyc => wb_cyc,
            wb_ack => wb_ack, ready => ready,
            stat_req => s_req, stat_hit => s_hit,
            O_psram_ck => ck, O_psram_ck_n => ckn, O_psram_cs_n => csn,
            O_psram_reset_n => rstn, IO_psram_dq => dq, IO_psram_rwds => rwds);

    stim : process
        file     tf   : text open read_mode is TRACE_FILE;
        variable l    : line;
        variable a    : integer;
        variable c    : character;
        variable good : boolean;
        variable n    : integer := 0;
        variable req, hit : integer;
    begin
        wait for 200 ns; reset <= '0';
        wait until ready = '1';

        while not endfile(tf) and n < MAX_ACC loop
            readline(tf, l);
            read(l, a, good);
            next when not good;
            read(l, c, good);           -- separator
            read(l, c, good);           -- R or W
            exit when not good;

            wait until rising_edge(clk);
            while wb_ack /= '0' loop wait until rising_edge(clk); end loop;
            wb_adr <= std_logic_vector(to_unsigned(a mod 2**ADDR_BITS, ADDR_BITS));
            wb_dat_i <= std_logic_vector(to_unsigned(a mod 2**30, 32));
            if c = 'W' then wb_we <= '1'; else wb_we <= '0'; end if;
            wb_stb <= '1'; wb_cyc <= '1';
            loop wait until rising_edge(clk); exit when wb_ack = '1'; end loop;
            wb_stb <= '0'; wb_cyc <= '0'; wb_we <= '0';
            n := n + 1;
        end loop;

        req := to_integer(unsigned(s_req));
        hit := to_integer(unsigned(s_hit));
        report "REPLAY accesses=" & integer'image(n)
             & " stat_req=" & integer'image(req)
             & " stat_hit=" & integer'image(hit)
             & " hit_permille=" & integer'image((hit * 1000) / req);
        done <= true;
        wait;
    end process;
end architecture tb;
