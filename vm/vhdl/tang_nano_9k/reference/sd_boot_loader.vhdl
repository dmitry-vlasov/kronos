library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Boot-from-microSD loader for Tang Nano 9K.
-- Reads the first NUM_SECTORS sectors (NUM_SECTORS*128 32-bit words) from the SD
-- card and presents them on a simple RAM write port, so the board can boot from
-- the card instead of the hard-coded BootROM. Bytes are assembled little-endian
-- (byte0 = LSB), matching how disk images are stored.
--
-- Wraps sd_reader and exposes the SD SPI pins. `done` asserts when all words are
-- loaded; `fail` asserts if the card init/read fails (caller can then fall back).

entity sd_boot_loader is
    generic (
        NUM_SECTORS : integer := 4;     -- 4 sectors = 512 words = 2 KB boot sector
        CLK_DIV     : integer := 64      -- sd_reader SPI clock divider
    );
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;        -- active high
        -- RAM write port (word addressed)
        wr_addr  : out std_logic_vector(8 downto 0);   -- 0 .. NUM_SECTORS*128-1
        wr_data  : out std_logic_vector(31 downto 0);
        wr_en    : out std_logic;
        done     : out std_logic;
        fail     : out std_logic;
        -- SD SPI pins
        sd_clk   : out std_logic;
        sd_cs    : out std_logic;
        sd_mosi  : out std_logic;
        sd_miso  : in  std_logic
    );
end sd_boot_loader;

architecture rtl of sd_boot_loader is
    signal rd_req     : std_logic := '0';
    signal lba        : std_logic_vector(31 downto 0) := (others => '0');
    signal s_data     : std_logic_vector(7 downto 0);
    signal s_dvalid   : std_logic;
    signal s_ready    : std_logic;
    signal s_error    : std_logic;

    type st_t is (L_INIT, L_REQ, L_DATA, L_WAITRDY, L_DONE, L_FAIL);
    signal st     : st_t := L_INIT;
    signal sector : integer range 0 to NUM_SECTORS := 0;
    signal wcount : integer range 0 to 127 := 0;
    signal bcount : integer range 0 to 3 := 0;
    signal wbuf   : std_logic_vector(23 downto 0) := (others => '0');
begin
    sd : entity work.sd_reader
        generic map (CLK_DIV => CLK_DIV)
        port map (clk=>clk, reset=>reset, rd_req=>rd_req, lba=>lba,
                  data=>s_data, data_valid=>s_dvalid, ready=>s_ready, error=>s_error,
                  sd_clk=>sd_clk, sd_cs=>sd_cs, sd_mosi=>sd_mosi, sd_miso=>sd_miso);

    process (clk)
    begin
        if rising_edge(clk) then
            rd_req <= '0';
            wr_en  <= '0';
            if reset = '1' then
                st <= L_INIT; sector <= 0; wcount <= 0; bcount <= 0;
                done <= '0'; fail <= '0';
            else
                case st is
                    when L_INIT =>                    -- wait for card init
                        if s_error = '1' then st <= L_FAIL;
                        elsif s_ready = '1' then st <= L_REQ; end if;

                    when L_REQ =>                      -- start reading `sector`
                        lba <= std_logic_vector(to_unsigned(sector, 32));
                        rd_req <= '1';
                        wcount <= 0; bcount <= 0;
                        st <= L_DATA;

                    when L_DATA =>
                        if s_error = '1' then
                            st <= L_FAIL;
                        elsif s_dvalid = '1' then
                            case bcount is
                                when 0 => wbuf(7 downto 0)   <= s_data;
                                when 1 => wbuf(15 downto 8)  <= s_data;
                                when 2 => wbuf(23 downto 16) <= s_data;
                                when others => null;        -- byte3: emit the word
                            end case;
                            if bcount = 3 then
                                wr_data <= s_data & wbuf;   -- byte3 & byte2,1,0 = little-endian word
                                wr_addr <= std_logic_vector(to_unsigned(sector*128 + wcount, 9));
                                wr_en   <= '1';
                                bcount  <= 0;
                                if wcount = 127 then         -- sector complete
                                    if sector = NUM_SECTORS-1 then
                                        st <= L_DONE;
                                    else
                                        sector <= sector + 1;
                                        st <= L_WAITRDY;
                                    end if;
                                else
                                    wcount <= wcount + 1;
                                end if;
                            else
                                bcount <= bcount + 1;
                            end if;
                        end if;

                    when L_WAITRDY =>                  -- reader returns to ready between sectors
                        if s_error = '1' then st <= L_FAIL;
                        elsif s_ready = '1' then st <= L_REQ; end if;

                    when L_DONE =>
                        done <= '1';

                    when L_FAIL =>
                        fail <= '1';
                end case;
            end if;
        end if;
    end process;
end rtl;
