library ieee;
use ieee.std_logic_1164.all;

-- Testbench for src/i2c_rtc.vhdl. A behavioural DS3231 serves registers
-- 0x00..0x06; the checker asserts both that a good date decodes correctly AND
-- that bad ones leave `valid` low -- the second is the important half, since a
-- date the OS cannot accept must never reach XD.m's tim.pack().
--
--   ghdl -a $STD ../src/i2c_rtc.vhdl ds3231_model.vhdl tb_i2c_rtc.vhdl
--   ghdl -r --std=93c --ieee=synopsys tb_i2c_rtc --stop-time=3ms
--   ghdl -r ... tb_i2c_rtc -gYEAR_BCD=16#60# --stop-time=3ms   (out of range: 2060 > YEAR_MAX 2053)
--   ghdl -r ... tb_i2c_rtc -gSLAVE_PRESENT=false --stop-time=3ms

entity tb_i2c_rtc is
    generic (
        SLAVE_PRESENT : boolean := true;
        YEAR_BCD      : integer := 16#16#);      -- 2016, inside the 2017 ceiling
end tb_i2c_rtc;

architecture sim of tb_i2c_rtc is

    constant HALF : time := 23.28 ns;            -- 21.47727 MHz

    signal clk    : std_logic := '0';
    signal reset  : std_logic := '1';
    signal scl    : std_logic;
    signal sda    : std_logic;

    signal year   : integer range 0 to 4095;
    signal month  : integer range 0 to 15;
    signal day    : integer range 0 to 31;
    signal hour   : integer range 0 to 31;
    signal minute : integer range 0 to 63;
    signal second : integer range 0 to 63;
    signal valid  : std_logic;

begin

    clk   <= not clk after HALF;
    reset <= '0' after 1 us;

    scl <= 'H';                                  -- the module's 4k7 pull-ups
    sda <= 'H';

    dut : entity work.i2c_rtc
        generic map (QTR => 8, POLL_CLKS => 4000)
        port map (clk => clk, reset => reset, scl => scl, sda => sda,
                  year => year, month => month, day => day,
                  hour => hour, minute => minute, second => second,
                  valid => valid);

    -- The slave is sim/ds3231_model.vhdl, shared with tb_rtc_gettime so both
    -- benches face the same DS3231.
    has_slave : if SLAVE_PRESENT generate
    slave : entity work.ds3231_model
        generic map (YEAR_BCD => YEAR_BCD)
        port map (scl => scl, sda => sda);
    end generate;

    check : process
    begin
        wait for 1500 us;                        -- several poll cycles
        -- the module reads the year as 2000 + BCD and accepts it up to
        -- YEAR_MAX (2053); any other year, or no module, must leave valid low
        if SLAVE_PRESENT and (2000 + (YEAR_BCD / 16) * 10 + YEAR_BCD mod 16) <= 2053 then
            assert valid = '1'
                report "valid should be HIGH for a good date" severity failure;
            assert second = 20 and minute = 4 and hour = 22
               and day = 5 and month = 9
               and year = 2000 + (YEAR_BCD / 16) * 10 + YEAR_BCD mod 16
                report "decoded date is wrong" severity failure;
            report "OK: 20" & integer'image(YEAR_BCD / 16) & integer'image(YEAR_BCD mod 16)
                 & "-09-05 22:04:20 decoded, valid=1";
        else
            assert valid = '0'
                report "valid must stay LOW when the date is unusable" severity failure;
            report "OK: valid stayed 0 as required";
        end if;
        wait;
    end process;

end sim;
