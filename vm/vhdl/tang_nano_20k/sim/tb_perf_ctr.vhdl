library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- tb_perf_ctr -- src/perf_ctr.vhdl on its own (sim/run_perf_checks.sh): counters
-- count only while running, clear on CTL bit 1, CYCLES = the clocks between the
-- run and the stop write, every event counter = its strobes inside the window.
entity tb_perf_ctr is
    generic (BREAK_IT : boolean := false);   -- negative control: an extra event outside the window
end tb_perf_ctr;

architecture sim of tb_perf_ctr is
    signal clk : std_logic := '0';
    signal reset : std_logic := '1';
    signal stb, we : std_logic := '0';
    signal adr : std_logic_vector(2 downto 0) := "000";
    signal dat_i, dat_o : std_logic_vector(31 downto 0) := (others => '0');
    -- 1..6 bank 0: rd wr busy rowmiss idle access; 7..13 bank 1: instr dstall
    -- istall mispred draw stall draws; 14..20 bank 2: dwait fwait fw_lj fw_sj
    -- fw_cl fw_rt fw_sy; 21..27 bank 3: fw_ev fw_mem n_lj n_sj n_cl n_rt n_sy
    signal ev : std_logic_vector(1 to 27) := (others => '0');
    signal done : boolean := false;
    signal errors : integer := 0;
begin
    clk <= not clk after 5 ns when not done;

    dut : entity work.perf_ctr
        port map (clk => clk, reset => reset, stb => stb, we => we, adr => adr,
                  dat_i => dat_i, dat_o => dat_o,
                  ev_rd => ev(1), ev_wr => ev(2), ev_busy => ev(3), ev_rowmiss => ev(4),
                  ev_idle => ev(5), ev_access => ev(6),
                  ev_instr => ev(7), ev_dstall => ev(8), ev_istall => ev(9),
                  ev_mispred => ev(10), ev_draw => ev(11), ev_stall => ev(12),
                  ev_draws => ev(13),
                  ev_dwait => ev(14), ev_fwait => ev(15), ev_fw_lj => ev(16),
                  ev_fw_sj => ev(17), ev_fw_cl => ev(18), ev_fw_rt => ev(19),
                  ev_fw_sy => ev(20),
                  ev_fw_ev => ev(21), ev_fw_mem => ev(22), ev_n_lj => ev(23),
                  ev_n_sj => ev(24), ev_n_cl => ev(25), ev_n_rt => ev(26),
                  ev_n_sy => ev(27));

    process
        type cnt_t is array (1 to 27) of integer;
        variable want : cnt_t := (others => 0);
        variable win : integer;
        variable e : integer := 0;

        procedure wr(a : integer; v : integer) is
        begin
            adr <= std_logic_vector(to_unsigned(a, 3)); dat_i <= std_logic_vector(to_unsigned(v, 32));
            stb <= '1'; we <= '1';
            wait until rising_edge(clk);
            stb <= '0'; we <= '0';
        end procedure;

        procedure check(a : integer; v : integer; what : string) is
        begin
            adr <= std_logic_vector(to_unsigned(a, 3));
            wait for 1 ns;
            if to_integer(unsigned(dat_o)) /= v then
                report what & ": reg " & integer'image(a) & " = " & integer'image(to_integer(unsigned(dat_o)))
                       & ", want " & integer'image(v) severity error;
                e := e + 1;
            end if;
        end procedure;

        -- k clocks of a pattern: event j fires on clocks where (clock + j) mod (j + 1) = 0
        procedure events(k : integer; count : boolean) is
        begin
            for c in 0 to k - 1 loop
                for j in 1 to 27 loop
                    if (c + j) mod (j + 1) = 0 then
                        ev(j) <= '1';
                        if count then want(j) := want(j) + 1; end if;
                    else
                        ev(j) <= '0';
                    end if;
                end loop;
                wait until rising_edge(clk);
            end loop;
            ev <= (others => '0');
        end procedure;
    begin
        wait until rising_edge(clk); wait until rising_edge(clk);
        reset <= '0';
        wait until rising_edge(clk);
        for r in 0 to 7 loop check(r, 0, "after reset"); end loop;

        events(10, false);                      -- not running: nothing counts
        for r in 1 to 7 loop check(r, 0, "stopped"); end loop;

        wr(0, 3);                               -- clear + run
        check(0, 1, "running");
        events(37, true);
        win := 37;
        if BREAK_IT then
            ev(1) <= '1';                       -- counted, but the expectation does not know
            wait until rising_edge(clk);
            ev(1) <= '0';
            win := win + 1;
        end if;
        wr(0, 0);                               -- stop: a CTL write's own clock is not counted
        check(0, 0, "stopped flag");
        check(1, win, "CYCLES");
        for j in 1 to 6 loop check(j + 1, want(j), "event " & integer'image(j)); end loop;
        wr(0, 4);                               -- stopped, read bank 1
        check(0, 4, "bank 1 flag");
        for j in 7 to 13 loop check(j - 6, want(j), "bank1 event " & integer'image(j)); end loop;
        wr(0, 8);                               -- bank 2
        check(0, 8, "bank 2 flag");
        for j in 14 to 20 loop check(j - 13, want(j), "bank2 event " & integer'image(j)); end loop;
        wr(0, 12);                              -- bank 3
        check(0, 12, "bank 3 flag");
        for j in 21 to 27 loop check(j - 20, want(j), "bank3 event " & integer'image(j)); end loop;
        wr(0, 0);                               -- back to bank 0

        events(12, false);                      -- stopped again: unchanged
        check(1, win, "CYCLES held");
        for j in 1 to 6 loop check(j + 1, want(j), "held " & integer'image(j)); end loop;

        wr(0, 1);                               -- run WITHOUT clear: accumulates
        events(5, true);
        wr(0, 0);
        win := win + 5;
        check(1, win, "CYCLES accumulated");
        for j in 1 to 6 loop check(j + 1, want(j), "accumulated " & integer'image(j)); end loop;

        wr(0, 2);                               -- clear, not running
        check(0, 0, "clear only");
        for r in 1 to 7 loop check(r, 0, "cleared"); end loop;
        wr(0, 6);                               -- bank 1 is cleared too
        for r in 1 to 7 loop check(r, 0, "bank1 cleared"); end loop;
        wr(0, 14);                              -- and bank 3
        for r in 1 to 7 loop check(r, 0, "bank3 cleared"); end loop;
        wr(0, 0);

        if e = 0 then report "perf_ctr: ALL PASS" severity note;
        else report "perf_ctr: " & integer'image(e) & " FAILED" severity note; end if;
        errors <= e;
        done <= true;
        wait;
    end process;
end sim;
