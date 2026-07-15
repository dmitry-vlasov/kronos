library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Minimal SPI-mode microSD / SDHC / SDXC sector reader for Tang Nano 9K.
--
-- Initialises the card in SPI mode (CMD0 / CMD8 / ACMD41 / CMD58) and reads
-- 512-byte sectors with CMD17, streaming the bytes out one per strobe. Supports
-- SDv2 / SDHC (block addressing) and SDv1 / SDSC (byte addressing).
--
-- Tang Nano 9K pins (LVCMOS33): SCLK=36, MOSI=37, CS=38, MISO=39.
-- SPI clock = clk / (2*CLK_DIV); at 27 MHz, CLK_DIV=64 => ~211 kHz (safe for the
-- 400 kHz init limit; raise later for read speed). mode-0 SPI (CPOL=0,CPHA=0).

entity sd_reader is
    generic (
        CLK_DIV  : integer := 64;
        POLL_MAX : integer := 1000000   -- response poll timeout (SPI bytes) before error
    );
    port (
        clk        : in  std_logic;                      -- system clock
        reset      : in  std_logic;                      -- active high
        rd_req     : in  std_logic;                      -- pulse to read sector `lba`
        lba        : in  std_logic_vector(31 downto 0);
        data       : out std_logic_vector(7 downto 0);
        data_valid : out std_logic;                      -- 1-cycle strobe per byte (512/sector)
        ready      : out std_logic;                      -- init done, idle, accepts rd_req
        error      : out std_logic;                      -- init or read failed (sticky)
        sd_clk     : out std_logic;
        sd_cs      : out std_logic;
        sd_mosi    : out std_logic;
        sd_miso    : in  std_logic
    );
end sd_reader;

architecture rtl of sd_reader is

    -- SPI half-period tick
    signal clkdiv_cnt : integer range 0 to CLK_DIV-1 := 0;
    signal spi_tick   : std_logic := '0';
    signal sclk_r     : std_logic := '0';

    -- byte-level SPI engine (mode 0): shift tx_byte out, capture rx_byte
    signal spi_start  : std_logic := '0';
    signal spi_busy   : std_logic := '0';
    signal spi_done   : std_logic := '0';
    signal tx_byte    : std_logic_vector(7 downto 0) := (others => '1');
    signal rx_byte    : std_logic_vector(7 downto 0) := (others => '0');
    signal bit_cnt    : integer range 0 to 7 := 0;
    signal phase      : std_logic := '0';

    -- control FSM
    type state_t is (
        ST_RESET, ST_POWERUP, ST_SEND, ST_RESP, ST_AFTER_R1,
        ST_EXTRA, ST_TOKEN, ST_DATA, ST_CRC, ST_NEXT, ST_IDLE, ST_FAIL);
    signal state    : state_t := ST_RESET;

    -- what to do after the current command's R1 comes back
    type kind_t is (K_INIT_NEXT, K_EXTRA_NEXT, K_ACMD41, K_READ);
    signal kind     : kind_t := K_INIT_NEXT;

    signal cmd_idx  : std_logic_vector(5 downto 0) := (others => '0');
    signal cmd_arg  : std_logic_vector(31 downto 0) := (others => '0');
    signal cmd_crc  : std_logic_vector(7 downto 0) := (others => '0');
    signal cmd_step : integer range 0 to 5 := 0;
    signal r1       : std_logic_vector(7 downto 0) := (others => '1');
    signal extra    : std_logic_vector(31 downto 0) := (others => '0');
    signal extra_n  : integer range 0 to 4 := 0;

    signal init_ph  : integer range 0 to 5 := 0;   -- CMD0,CMD8,CMD55,ACMD41,CMD58,done
    signal byte_cnt : integer range 0 to 511 := 0;
    signal crc_cnt  : integer range 0 to 7 := 0;  -- 2 CRC bytes + extra trailing clocks
    signal poll_cnt : integer range 0 to 2000000 := 0;
    signal sdhc     : std_logic := '0';
    signal powerup  : integer range 0 to 9 := 0;
    signal err_r    : std_logic := '0';
    signal cs_r     : std_logic := '1';

    -- launch a command: load idx/arg/crc + the "kind" of post-R1 handling
    procedure load_cmd(signal s_idx : out std_logic_vector(5 downto 0);
                       signal s_arg : out std_logic_vector(31 downto 0);
                       signal s_crc : out std_logic_vector(7 downto 0);
                       idx : std_logic_vector(5 downto 0);
                       arg : std_logic_vector(31 downto 0);
                       crc : std_logic_vector(7 downto 0)) is
    begin
        s_idx <= idx; s_arg <= arg; s_crc <= crc;
    end procedure;

begin
    sd_clk <= sclk_r;
    sd_cs  <= cs_r;
    error  <= err_r;

    -- SPI half-period tick
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                clkdiv_cnt <= 0; spi_tick <= '0';
            elsif clkdiv_cnt = CLK_DIV-1 then
                clkdiv_cnt <= 0; spi_tick <= '1';
            else
                clkdiv_cnt <= clkdiv_cnt + 1; spi_tick <= '0';
            end if;
        end if;
    end process;

    -- byte SPI engine
    process (clk)
    begin
        if rising_edge(clk) then
            spi_done <= '0';
            if reset = '1' then
                spi_busy <= '0'; sclk_r <= '0'; sd_mosi <= '1';
                bit_cnt <= 0; phase <= '0';
            elsif spi_busy = '0' then
                sclk_r <= '0';
                if spi_start = '1' then
                    spi_busy <= '1'; bit_cnt <= 7; phase <= '0';
                    sd_mosi  <= tx_byte(7);
                end if;
            elsif spi_tick = '1' then
                if phase = '0' then
                    sclk_r  <= '1';                       -- rising edge: card samples MOSI
                    rx_byte <= rx_byte(6 downto 0) & sd_miso;  -- master samples MISO
                    phase   <= '1';
                else
                    sclk_r <= '0';                        -- falling edge: present next bit
                    phase  <= '0';
                    if bit_cnt = 0 then
                        spi_busy <= '0'; spi_done <= '1';
                    else
                        bit_cnt <= bit_cnt - 1;
                        sd_mosi <= tx_byte(bit_cnt - 1);
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- control FSM
    process (clk)
    begin
        if rising_edge(clk) then
            spi_start  <= '0';
            data_valid <= '0';

            if reset = '1' then
                state <= ST_RESET; cs_r <= '1'; ready <= '0'; err_r <= '0';
                tx_byte <= x"FF"; init_ph <= 0; sdhc <= '0'; powerup <= 0;
            else
                case state is

                    when ST_RESET =>                       -- 80 clocks, CS high
                        cs_r <= '1'; ready <= '0'; err_r <= '0';
                        tx_byte <= x"FF"; powerup <= 0;
                        spi_start <= '1'; state <= ST_POWERUP;
                    when ST_POWERUP =>
                        if spi_done = '1' then
                            if powerup = 9 then
                                cs_r <= '0'; init_ph <= 0; state <= ST_NEXT;
                            else
                                powerup <= powerup + 1; tx_byte <= x"FF"; spi_start <= '1';
                            end if;
                        end if;

                    -- pick the next command (init sequence, or a read when idle)
                    when ST_NEXT =>
                        cmd_step <= 0; r1 <= x"FF"; extra <= (others => '0');
                        case init_ph is
                            when 0 => load_cmd(cmd_idx,cmd_arg,cmd_crc,"000000",x"00000000",x"95");  -- CMD0
                                      kind <= K_INIT_NEXT; extra_n <= 0; state <= ST_SEND;
                            when 1 => load_cmd(cmd_idx,cmd_arg,cmd_crc,"001000",x"000001AA",x"87");  -- CMD8
                                      kind <= K_EXTRA_NEXT; extra_n <= 4; state <= ST_SEND;
                            when 2 => load_cmd(cmd_idx,cmd_arg,cmd_crc,"110111",x"00000000",x"65");  -- CMD55
                                      kind <= K_INIT_NEXT; extra_n <= 0; state <= ST_SEND;
                            when 3 => load_cmd(cmd_idx,cmd_arg,cmd_crc,"101001",x"40000000",x"77");  -- ACMD41 (HCS)
                                      kind <= K_ACMD41; extra_n <= 0; state <= ST_SEND;
                            when 4 => load_cmd(cmd_idx,cmd_arg,cmd_crc,"111010",x"00000000",x"75");  -- CMD58
                                      kind <= K_EXTRA_NEXT; extra_n <= 4; state <= ST_SEND;
                            when others => ready <= '1'; state <= ST_IDLE;
                        end case;

                    when ST_IDLE =>
                        ready <= '1';
                        if rd_req = '1' then
                            ready <= '0'; cmd_step <= 0; r1 <= x"FF";
                            cmd_idx <= "010001";           -- CMD17
                            if sdhc = '1' then cmd_arg <= lba;
                            else cmd_arg <= std_logic_vector(shift_left(unsigned(lba), 9)); end if;
                            cmd_crc <= x"FF"; kind <= K_READ; extra_n <= 0;
                            state <= ST_SEND;
                        end if;

                    -- send the 6 command bytes
                    when ST_SEND =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            case cmd_step is
                                when 0 => tx_byte <= "01" & cmd_idx;
                                when 1 => tx_byte <= cmd_arg(31 downto 24);
                                when 2 => tx_byte <= cmd_arg(23 downto 16);
                                when 3 => tx_byte <= cmd_arg(15 downto 8);
                                when 4 => tx_byte <= cmd_arg(7 downto 0);
                                when others => tx_byte <= cmd_crc;
                            end case;
                            spi_start <= '1';
                        elsif spi_done = '1' then
                            if cmd_step = 5 then
                                poll_cnt <= 0; state <= ST_RESP;
                            else
                                cmd_step <= cmd_step + 1;
                            end if;
                        end if;

                    -- poll 0xFF until R1 (MSB=0) arrives
                    when ST_RESP =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            tx_byte <= x"FF"; spi_start <= '1';
                        elsif spi_done = '1' then
                            if rx_byte(7) = '0' then
                                r1 <= rx_byte; state <= ST_AFTER_R1;
                            elsif poll_cnt >= POLL_MAX then
                                err_r <= '1'; state <= ST_FAIL;
                            else
                                poll_cnt <= poll_cnt + 1;
                            end if;
                        end if;

                    when ST_AFTER_R1 =>
                        case kind is
                            when K_INIT_NEXT =>
                                init_ph <= init_ph + 1; state <= ST_NEXT;
                            when K_EXTRA_NEXT =>
                                extra <= (others => '0'); state <= ST_EXTRA;
                            when K_ACMD41 =>
                                if r1 = x"00" then init_ph <= 4;    -- card ready -> CMD58
                                else init_ph <= 2; end if;          -- retry CMD55+ACMD41
                                state <= ST_NEXT;
                            when K_READ =>
                                if r1 = x"00" then poll_cnt <= 0; state <= ST_TOKEN;
                                else err_r <= '1'; state <= ST_FAIL; end if;
                        end case;

                    -- read extra_n trailing bytes (R3/R7), then advance init
                    when ST_EXTRA =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            tx_byte <= x"FF"; spi_start <= '1';
                        elsif spi_done = '1' then
                            extra <= extra(23 downto 0) & rx_byte;
                            -- CCS = OCR bit 30 = bit 6 of the FIRST OCR byte (byte0)
                            if init_ph = 4 and extra_n = 4 then sdhc <= rx_byte(6); end if;
                            if extra_n = 1 then
                                init_ph <= init_ph + 1; state <= ST_NEXT;
                            else
                                extra_n <= extra_n - 1;
                            end if;
                        end if;

                    -- poll for the data start token 0xFE
                    when ST_TOKEN =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            tx_byte <= x"FF"; spi_start <= '1';
                        elsif spi_done = '1' then
                            if rx_byte = x"FE" then
                                byte_cnt <= 0; state <= ST_DATA;
                            elsif poll_cnt >= POLL_MAX then
                                err_r <= '1'; state <= ST_FAIL;
                            else
                                poll_cnt <= poll_cnt + 1;
                            end if;
                        end if;

                    -- stream 512 data bytes
                    when ST_DATA =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            tx_byte <= x"FF"; spi_start <= '1';
                        elsif spi_done = '1' then
                            data <= rx_byte; data_valid <= '1';
                            if byte_cnt = 511 then crc_cnt <= 0; state <= ST_CRC;
                            else byte_cnt <= byte_cnt + 1; end if;
                        end if;

                    -- consume the two CRC bytes
                    -- read the 2 CRC bytes, then send extra trailing 0xFF clocks so
                    -- the card releases the bus before the next command (some cards
                    -- hold the line for a few bytes after a read).
                    when ST_CRC =>
                        if spi_busy = '0' and spi_start = '0' and spi_done = '0' then
                            tx_byte <= x"FF"; spi_start <= '1';
                        elsif spi_done = '1' then
                            if crc_cnt = 5 then ready <= '1'; state <= ST_IDLE;
                            else crc_cnt <= crc_cnt + 1; end if;
                        end if;

                    when ST_FAIL =>
                        ready <= '0'; err_r <= '1';        -- assert reset to retry

                    when others =>
                        state <= ST_RESET;
                end case;
            end if;
        end if;
    end process;

end rtl;
