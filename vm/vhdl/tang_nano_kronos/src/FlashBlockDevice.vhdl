library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- Flash Block Device Adapter
-- Presents SPI flash as a block device with 512-byte sectors
-- Maps disk image starting at flash offset 0x100000 (after 1MB bitstream)

entity FlashBlockDevice is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;

        -- Wishbone interface
        dat_i       : in std_logic_vector(31 downto 0);
        dat_o       : out std_logic_vector(31 downto 0);
        adr_i       : in std_logic_vector(7 downto 0);   -- Register address
        stb_i       : in std_logic;
        we_i        : in std_logic;
        ack_o       : out std_logic;

        -- SPI Flash controller interface
        flash_cmd_read   : out std_logic;
        flash_cmd_addr   : out std_logic_vector(23 downto 0);
        flash_cmd_ready  : in std_logic;
        flash_data_out   : in std_logic_vector(7 downto 0);
        flash_data_valid : in std_logic
    );
end FlashBlockDevice;

architecture Behavioral of FlashBlockDevice is

    -- Register addresses
    constant REG_STATUS  : std_logic_vector(7 downto 0) := X"00";  -- Status/Command
    constant REG_SECTOR_L: std_logic_vector(7 downto 0) := X"01";  -- Sector low word
    constant REG_SECTOR_H: std_logic_vector(7 downto 0) := X"02";  -- Sector high word
    constant REG_DATA    : std_logic_vector(7 downto 0) := X"03";  -- Data buffer

    -- Status bits
    signal status_busy  : std_logic := '0';
    signal status_ready : std_logic := '1';
    signal status_error : std_logic := '0';

    -- Sector buffer (512 bytes = 128 x 32-bit words)
    type sector_buffer_type is array(0 to 127) of std_logic_vector(31 downto 0);
    signal sector_buffer : sector_buffer_type := (others => (others => '0'));

    -- Sector address register
    signal sector_addr : std_logic_vector(31 downto 0) := (others => '0');

    -- Read state machine
    type read_state_type is (IDLE, READ_SECTOR, READ_BYTE, WAIT_DATA);
    signal read_state : read_state_type := IDLE;

    -- Byte counter for sector read (0-511)
    signal byte_count : integer range 0 to 511 := 0;

    -- Buffer write pointer (0-127 words)
    signal buffer_ptr : integer range 0 to 127 := 0;

    -- 4-byte accumulator for building 32-bit words
    signal byte_acc : std_logic_vector(31 downto 0) := (others => '0');
    signal byte_pos : integer range 0 to 3 := 0;  -- Position in current word (0-3)

    -- Disk image offset in flash (1 MB = 0x100000)
    constant DISK_OFFSET : std_logic_vector(23 downto 0) := X"100000";

    -- Wishbone acknowledgment
    signal ack_reg : std_logic := '0';

begin

    ack_o <= ack_reg;

    -- Status register construction
    dat_o <= (
        31 downto 8 => '0',
        7 => status_busy,
        6 => status_ready,
        5 downto 1 => "00000",
        0 => status_error
    ) when adr_i = REG_STATUS else
    sector_addr(15 downto 0) & X"0000" when adr_i = REG_SECTOR_L else
    sector_addr(31 downto 16) & X"0000" when adr_i = REG_SECTOR_H else
    sector_buffer(conv_integer(adr_i(6 downto 0))) when adr_i(7) = '1' else  -- Data buffer access
    (others => '0');

    -- Wishbone interface
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                ack_reg <= '0';
                sector_addr <= (others => '0');
                status_ready <= '1';
                status_busy <= '0';
                status_error <= '0';

            else
                ack_reg <= stb_i and not ack_reg;  -- ACK one cycle after STB

                if stb_i = '1' and we_i = '1' and ack_reg = '0' then
                    -- Write to registers
                    case adr_i is
                        when REG_STATUS =>
                            -- Writing 1 to bit 0 triggers sector read
                            if dat_i(0) = '1' and status_busy = '0' then
                                status_busy <= '1';
                                status_ready <= '0';
                                status_error <= '0';
                                byte_count <= 0;
                                buffer_ptr <= 0;
                                byte_pos <= 0;
                                byte_acc <= (others => '0');
                                read_state <= READ_SECTOR;
                            end if;

                        when REG_SECTOR_L =>
                            sector_addr(15 downto 0) <= dat_i(31 downto 16);

                        when REG_SECTOR_H =>
                            sector_addr(31 downto 16) <= dat_i(31 downto 16);

                        when others =>
                            null;  -- Data buffer is read-only
                    end case;
                end if;
            end if;
        end if;
    end process;

    -- Sector read state machine
    process(clk_i)
        variable flash_addr : std_logic_vector(23 downto 0);
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                read_state <= IDLE;
                flash_cmd_read <= '0';
                flash_cmd_addr <= (others => '0');

            else
                flash_cmd_read <= '0';  -- Default

                case read_state is
                    when IDLE =>
                        -- Wait for command
                        null;

                    when READ_SECTOR =>
                        if flash_cmd_ready = '1' then
                            -- Calculate flash address: DISK_OFFSET + (sector * 512) + byte_offset
                            -- sector_addr is 32-bit sector number, multiply by 512 (shift left 9)
                            flash_addr := DISK_OFFSET + (sector_addr(14 downto 0) & "000000000") + conv_std_logic_vector(byte_count, 24);
                            flash_cmd_addr <= flash_addr;
                            flash_cmd_read <= '1';
                            read_state <= WAIT_DATA;
                        end if;

                    when WAIT_DATA =>
                        if flash_data_valid = '1' then
                            -- Accumulate bytes into 32-bit word (little-endian)
                            case byte_pos is
                                when 0 => byte_acc(7 downto 0) <= flash_data_out;
                                when 1 => byte_acc(15 downto 8) <= flash_data_out;
                                when 2 => byte_acc(23 downto 16) <= flash_data_out;
                                when 3 =>
                                    byte_acc(31 downto 24) <= flash_data_out;
                                    -- Write complete word to buffer
                                    sector_buffer(buffer_ptr) <= byte_acc(23 downto 0) & flash_data_out;
                                    if buffer_ptr < 127 then
                                        buffer_ptr <= buffer_ptr + 1;
                                    end if;
                            end case;

                            if byte_pos = 3 then
                                byte_pos <= 0;
                            else
                                byte_pos <= byte_pos + 1;
                            end if;

                            if byte_count = 511 then
                                -- Sector read complete
                                status_busy <= '0';
                                status_ready <= '1';
                                read_state <= IDLE;
                            else
                                byte_count <= byte_count + 1;
                                read_state <= READ_SECTOR;  -- Read next byte
                            end if;
                        end if;

                end case;
            end if;
        end if;
    end process;

end Behavioral;
