-- soft_clock -- a settable time of day for a card without an RTC (2026-11-24).
--
-- XD.m re-reads io2 gettime on every disk access and plants it as the OS
-- clock, so on a card the clock is whatever sd_disk_controller's counters say:
-- the 2017 fallback plus the uptime, however often the OS calls set_time. This
-- block drives the controller's rtc_* inputs instead of a DS3231: the CPU
-- writes the six fields (binary, not the chip's BCD) and a commit, and `valid`
-- pulses for ONE clock, which is exactly the one-clock load the controller is
-- built for; its counters then free-run from the new value. kbusd on a card
-- fills it with the host's time (channel 6, kbusd.m).
--
-- Registers, I/O page 0x030-0x037 (the host's rtcset block has the same
-- addresses, with BCD bytes for the chip and a busy flag -- a program tells the
-- two apart by reading 0x036: here it is the marker 5Ch, there 0 or 1):
--   0x030 year (1986..4095)  0x031 month (1..12)  0x032 day (1..31)
--   0x033 hour (0..23)       0x034 minute (0..59) 0x035 second (0..59)
--   0x036 write: commit (any value); read: 0000005Ch
-- Reads of 0x030-0x035 return what was written. Out-of-range values are the
-- writer's problem: the controller stores whatever it is given.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity soft_clock is
    port (
        clk, reset : in  std_logic;
        stb, we    : in  std_logic;                         -- one access per strobe cycle
        adr        : in  std_logic_vector(2 downto 0);
        dat_i      : in  std_logic_vector(31 downto 0);
        dat_o      : out std_logic_vector(31 downto 0);
        rtc_valid  : out std_logic;                         -- one clock after the commit
        rtc_year   : out integer range 0 to 4095;
        rtc_month  : out integer range 0 to 15;
        rtc_day    : out integer range 0 to 31;
        rtc_hour   : out integer range 0 to 31;
        rtc_min    : out integer range 0 to 63;
        rtc_sec    : out integer range 0 to 63);
end soft_clock;

architecture rtl of soft_clock is
    signal y  : unsigned(11 downto 0) := (others => '0');
    signal mo : unsigned(3 downto 0)  := (others => '0');
    signal d  : unsigned(4 downto 0)  := (others => '0');
    signal h  : unsigned(4 downto 0)  := (others => '0');
    signal mi : unsigned(5 downto 0)  := (others => '0');
    signal s  : unsigned(5 downto 0)  := (others => '0');
    signal go : std_logic := '0';
begin
    rtc_valid <= go;
    rtc_year  <= to_integer(y);  rtc_month <= to_integer(mo); rtc_day <= to_integer(d);
    rtc_hour  <= to_integer(h);  rtc_min   <= to_integer(mi); rtc_sec <= to_integer(s);

    with adr select dat_o <=
        std_logic_vector(resize(y, 32))  when "000",
        std_logic_vector(resize(mo, 32)) when "001",
        std_logic_vector(resize(d, 32))  when "010",
        std_logic_vector(resize(h, 32))  when "011",
        std_logic_vector(resize(mi, 32)) when "100",
        std_logic_vector(resize(s, 32))  when "101",
        x"0000005C"                      when others;

    process (clk)
    begin
        if rising_edge(clk) then
            go <= '0';
            if reset = '1' then
                y <= (others => '0'); mo <= (others => '0'); d <= (others => '0');
                h <= (others => '0'); mi <= (others => '0'); s <= (others => '0');
            elsif stb = '1' and we = '1' then
                case adr is
                    when "000"  => y  <= unsigned(dat_i(11 downto 0));
                    when "001"  => mo <= unsigned(dat_i(3 downto 0));
                    when "010"  => d  <= unsigned(dat_i(4 downto 0));
                    when "011"  => h  <= unsigned(dat_i(4 downto 0));
                    when "100"  => mi <= unsigned(dat_i(5 downto 0));
                    when "101"  => s  <= unsigned(dat_i(5 downto 0));
                    when "110"  => go <= '1';
                    when others => null;
                end case;
            end if;
        end if;
    end process;
end rtl;
