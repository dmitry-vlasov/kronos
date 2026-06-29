library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- RAM-based Disk Controller for testing
-- Emulates a small disk in FPGA block RAM
-- Contains the first few sectors of xd0.dsk for bootloader testing

entity RAMDiskController is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;

        -- Wishbone interface
        dat_i       : in std_logic_vector(31 downto 0);
        dat_o       : out std_logic_vector(31 downto 0);
        adr_i       : in std_logic_vector(7 downto 0);   -- Register address
        stb_i       : in std_logic;
        we_i        : in std_logic;
        ack_o       : out std_logic
    );
end RAMDiskController;

architecture Behavioral of RAMDiskController is

    -- Register addresses (ATA-compatible)
    -- Standard ATA register map:
    -- 0: Data Register
    -- 1: Error/Features
    -- 2: Sector Count
    -- 3: Sector Number (LBA low / CHS sector)
    -- 4: Cylinder Low (LBA mid)
    -- 5: Cylinder High (LBA high)
    -- 6: Drive/Head
    -- 7: Status/Command
    constant REG_DATA    : std_logic_vector(7 downto 0) := X"00";  -- Data buffer (ATA register 0)
    constant REG_ERROR   : std_logic_vector(7 downto 0) := X"01";  -- Error register (read-only)
    constant REG_SECCOUNT: std_logic_vector(7 downto 0) := X"02";  -- Sector count
    constant REG_SECNUM  : std_logic_vector(7 downto 0) := X"03";  -- Sector number (LBA bits 0-7)
    constant REG_CYL_LO  : std_logic_vector(7 downto 0) := X"04";  -- Cylinder low (LBA bits 8-15)
    constant REG_CYL_HI  : std_logic_vector(7 downto 0) := X"05";  -- Cylinder high (LBA bits 16-23)
    constant REG_DRVHEAD : std_logic_vector(7 downto 0) := X"06";  -- Drive/Head (LBA bits 24-27)
    constant REG_STATUS  : std_logic_vector(7 downto 0) := X"07";  -- Status/Command (ATA register 7)

    -- Status bits
    signal status_busy  : std_logic := '0';
    signal status_ready : std_logic := '1';
    signal status_error : std_logic := '0';

    -- Sector buffer (512 bytes = 128 x 32-bit words)
    type sector_buffer_type is array(0 to 127) of std_logic_vector(31 downto 0);
    signal sector_buffer : sector_buffer_type := (others => (others => '0'));

    -- Sector address register
    signal sector_addr : std_logic_vector(31 downto 0) := (others => '0');

    -- Buffer read pointer (auto-increments when reading DATA register)
    signal buffer_read_ptr : integer range 0 to 127 := 0;

    -- RAM disk storage (16 sectors = 8KB)
    -- This holds the directory and critical boot files
    type disk_ram_type is array(0 to 2047) of std_logic_vector(31 downto 0);

    function init_disk_ram return disk_ram_type is
        variable temp : disk_ram_type := (others => (others => '0'));
    begin
        -- Empty disk - all zeros
        -- This will cause bootloader to immediately print "failed to mount XD0"
        -- instead of trying to read missing sectors
        return temp;
    end function;

    signal disk_ram : disk_ram_type := init_disk_ram;

    -- Wishbone acknowledgment
    signal ack_reg : std_logic := '0';

    -- Read state
    signal read_pending : std_logic := '0';

begin

    ack_o <= ack_reg;

    -- Data output multiplexer (ATA-compatible)
    dat_o <=
        -- Register 0: Data (32-bit, auto-increment on read)
        sector_buffer(buffer_read_ptr) when adr_i = REG_DATA else
        -- Register 1: Error (not implemented, return 0)
        (others => '0') when adr_i = REG_ERROR else
        -- Register 2: Sector Count (not used in our simple implementation)
        (others => '0') when adr_i = REG_SECCOUNT else
        -- Register 3: Sector Number / LBA low
        (31 downto 8 => '0') & sector_addr(7 downto 0) when adr_i = REG_SECNUM else
        -- Register 4: Cylinder Low / LBA mid
        (31 downto 8 => '0') & sector_addr(15 downto 8) when adr_i = REG_CYL_LO else
        -- Register 5: Cylinder High / LBA high
        (31 downto 8 => '0') & sector_addr(23 downto 16) when adr_i = REG_CYL_HI else
        -- Register 6: Drive/Head (return ready, LBA mode, drive 0)
        X"000000E0" when adr_i = REG_DRVHEAD else
        -- Register 7: Status (ATA status bits)
        -- Bit 7: BSY (Busy)
        -- Bit 6: DRDY (Drive Ready)
        -- Bit 3: DRQ (Data Request) - set when data is ready
        -- Bit 0: ERR (Error)
        (31 downto 8 => '0',
         7 => status_busy,
         6 => status_ready,
         5 => '0',
         4 => '0',
         3 => status_ready,  -- DRQ = ready when not busy
         2 => '0',
         1 => '0',
         0 => status_error
        ) when adr_i = REG_STATUS else
        (others => '0');

    -- Wishbone interface and disk operations
    process(clk_i)
        variable sector_num : integer range 0 to 15;
        variable word_offset : integer range 0 to 127;
        variable ram_addr : integer range 0 to 2047;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                ack_reg <= '0';
                sector_addr <= (others => '0');
                status_ready <= '1';
                status_busy <= '0';
                status_error <= '0';
                read_pending <= '0';
                buffer_read_ptr <= 0;
                sector_buffer <= (others => (others => '0'));

            else
                -- Generate ACK one cycle after STB
                ack_reg <= stb_i and not ack_reg;

                -- Handle read pending (instant read from RAM)
                if read_pending = '1' then
                    read_pending <= '0';
                    status_busy <= '0';
                    status_ready <= '1';
                    buffer_read_ptr <= 0;  -- Reset buffer pointer for new sector

                    -- Copy sector from RAM disk to buffer
                    sector_num := conv_integer(sector_addr(3 downto 0));  -- Support sectors 0-15

                    if sector_num < 16 then
                        -- Valid sector, copy to buffer
                        for i in 0 to 127 loop
                            ram_addr := sector_num * 128 + i;
                            if ram_addr < 2048 then
                                sector_buffer(i) <= disk_ram(ram_addr);
                            else
                                sector_buffer(i) <= (others => '0');
                            end if;
                        end loop;
                        status_error <= '0';
                    else
                        -- Sector out of range
                        sector_buffer <= (others => (others => '0'));
                        status_error <= '1';
                    end if;
                end if;

                -- Auto-increment buffer pointer when DATA register is read
                if stb_i = '1' and we_i = '0' and adr_i = REG_DATA and ack_reg = '0' then
                    if buffer_read_ptr < 127 then
                        buffer_read_ptr <= buffer_read_ptr + 1;
                    end if;
                end if;

                -- Handle wishbone writes (ATA-compatible)
                if stb_i = '1' and we_i = '1' and ack_reg = '0' then
                    case adr_i is
                        when REG_SECNUM =>
                            -- Sector Number (LBA bits 0-7)
                            sector_addr(7 downto 0) <= dat_i(7 downto 0);

                        when REG_CYL_LO =>
                            -- Cylinder Low (LBA bits 8-15)
                            sector_addr(15 downto 8) <= dat_i(7 downto 0);

                        when REG_CYL_HI =>
                            -- Cylinder High (LBA bits 16-23)
                            sector_addr(23 downto 16) <= dat_i(7 downto 0);

                        when REG_DRVHEAD =>
                            -- Drive/Head (LBA bits 24-27 in lower 4 bits)
                            sector_addr(27 downto 24) <= dat_i(3 downto 0);

                        when REG_STATUS =>
                            -- Command register (write to register 7)
                            -- ATA Read Sectors command = 0x20
                            -- For simplicity, any write triggers read
                            if status_busy = '0' then
                                status_busy <= '1';
                                status_ready <= '0';
                                read_pending <= '1';  -- Will process next cycle
                            end if;

                        when others =>
                            null;  -- Ignore writes to other registers
                    end case;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
