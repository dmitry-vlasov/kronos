library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- SPI Flash Controller for W25Q32 (4MB flash on Tang Nano 9K)
-- Supports read operations at up to 50 MHz SPI clock
-- Simple interface for reading sectors from flash

entity SPIFlashController is
    port (
        clk_i       : in std_logic;   -- System clock (27 MHz)
        rst_i       : in std_logic;   -- Reset

        -- Command interface
        cmd_read    : in std_logic;   -- Start read command
        cmd_addr    : in std_logic_vector(23 downto 0);  -- 24-bit flash address
        cmd_ready   : out std_logic;  -- Ready for command

        -- Data interface
        data_out    : out std_logic_vector(7 downto 0);  -- Read data
        data_valid  : out std_logic;  -- Data valid pulse

        -- SPI Flash pins
        spi_cs_n    : out std_logic;  -- Chip select (active low)
        spi_clk     : out std_logic;  -- SPI clock
        spi_mosi    : out std_logic;  -- Master out, slave in
        spi_miso    : in std_logic    -- Master in, slave out
    );
end SPIFlashController;

architecture Behavioral of SPIFlashController is

    -- SPI Flash commands
    constant CMD_READ : std_logic_vector(7 downto 0) := X"03";  -- Read data

    -- State machine
    type state_type is (
        IDLE,
        SEND_CMD,
        SEND_ADDR_H,
        SEND_ADDR_M,
        SEND_ADDR_L,
        READ_DATA,
        DONE
    );
    signal state : state_type := IDLE;

    -- Bit counter for SPI byte transmission
    signal bit_count : integer range 0 to 7 := 0;

    -- Shift registers
    signal tx_shift : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_shift : std_logic_vector(7 downto 0) := (others => '0');

    -- Stored address
    signal flash_addr : std_logic_vector(23 downto 0) := (others => '0');

    -- SPI clock divider (27MHz / 4 = 6.75 MHz SPI clock)
    signal spi_clk_div : integer range 0 to 3 := 0;
    signal spi_clk_int : std_logic := '0';
    signal spi_clk_en : std_logic := '0';  -- Clock enable for SPI operations

begin

    -- SPI clock generation (divide by 4 for ~6.75 MHz)
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' or spi_clk_en = '0' then
                spi_clk_div <= 0;
                spi_clk_int <= '0';
            else
                if spi_clk_div = 3 then
                    spi_clk_div <= 0;
                    spi_clk_int <= not spi_clk_int;
                else
                    spi_clk_div <= spi_clk_div + 1;
                end if;
            end if;
        end if;
    end process;

    spi_clk <= spi_clk_int;

    -- Main state machine
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                state <= IDLE;
                spi_cs_n <= '1';
                spi_clk_en <= '0';
                spi_mosi <= '0';
                bit_count <= 0;
                cmd_ready <= '1';
                data_valid <= '0';
                flash_addr <= (others => '0');
                tx_shift <= (others => '0');
                rx_shift <= (others => '0');

            else
                -- Default values
                data_valid <= '0';

                case state is
                    when IDLE =>
                        spi_cs_n <= '1';
                        spi_clk_en <= '0';
                        cmd_ready <= '1';

                        if cmd_read = '1' then
                            flash_addr <= cmd_addr;
                            spi_cs_n <= '0';  -- Assert CS
                            spi_clk_en <= '1';  -- Enable SPI clock
                            tx_shift <= CMD_READ;
                            bit_count <= 7;
                            cmd_ready <= '0';
                            state <= SEND_CMD;
                        end if;

                    when SEND_CMD =>
                        -- Wait for SPI clock falling edge to shift out data
                        if spi_clk_int = '0' and spi_clk_div = 1 then
                            spi_mosi <= tx_shift(7);
                            tx_shift <= tx_shift(6 downto 0) & '0';

                            if bit_count = 0 then
                                tx_shift <= flash_addr(23 downto 16);  -- Prepare high address byte
                                bit_count <= 7;
                                state <= SEND_ADDR_H;
                            else
                                bit_count <= bit_count - 1;
                            end if;
                        end if;

                    when SEND_ADDR_H =>
                        if spi_clk_int = '0' and spi_clk_div = 1 then
                            spi_mosi <= tx_shift(7);
                            tx_shift <= tx_shift(6 downto 0) & '0';

                            if bit_count = 0 then
                                tx_shift <= flash_addr(15 downto 8);  -- Prepare mid address byte
                                bit_count <= 7;
                                state <= SEND_ADDR_M;
                            else
                                bit_count <= bit_count - 1;
                            end if;
                        end if;

                    when SEND_ADDR_M =>
                        if spi_clk_int = '0' and spi_clk_div = 1 then
                            spi_mosi <= tx_shift(7);
                            tx_shift <= tx_shift(6 downto 0) & '0';

                            if bit_count = 0 then
                                tx_shift <= flash_addr(7 downto 0);  -- Prepare low address byte
                                bit_count <= 7;
                                state <= SEND_ADDR_L;
                            else
                                bit_count <= bit_count - 1;
                            end if;
                        end if;

                    when SEND_ADDR_L =>
                        if spi_clk_int = '0' and spi_clk_div = 1 then
                            spi_mosi <= tx_shift(7);
                            tx_shift <= tx_shift(6 downto 0) & '0';

                            if bit_count = 0 then
                                bit_count <= 7;
                                state <= READ_DATA;
                            else
                                bit_count <= bit_count - 1;
                            end if;
                        end if;

                    when READ_DATA =>
                        -- Sample on rising edge of SPI clock
                        if spi_clk_int = '1' and spi_clk_div = 1 then
                            rx_shift <= rx_shift(6 downto 0) & spi_miso;

                            if bit_count = 0 then
                                -- Byte complete
                                data_out <= rx_shift(6 downto 0) & spi_miso;
                                data_valid <= '1';
                                state <= DONE;
                            else
                                bit_count <= bit_count - 1;
                            end if;
                        end if;

                    when DONE =>
                        spi_cs_n <= '1';
                        spi_clk_en <= '0';
                        state <= IDLE;

                end case;
            end if;
        end if;
    end process;

end Behavioral;
