library ieee;
use ieee.std_logic_1164.all;

-- Setting the DS3231 FROM THE MACHINE: src/i2c_rtc.vhdl's set path, end to end
-- against the behavioural chip.
--
-- This is the half that makes the RTC useful without a bring-up bitstream and a
-- DIP switch: the OS writes six words and a commit to the I/O page, the FPGA
-- writes the chip, and the very next poll reads back what was written. So the
-- bench asserts the ROUND TRIP -- not that the right bytes went out, but that
-- the poller afterwards REPORTS the new time -- plus the thing that is easy to
-- forget: that the oscillator-stop flag was cleared. A DS3231 that has lost its
-- backup powers up with OSF set and keeps it set until something clears it.
--
--   ghdl -a $STD ../src/i2c_rtc.vhdl ds3231_model.vhdl tb_rtc_set.vhdl
--   ghdl -e $STD tb_rtc_set && ghdl -r $STD tb_rtc_set --stop-time=20ms

entity tb_rtc_set is
end tb_rtc_set;

architecture sim of tb_rtc_set is
    constant HALF : time := 23.28 ns;            -- 21.47727 MHz

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal scl, sda : std_logic;
    signal osf   : std_logic;

    signal year   : integer range 0 to 4095;
    signal month  : integer range 0 to 15;
    signal day    : integer range 0 to 31;
    signal hour   : integer range 0 to 31;
    signal minute : integer range 0 to 63;
    signal second : integer range 0 to 63;
    signal valid  : std_logic;

    -- BCD, as the chip stores it and as rtcset.m sends it: 2016-12-25 08:30:15
    signal set_stb  : std_logic := '0';
    signal set_year : std_logic_vector(7 downto 0) := X"16";
    signal set_mon  : std_logic_vector(7 downto 0) := X"12";
    signal set_day  : std_logic_vector(7 downto 0) := X"25";
    signal set_hour : std_logic_vector(7 downto 0) := X"08";
    signal set_min  : std_logic_vector(7 downto 0) := X"30";
    signal set_sec  : std_logic_vector(7 downto 0) := X"15";
    signal set_busy : std_logic;
begin
    clk   <= not clk after HALF;
    reset <= '0' after 1 us;

    scl <= 'H';                                  -- the module's own 4k7 pull-ups
    sda <= 'H';

    chip : entity work.ds3231_model
        port map (scl => scl, sda => sda, dbg_osf => osf);

    dut : entity work.i2c_rtc
        generic map (QTR => 8, POLL_CLKS => 4000)
        port map (clk => clk, reset => reset, scl => scl, sda => sda,
                  year => year, month => month, day => day,
                  hour => hour, minute => minute, second => second,
                  valid => valid,
                  set_stb => set_stb, set_year => set_year, set_month => set_mon,
                  set_day => set_day, set_hour => set_hour, set_min => set_min,
                  set_sec => set_sec, set_busy => set_busy);

    check : process
    begin
        -- ---- the chip's power-on state, read normally
        wait until valid = '1' for 3 ms;
        assert valid = '1' report "FAIL: never read the chip at all" severity failure;
        assert year = 2016 and month = 9 and day = 5
               and hour = 22 and minute = 4 and second = 20
            report "FAIL: did not read the model's power-on date" severity failure;
        assert osf = '1'
            report "FAIL: the model should power up with OSF SET" severity failure;
        report "OK: read 2016-09-05 22:04:20, OSF set as a lost-backup chip would be";

        -- ---- now set it from the machine
        wait until rising_edge(clk);
        set_stb <= '1';
        wait until rising_edge(clk);
        set_stb <= '0';
        wait until rising_edge(clk);             -- let pend settle
        wait until rising_edge(clk);
        assert set_busy = '1'
            report "FAIL: set_busy did not go high on the request" severity failure;

        wait until set_busy = '0' for 10 ms;
        assert set_busy = '0' report "FAIL: the set never completed" severity failure;

        -- the write is followed by a re-read, so give it one poll to land
        wait for 2 ms;
        report "after the set -> " & integer'image(year) & "-" & integer'image(month)
             & "-" & integer'image(day) & " " & integer'image(hour) & ":"
             & integer'image(minute) & ":" & integer'image(second);
        assert year = 2016 and month = 12 and day = 25
               and hour = 8 and minute = 30 and second = 15
            report "FAIL: the poller does not report the time that was set"
            severity failure;
        assert valid = '1'
            report "FAIL: valid dropped after the set" severity failure;
        assert osf = '0'
            report "FAIL: OSF was not cleared -- the status-register write is "
                 & "missing, and a chip that lost its backup would stay flagged"
            severity failure;

        report "*** PASS: the machine set the clock, the chip took it, the "
             & "poller read it back, and OSF was cleared ***";
        wait;
    end process;
end sim;
