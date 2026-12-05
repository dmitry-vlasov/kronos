-- tb_sdram_line -- the line port of sdram_controller against the behavioural
-- SDRAM model: words written through the CPU port come back through bursts of
-- 1, 7 and 64 words, a burst ending exactly at a row end, two bursts back to
-- back while the CPU keeps reading (its words right, and the CPU request that
-- waited through a burst is served before the next burst: ln_turn), the burst
-- costs ~11 + 2N clocks, and refreshes keep coming. VHDL-93.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_sdram_line is
end tb_sdram_line;

architecture sim of tb_sdram_line is
    constant ADDR_BITS : integer := 19;
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;

    signal wb_adr : std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
    signal wb_di  : std_logic_vector(31 downto 0) := (others => '0');
    signal wb_do  : std_logic_vector(31 downto 0);
    signal wb_we, wb_stb, wb_cyc, wb_ack, rdy : std_logic := '0';
    signal ln_req, ln_ack, ln_vld, ln_done : std_logic := '0';
    signal ln_adr : std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
    signal ln_len : std_logic_vector(7 downto 0) := (others => '0');
    signal ln_dat : std_logic_vector(31 downto 0);

    signal sd_a   : std_logic_vector(12 downto 0);
    signal sd_ba  : std_logic_vector(1 downto 0);
    signal sd_dq  : std_logic_vector(15 downto 0);
    signal sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dqml, sd_dqmh : std_logic;

    signal fails, refreshes : integer := 0;
    signal cpu_go : boolean := false;                   -- the second process reads while bursts run
    signal cpu_reads, cpu_bad : integer := 0;
    signal cpu_acks, acks_at_ack : integer := 0;       -- for the ln_turn check

    function pat(a : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((a * 7919 + 1234567) mod 2 ** 30, 32));
    end function;
begin
    clk <= not clk after 18.5 ns when not done else '0';

    dut : entity work.sdram_controller
        generic map (ADDR_BITS => ADDR_BITS, T_INIT => 20, T_REFI => 40)
        port map (clk => clk, reset => reset,
                  wb_adr => wb_adr, wb_dat_i => wb_di, wb_dat_o => wb_do,
                  wb_we => wb_we, wb_stb => wb_stb, wb_cyc => wb_cyc, wb_ack => wb_ack, ready => rdy,
                  ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
                  ln_vld => ln_vld, ln_dat => ln_dat, ln_done => ln_done,
                  sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
                  sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
                  sd_dqml => sd_dqml, sd_dqmh => sd_dqmh);

    model : entity work.sdram_model
        port map (clk => clk, a => sd_a, ba => sd_ba, dq => sd_dq, cke => sd_cke,
                  cs_n => sd_cs_n, ras_n => sd_ras_n, cas_n => sd_cas_n, we_n => sd_we_n,
                  dqml => sd_dqml, dqmh => sd_dqmh);

    -- count the refreshes on the pins
    process (clk)
    begin
        if rising_edge(clk) then
            if sd_cs_n = '0' and sd_ras_n = '0' and sd_cas_n = '0' and sd_we_n = '1' then
                refreshes <= refreshes + 1;
            end if;
        end if;
    end process;

    -- the CPU: writes the pattern, then reads while the bursts run
    cpu : process
        procedure wr(a : integer; d : std_logic_vector(31 downto 0)) is
        begin
            wb_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS)); wb_di <= d;
            wb_we <= '1'; wb_stb <= '1'; wb_cyc <= '1';
            loop wait until rising_edge(clk); exit when wb_ack = '1'; end loop;
            wb_stb <= '0'; wb_cyc <= '0'; wb_we <= '0';
            wait until rising_edge(clk);
        end procedure;
        procedure rd(a : integer; variable d : out std_logic_vector(31 downto 0)) is
        begin
            wb_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS)); wb_we <= '0'; wb_stb <= '1'; wb_cyc <= '1';
            loop wait until rising_edge(clk); exit when wb_ack = '1'; end loop;
            d := wb_do; cpu_acks <= cpu_acks + 1;
            wb_stb <= '0'; wb_cyc <= '0';
            wait until rising_edge(clk);
        end procedure;
        variable v : std_logic_vector(31 downto 0);
        variable a : integer;
    begin
        wait until rdy = '1';
        wait for 1 us;
        for i in 1000 to 1300 loop wr(i, pat(i)); end loop;
        cpu_go <= true;                                 -- the line process starts
        -- read back through the bursts, checking
        a := 1000;
        while not done loop
            wait for 300 ns;
            rd(a, v);
            if v /= pat(a) then cpu_bad <= cpu_bad + 1; end if;
            cpu_reads <= cpu_reads + 1;
            a := a + 7; if a > 1300 then a := 1000; end if;
        end loop;
        wait;
    end process;

    -- the line port's user
    line : process
        procedure check(c : boolean; msg : string) is
        begin
            if c then report "ok    " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        -- one burst: request, count the words and check them, measure the clocks
        procedure burst(a, n : integer; tag : string; variable clocks : out integer) is
            variable k, bad, cl : integer := 0;
            variable t0 : time;
            variable got_ack : boolean := false;
        begin
            wait until rising_edge(clk);
            ln_adr <= std_logic_vector(to_unsigned(a, ADDR_BITS));
            ln_len <= std_logic_vector(to_unsigned(n - 1, 8)); ln_req <= '1';
            t0 := now;
            loop
                wait until rising_edge(clk);
                if ln_ack = '1' then ln_req <= '0'; got_ack := true; acks_at_ack <= cpu_acks; end if;
                if ln_vld = '1' then
                    if ln_dat /= pat(a + k) then bad := bad + 1; end if;
                    k := k + 1;
                end if;
                exit when ln_done = '1';
                exit when now - t0 > 50 us;
            end loop;
            cl := (now - t0) / 37 ns; clocks := cl;
            check(got_ack and k = n and bad = 0, tag & ": " & integer'image(k) & " words, " & integer'image(bad)
                  & " wrong, " & integer'image(cl) & " clocks");
        end procedure;
        variable c, c1, r0, n0 : integer;
    begin
        wait for 1 us; reset <= '0';
        wait until cpu_go;
        wait for 1 us;
        burst(1000, 1, "1 word", c);
        burst(1001, 7, "7 words", c);
        burst(1100, 64, "64 words", c);
        check(c >= 128 and c <= 175, "64 words cost about 11 + 2N clocks plus a CPU access or a refresh in front (" & integer'image(c) & ")");
        burst(1216, 64, "64 words ending at the row's last word (1279)", c);
        -- two bursts back to back: the CPU request that waited through the first
        -- is served before the second (ln_turn): its acknowledge comes first
        burst(1100, 64, "back-to-back 1", c);
        n0 := cpu_acks;
        burst(1101, 64, "back-to-back 2", c1);
        check(acks_at_ack > n0, "a CPU request that waited through a burst was served before the next burst");
        r0 := refreshes;
        wait for 20 us;                                  -- T_REFI = 40 clocks = 1.48 us: ~13 refreshes
        check(refreshes - r0 >= 10, "refreshes keep coming between bursts (" & integer'image(refreshes - r0) & " in 20 us)");
        burst(1024, 64, "64 words right after (a row's first 64)", c);
        wait for 2 us;
        check(cpu_bad = 0 and cpu_reads > 20, "the CPU's reads meanwhile: " & integer'image(cpu_reads) & " right, " & integer'image(cpu_bad) & " wrong");
        if fails = 0 then report "*** PASS: the line port" severity note;
        else report "*** FAIL: " & integer'image(fails) & " line-port checks failed" severity note; end if;
        done <= true;
        wait;
    end process;
end sim;
