library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- microSD bring-up diagnostic for the OneChipBook. Inits the card in SPI mode
-- and reads sector 0, surfacing each stage on the LEDs so we can see WHERE it
-- stalls (vs the M3 design where SD status is buried). Re-reads continuously.
--
-- Drives DAT1/DAT2 (pins 61/66) HIGH: many SD cards need those lines pulled up
-- to enter/stay in SPI mode, and our design otherwise leaves them floating.
--
--   LED1 heartbeat
--   LED2 card initialised (SPI init succeeded -- card RESPONDED)   <-- the key one
--   LED3 card error (init or read failed / timed out)
--   LED4 read data started (at least one byte arrived)
--   LED5 full 512-byte sector read
--   LED6 first byte == 0x90 (matches boot.img -> data path correct)
--   LED7 byte 4 == 0x90 (second word low byte -> streaming correct)

entity OneChipBookSDTest is
    generic ( RESET_CYCLES : integer := 200000; CLK_DIV : integer := 64 );
    port (
        clk     : in  std_logic;
        rst_n   : in  std_logic;
        led     : out std_logic_vector(8 downto 0);
        sd_sclk : out std_logic;
        sd_mosi : out std_logic;
        sd_cs   : out std_logic;
        sd_miso : in  std_logic;
        sd_dat1 : out std_logic;      -- pin 61, held high for SPI mode
        sd_dat2 : out std_logic       -- pin 66, held high for SPI mode
    );
end OneChipBookSDTest;

architecture Behaviour of OneChipBookSDTest is
    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');

    signal rd_req   : std_logic := '0';
    signal lba      : std_logic_vector(31 downto 0) := (others => '0');
    signal data     : std_logic_vector(7 downto 0);
    signal dvalid, ready, error : std_logic;

    type st_t is (D_WAIT, D_REQ, D_READ, D_HOLD);
    signal st   : st_t := D_WAIT;
    signal bcnt : integer range 0 to 512 := 0;
    signal wait_cnt : integer range 0 to 2000000 := 0;

    signal l_ready, l_error, l_datastart, l_full, l_b0, l_b4 : std_logic := '0';
    signal byte0, byte4 : std_logic_vector(7 downto 0) := (others => '0');
begin
    sd_dat1 <= '1';
    sd_dat2 <= '1';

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
        generic map (CLK_DIV => CLK_DIV)
        port map (clk => clk, reset => reset, rd_req => rd_req, lba => lba,
                  data => data, data_valid => dvalid, ready => ready, error => error,
                  sd_clk => sd_sclk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    process (clk)
    begin
        if rising_edge(clk) then
            rd_req <= '0';
            if reset = '1' then
                st <= D_WAIT; bcnt <= 0; wait_cnt <= 0;
                l_ready <= '0'; l_error <= '0'; l_datastart <= '0';
                l_full <= '0'; l_b0 <= '0'; l_b4 <= '0';
            else
                if ready = '1' then l_ready <= '1'; end if;
                if error = '1' then l_error <= '1'; end if;
                case st is
                    when D_WAIT =>
                        if ready = '1' then lba <= (others => '0'); rd_req <= '1'; bcnt <= 0; st <= D_REQ; end if;
                    when D_REQ =>
                        st <= D_READ;              -- rd_req pulsed; wait for bytes
                    when D_READ =>
                        if error = '1' then st <= D_HOLD; wait_cnt <= 0;
                        elsif dvalid = '1' then
                            l_datastart <= '1';
                            if bcnt = 0 then byte0 <= data; end if;
                            if bcnt = 4 then byte4 <= data; end if;
                            if bcnt = 511 then
                                l_full <= '1';
                                if byte0 = X"90" then l_b0 <= '1'; end if;
                                if byte4 = X"90" then l_b4 <= '1'; end if;
                                st <= D_HOLD; wait_cnt <= 0;
                            else
                                bcnt <= bcnt + 1;
                            end if;
                        end if;
                    when D_HOLD =>                 -- pause, then re-read (live status)
                        if wait_cnt >= 1000000 then st <= D_WAIT;
                        else wait_cnt <= wait_cnt + 1; end if;
                end case;
            end if;
        end if;
    end process;

    led(0) <= prescaler(23);
    led(1) <= l_ready;
    led(2) <= l_error;
    led(3) <= l_datastart;
    led(4) <= l_full;
    led(5) <= l_b0;
    led(6) <= l_b4;
    led(7) <= '0';
    led(8) <= reset;
end architecture Behaviour;
