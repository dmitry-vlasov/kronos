library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- Raw microSD signal probe. Runs sd_reader init once (fast timeout) and latches
-- the most fundamental signals, so we can tell a dead/mis-wired card from a
-- protocol failure:
--   LED1 heartbeat
--   LED2 SCLK toggled     -> the reader is actually clocking the SD bus
--   LED3 MISO went low     -> the card is DRIVING data back (it's alive/wired)
--   LED4 card initialised  -> full SPI init OK
--   LED5 card error         -> init timed out (fast: ~1.5 s)
-- Reading (with the datasheet pinout + DAT1/DAT2 high):
--   LED2 off              -> reader not clocking (design/clock problem)
--   LED2 on, LED3 off     -> MISO stuck high -> card not responding
--                            (power / contact / MISO pin) -- NOT a protocol issue
--   LED2+LED3 on, LED4 off, LED5 on -> card answers but init fails (protocol/card)
--   LED4 on               -> SD works

entity OneChipBookSDRaw is
    generic ( RESET_CYCLES : integer := 200000; CLK_DIV : integer := 64; POLL_MAX : integer := 30000 );
    port (
        clk     : in  std_logic;
        rst_n   : in  std_logic;
        led     : out std_logic_vector(8 downto 0);
        sd_sclk : out std_logic;
        sd_mosi : out std_logic;
        sd_cs   : out std_logic;
        sd_miso : in  std_logic;
        sd_dat1 : out std_logic;
        sd_dat2 : out std_logic
    );
end OneChipBookSDRaw;

architecture Behaviour of OneChipBookSDRaw is
    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');
    signal sclk_int  : std_logic;
    signal ready, error, dvalid : std_logic;
    signal data      : std_logic_vector(7 downto 0);
    signal l_sclk, l_miso, l_ready, l_error : std_logic := '0';
begin
    sd_dat1 <= '1';
    sd_dat2 <= '1';
    sd_sclk <= sclk_int;

    process (clk)
    begin
        if rising_edge(clk) then
            prescaler <= prescaler + 1;
            if rst_n = '0' then reset <= '1'; reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then reset <= '0';
            else reset <= '1'; reset_cnt <= reset_cnt + 1; end if;
        end if;
    end process;

    sd : entity work.sd_reader
        generic map (CLK_DIV => CLK_DIV, POLL_MAX => POLL_MAX)
        port map (clk => clk, reset => reset, rd_req => '0', lba => (others => '0'),
                  data => data, data_valid => dvalid, ready => ready, error => error,
                  sd_clk => sclk_int, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                l_sclk <= '0'; l_miso <= '0'; l_ready <= '0'; l_error <= '0';
            else
                if sclk_int = '1' then l_sclk <= '1'; end if;
                if sd_miso = '0' then l_miso <= '1'; end if;
                if ready = '1'    then l_ready <= '1'; end if;
                if error = '1'    then l_error <= '1'; end if;
            end if;
        end if;
    end process;

    led(0) <= prescaler(23);
    led(1) <= l_sclk;
    led(2) <= l_miso;
    led(3) <= l_ready;
    led(4) <= l_error;
    led(5) <= '0';
    led(6) <= '0';
    led(7) <= '0';
    led(8) <= reset;
end architecture Behaviour;
