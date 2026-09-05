library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- END TO END: DS3231 -> i2c_rtc -> sd_disk_controller -> io2 gettime.
--
-- tb_i2c_rtc proves the poller decodes the chip and tb_gettime proves the
-- controller hands the six words over correctly, but neither proves the WIRING
-- between them -- and a mis-wired calendar is exactly the historical bug: the
-- controller used to put a WEEKDAY in the day-of-month slot and a year-1900 in
-- the year slot, tim.pack() rejected it, set_time(-1) planted the OS at the
-- 1986 epoch, and it happened again on every single disk access.
--
-- So this bench asserts the whole chain end to end, with nothing forced: the
-- model holds 2016-09-05 22:04:20 and the OS must see exactly that.
--
--   ghdl -a $STD ../src/i2c_rtc.vhdl ../src/sd_reader.vhdl \
--                ../src/sd_disk_controller.vhdl sd_model_xd0.vhdl \
--                ds3231_model.vhdl tb_rtc_gettime.vhdl
--   ghdl -e $STD tb_rtc_gettime && ghdl -r $STD tb_rtc_gettime --stop-time=200ms

entity tb_rtc_gettime is
end tb_rtc_gettime;

architecture sim of tb_rtc_gettime is
    type int6 is array(0 to 5) of integer;
    constant PERIOD : time := 46561 ps;          -- 21.47727 MHz

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;

    signal reg_adr   : std_logic_vector(2 downto 0) := (others => '0');
    signal reg_dat_i : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_dat_o : std_logic_vector(31 downto 0);
    signal reg_stb, reg_we : std_logic := '0';
    signal dma_adr : std_logic_vector(22 downto 0);
    signal dma_dat : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, boot_done, boot_fail, busy_o : std_logic;
    signal sclk, scs, smosi, smiso : std_logic;

    signal scl, sda : std_logic;
    signal rtc_valid : std_logic;
    signal rtc_year  : integer range 0 to 4095;
    signal rtc_month : integer range 0 to 15;
    signal rtc_day   : integer range 0 to 31;
    signal rtc_hour  : integer range 0 to 31;
    signal rtc_min   : integer range 0 to 63;
    signal rtc_sec   : integer range 0 to 63;
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    scl <= 'H';                                  -- the module's own 4k7 pull-ups
    sda <= 'H';

    chip : entity work.ds3231_model
        port map (scl => scl, sda => sda);

    -- QTR/POLL sped up so a poll completes in microseconds; the real build
    -- derives both from CLK_HZ (100 kHz bus, one reading per second).
    rtc : entity work.i2c_rtc
        generic map (QTR => 8, POLL_CLKS => 4000)
        port map (clk => clk, reset => reset, scl => scl, sda => sda,
                  year => rtc_year, month => rtc_month, day => rtc_day,
                  hour => rtc_hour, minute => rtc_min, second => rtc_sec,
                  valid => rtc_valid);

    -- CLK_HZ left at its real value on purpose: the free-running fallback
    -- clock cannot tick inside this simulation, so anything that moves came
    -- from the RTC, and the FALLBACK_* date (2017-07-19) is what a broken
    -- chain would show.
    dut : entity work.sd_disk_controller
        generic map (CLK_DIV => 16, BOOT_SECTORS => 0, WDOG_CYCLES => 2000000)
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_dat_i, reg_dat_o => reg_dat_o,
                  reg_stb => reg_stb, reg_we => reg_we,
                  dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
                  dma_we => dma_we, dma_ack => '0',
                  boot_done => boot_done, boot_fail => boot_fail, busy_o => busy_o,
                  sd_clk => sclk, sd_cs => scs, sd_mosi => smosi, sd_miso => smiso,
                  rtc_valid => rtc_valid, rtc_year => rtc_year, rtc_month => rtc_month,
                  rtc_day => rtc_day, rtc_hour => rtc_hour, rtc_min => rtc_min,
                  rtc_sec => rtc_sec);

    card : entity work.sd_model_xd0
        generic map (FNAME => "xd0.dec", SECTORS => 1580)
        port map (sclk => sclk, cs => scs, mosi => smosi, miso => smiso,
                  dbg_wsec => open, dbg_wxor => open, dbg_wdone => open);

    stim : process
        variable got : int6;

        procedure wreg(a : integer; d : integer) is
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(a, 3));
            reg_dat_i <= std_logic_vector(to_unsigned(d, 32));
            reg_we <= '1'; reg_stb <= '1';
            wait until rising_edge(clk);
            reg_stb <= '0'; reg_we <= '0';
        end procedure;

        procedure rreg(a : integer; v : out integer) is
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(a, 3));
            reg_stb <= '1'; reg_we <= '0';
            wait until rising_edge(clk);
            reg_stb <= '0';
            v := to_integer(unsigned(reg_dat_o));
        end procedure;

        procedure gettime(t : out int6) is
            variable f, v : integer;
            variable guard : integer := 0;
        begin
            wreg(6, 0);                       -- DSK
            wreg(3, 6);                       -- CMD = gettime
            for i in 0 to 5 loop
                loop
                    rreg(5, f);
                    exit when (f mod 2) = 1;
                    guard := guard + 1;
                    assert guard < 100000 report "FAIL: gettime stalled" severity failure;
                end loop;
                rreg(7, v);
                t(i) := v;
            end loop;
        end procedure;
    begin
        wait for PERIOD * 20;
        reset <= '0';
        wait until boot_done = '1' for 50 ms;
        assert boot_done = '1' report "FAIL: card never became ready" severity failure;

        assert rtc_valid = '1'
            report "FAIL: the poller never validated the model's date" severity failure;

        gettime(got);
        report "gettime -> y=" & integer'image(got(0)) & " m=" & integer'image(got(1))
             & " d=" & integer'image(got(2)) & " hr=" & integer'image(got(3))
             & " mn=" & integer'image(got(4)) & " sc=" & integer'image(got(5))
             severity note;

        assert got(0) = 2016 and got(1) = 9 and got(2) = 5
               and got(3) = 22 and got(4) = 4 and got(5) = 20
            report "FAIL: the OS did not see the DS3231's date -- the chain is "
                 & "mis-wired (2017/7/19 means the RTC never reached gettime)"
            severity failure;

        report "*** PASS: the DS3231's 2016-09-05 22:04:20 reaches io2 gettime "
             & "through the real poller and the real controller ***" severity note;
        done <= true;
        wait;
    end process;
end architecture sim;
