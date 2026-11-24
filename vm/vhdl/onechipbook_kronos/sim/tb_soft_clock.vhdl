-- tb_soft_clock -- the soft clock's registers and its one-clock load into the
-- real sd_disk_controller (with the SD card model, so the controller serves
-- commands): before the set io2 gettime reads the 2017 fallback; after writing
-- the six fields and the commit it reads the new date and runs on from it.
-- The block is the 20K's (tang_nano_20k/src/soft_clock.vhdl); the controller
-- and the card model are shared, so the bench lives here, in run_sd_checks.sh.
-- VHDL-93; prints *** PASS.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_soft_clock is
end tb_soft_clock;

architecture sim of tb_soft_clock is
    type int6 is array (0 to 5) of integer;
    constant PERIOD  : time := 46561 ps;
    constant FAKE_HZ : integer := 1000;                  -- a "second" every 1000 clocks
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;
    signal stb, we : std_logic := '0';
    signal adr   : std_logic_vector(2 downto 0) := "000";
    signal di    : std_logic_vector(31 downto 0) := (others => '0');
    signal do    : std_logic_vector(31 downto 0);
    signal v     : std_logic;
    signal yr : integer range 0 to 4095; signal mo : integer range 0 to 15;
    signal dy : integer range 0 to 31;   signal hr : integer range 0 to 31;
    signal mi, se : integer range 0 to 63;
    signal reg_adr   : std_logic_vector(2 downto 0) := (others => '0');
    signal reg_dat_i : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_dat_o : std_logic_vector(31 downto 0);
    signal reg_stb, reg_we : std_logic := '0';
    signal dma_adr : std_logic_vector(22 downto 0);
    signal dma_dat : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, boot_done, boot_fail, busy_o : std_logic;
    signal sclk, scs, smosi, smiso : std_logic;
    signal fails, pulses : integer := 0;
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    dut : entity work.soft_clock
        port map (clk => clk, reset => reset, stb => stb, we => we, adr => adr,
                  dat_i => di, dat_o => do, rtc_valid => v, rtc_year => yr,
                  rtc_month => mo, rtc_day => dy, rtc_hour => hr, rtc_min => mi, rtc_sec => se);

    disk : entity work.sd_disk_controller
        generic map (CLK_DIV => 16, BOOT_SECTORS => 0, WDOG_CYCLES => 2000000, CLK_HZ => FAKE_HZ,
                     FALLBACK_YEAR => 2017, FALLBACK_MONTH => 7, FALLBACK_DAY => 19)
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_dat_i, reg_dat_o => reg_dat_o,
                  reg_stb => reg_stb, reg_we => reg_we,
                  dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
                  dma_we => dma_we, dma_ack => '0',
                  boot_done => boot_done, boot_fail => boot_fail, busy_o => busy_o,
                  sd_clk => sclk, sd_cs => scs, sd_mosi => smosi, sd_miso => smiso,
                  rtc_valid => v, rtc_year => yr, rtc_month => mo, rtc_day => dy,
                  rtc_hour => hr, rtc_min => mi, rtc_sec => se);

    card : entity work.sd_model_xd0
        generic map (FNAME => "xd0.dec", SECTORS => 1580)
        port map (sclk => sclk, cs => scs, mosi => smosi, miso => smiso,
                  dbg_wsec => open, dbg_wxor => open, dbg_wdone => open);

    process (clk)
    begin
        if rising_edge(clk) and v = '1' then pulses <= pulses + 1; end if;
    end process;

    main : process
        procedure check(c : boolean; msg : string) is
        begin
            if c then report "ok    " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        procedure wr(a : integer; val : integer) is            -- the soft clock's registers
        begin
            wait until rising_edge(clk);
            adr <= std_logic_vector(to_unsigned(a, 3)); di <= std_logic_vector(to_unsigned(val, 32));
            stb <= '1'; we <= '1';
            wait until rising_edge(clk);
            stb <= '0'; we <= '0';
        end procedure;
        procedure wreg(a : integer; d : integer) is            -- the disk controller's
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(a, 3)); reg_dat_i <= std_logic_vector(to_unsigned(d, 32));
            reg_stb <= '1'; reg_we <= '1';
            wait until rising_edge(clk);
            reg_stb <= '0'; reg_we <= '0';
        end procedure;
        procedure rreg(a : integer; val : out integer) is
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(a, 3)); reg_stb <= '1'; reg_we <= '0';
            wait until rising_edge(clk);
            reg_stb <= '0';
            val := to_integer(unsigned(reg_dat_o(15 downto 0)));
        end procedure;
        procedure gettime(t : out int6) is                     -- as tb_gettime does it
            variable f, x : integer;
            variable guard : integer := 0;
        begin
            wreg(6, 0);
            wreg(3, 6);
            for i in 0 to 5 loop
                loop
                    rreg(5, f);
                    exit when (f mod 2) = 1;
                    guard := guard + 1;
                    assert guard < 100000 report "FAIL: gettime stalled" severity failure;
                end loop;
                rreg(7, x);
                t(i) := x;
            end loop;
        end procedure;
        variable t0, t1 : int6;
    begin
        wait for PERIOD * 20; reset <= '0';
        wait until boot_done = '1' for 50 ms;
        check(boot_done = '1', "the disk controller became ready");
        adr <= "110"; wait for 1 ns; check(do = x"0000005C", "0x036 reads the marker 5Ch");
        gettime(t0);
        check(t0(0) = 2017 and t0(1) = 7 and t0(2) = 19, "before the set gettime is the fallback ("
              & integer'image(t0(0)) & "-" & integer'image(t0(1)) & "-" & integer'image(t0(2)) & ")");
        wr(0, 2026); wr(1, 11); wr(2, 24); wr(3, 14); wr(4, 30); wr(5, 15);
        adr <= "000"; wait for 1 ns; check(do = x"000007EA", "0x030 reads back 2026");
        adr <= "101"; wait for 1 ns; check(do = x"0000000F", "0x035 reads back 15");
        wr(6, 1);
        wait for PERIOD * 4;
        check(pulses = 1, "the commit made exactly one valid pulse (" & integer'image(pulses) & ")");
        gettime(t0);
        check(t0(0) = 2026 and t0(1) = 11 and t0(2) = 24 and t0(3) = 14 and t0(4) = 30 and t0(5) >= 15 and t0(5) <= 16,
              "gettime after the set: " & integer'image(t0(0)) & "-" & integer'image(t0(1)) & "-" & integer'image(t0(2))
              & " " & integer'image(t0(3)) & ":" & integer'image(t0(4)) & "." & integer'image(t0(5)));
        wait for PERIOD * FAKE_HZ * 3;                           -- three "seconds"
        gettime(t1);
        check(t1(5) >= t0(5) + 3 and t1(5) <= t0(5) + 4, "the clock runs on from the set value: seconds "
              & integer'image(t0(5)) & " -> " & integer'image(t1(5)));
        wr(6, 1); wr(6, 1);                                       -- commits with the same fields: no harm
        wait for PERIOD * 4;
        check(pulses = 3, "every commit is one pulse (" & integer'image(pulses) & ")");
        if fails = 0 then report "*** PASS: the soft clock" severity note;
        else report "*** FAIL: " & integer'image(fails) & " soft-clock checks failed" severity note; end if;
        done <= true; wait;
    end process;
end sim;
