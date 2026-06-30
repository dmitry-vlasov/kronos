library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Standalone microSD bring-up test for Tang Nano 9K (no CPU).
-- After power-on it initialises the card and reads sector 0, then reports on the
-- LEDs. Write a known image to the card first (raw): e.g. `dd if=xd0.dsk of=/dev/sdX
-- bs=512` so sector 0 = xd0.dsk[0:512] (byte0=0x90, byte1=0x00). The signature
-- LEDs then confirm the data path end-to-end.
--
-- LEDs are active-low (lit = '0'):
--   LED0 = heartbeat (FPGA alive)
--   LED1 = card init done (sd_reader ready)
--   LED2 = sector 0 read complete (512 bytes received)
--   LED3 = error (init or read failed)
--   LED4 = byte0 == 0x90   } both lit => sector 0 matches xd0.dsk's first word,
--   LED5 = byte1 == 0x00   } i.e. the real card was read correctly

entity sd_test_top is
    port (
        clk_27mhz : in  std_logic;
        led       : out std_logic_vector(5 downto 0);
        sd_clk    : out std_logic;
        sd_cs     : out std_logic;
        sd_mosi   : out std_logic;
        sd_miso   : in  std_logic
    );
end sd_test_top;

architecture rtl of sd_test_top is
    signal reset_cnt  : unsigned(19 downto 0) := (others => '0');
    signal reset      : std_logic := '1';
    signal prescaler  : unsigned(23 downto 0) := (others => '0');

    signal rd_req     : std_logic := '0';
    signal lba        : std_logic_vector(31 downto 0) := (others => '0');
    signal data       : std_logic_vector(7 downto 0);
    signal data_valid : std_logic;
    signal ready      : std_logic;
    signal error      : std_logic;

    signal byte_idx   : integer range 0 to 512 := 0;
    signal byte0      : std_logic_vector(7 downto 0) := (others => '1');
    signal byte1      : std_logic_vector(7 downto 0) := (others => '1');
    signal read_done  : std_logic := '0';

    type st_t is (S_WAIT, S_REQ, S_READ, S_DONE);
    signal st : st_t := S_WAIT;
begin
    -- power-on reset (~38 us) + heartbeat
    process (clk_27mhz)
    begin
        if rising_edge(clk_27mhz) then
            if reset_cnt /= x"FFFFF" then
                reset_cnt <= reset_cnt + 1;
                reset     <= '1';
            else
                reset <= '0';
            end if;
            prescaler <= prescaler + 1;
        end if;
    end process;

    sd : entity work.sd_reader
        generic map (CLK_DIV => 64)   -- ~211 kHz: safe for first bring-up
        port map (
            clk=>clk_27mhz, reset=>reset, rd_req=>rd_req, lba=>lba,
            data=>data, data_valid=>data_valid, ready=>ready, error=>error,
            sd_clk=>sd_clk, sd_cs=>sd_cs, sd_mosi=>sd_mosi, sd_miso=>sd_miso);

    -- read sector 0 once, capture the first two bytes
    process (clk_27mhz)
    begin
        if rising_edge(clk_27mhz) then
            rd_req <= '0';
            if reset = '1' then
                st <= S_WAIT; byte_idx <= 0; read_done <= '0';
            else
                case st is
                    when S_WAIT =>
                        if ready = '1' then
                            lba <= (others => '0');   -- sector 0
                            rd_req <= '1';
                            st <= S_REQ;
                        end if;
                    when S_REQ =>
                        st <= S_READ;                 -- give the reader a cycle to go busy
                    when S_READ =>
                        if data_valid = '1' then
                            if byte_idx = 0 then byte0 <= data; end if;
                            if byte_idx = 1 then byte1 <= data; end if;
                            if byte_idx = 511 then
                                read_done <= '1'; st <= S_DONE;
                            else
                                byte_idx <= byte_idx + 1;
                            end if;
                        end if;
                    when S_DONE =>
                        null;
                end case;
            end if;
        end if;
    end process;

    led(0) <= not prescaler(22);                                   -- heartbeat
    led(1) <= not ready;                                          -- init done
    led(2) <= not read_done;                                      -- read complete
    led(3) <= not error;                                          -- error
    led(4) <= '0' when byte0 = x"90" else '1';                    -- xd0.dsk byte0
    led(5) <= '0' when byte1 = x"00" else '1';                    -- xd0.dsk byte1
end rtl;
