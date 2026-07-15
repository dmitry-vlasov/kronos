library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- OneChipBook Kronos, booting from the microSD card into SDRAM (milestone M3a).
--
-- Like OneChipKronosSDRAM, but the boot image comes from the SD card instead of
-- an on-chip M4K ROM: sd_boot_loader reads the 512-word boot sector over SPI and
-- streams it out; a small bridge writes each word into SDRAM over the Wishbone
-- bus; then the CPU is released to warm-restart out of SDRAM. This is the path
-- that will boot the real Excelsior OS (dd the disk image onto the card), with a
-- disk controller added next so the loader can pull the rest off the card.
--
-- SD pins (SPI mode): SCLK=63, MOSI=CMD=64, MISO=DAT0=62, CS=DAT3=65.
-- No-PLL clocking (USE_PLL=false path): SDRAM clock from the oscillator, pin 38.

entity OneChipBookM3 is
    generic (
        RESET_CYCLES : integer := 200000;
        SD_T_INIT    : integer := 5000;
        SD_T_REFI    : integer := 150;
        SD_READ_LAT  : integer := 3;        -- measured on hardware
        SD_CLK_DIV   : integer := 64         -- SPI = clk/(2*DIV); 64 => ~168 kHz @ 21.48 MHz
    );
    port (
        clk      : in    std_logic;
        rst_n    : in    std_logic;
        led      : out   std_logic_vector(8 downto 0);
        -- microSD (SPI)
        sd_sclk  : out   std_logic;
        sd_mosi  : out   std_logic;
        sd_cs    : out   std_logic;
        sd_miso  : in    std_logic;
        -- SDRAM
        sd_a     : out   std_logic_vector(12 downto 0);
        sd_ba    : out   std_logic_vector(1 downto 0);
        sd_dq    : inout std_logic_vector(15 downto 0);
        sd_cke   : out   std_logic;
        sd_cs_n  : out   std_logic;
        sd_ras_n : out   std_logic;
        sd_cas_n : out   std_logic;
        sd_we_n  : out   std_logic;
        sd_dqml  : out   std_logic;
        sd_dqmh  : out   std_logic;
        sd_clk   : out   std_logic
    );
end OneChipBookM3;

architecture Behaviour of OneChipBookM3 is
    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');

    -- CPU / Wishbone
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq   : std_logic_vector(3 downto 0) := (others => '0');
    signal cpu_adr    : std_logic_vector(18 downto 0);
    signal cpu_dat_i, cpu_dat_o : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_cyc, cpu_stb, cpu_ack, cpu_err, cpu_lock : std_logic;
    signal cpu_reset, cpu_console, cpu_stb_sdram : std_logic;

    -- SDRAM controller Wishbone (muxed loader-bridge vs CPU)
    signal sdc_adr    : std_logic_vector(18 downto 0);
    signal sdc_dat_i, sdc_dat_o : std_logic_vector(31 downto 0);
    signal sdc_we, sdc_stb, sdc_cyc, sdc_ack, sdc_ready : std_logic;

    -- SD boot loader + bridge to SDRAM
    signal ldr_reset  : std_logic;
    signal ldr_addr   : std_logic_vector(8 downto 0);
    signal ldr_data   : std_logic_vector(31 downto 0);
    signal ldr_wen, ldr_done, ldr_fail : std_logic;
    signal boot_done  : std_logic := '0';
    signal boot_adr   : std_logic_vector(18 downto 0) := (others => '0');
    signal boot_dat   : std_logic_vector(31 downto 0) := (others => '0');
    signal boot_we, boot_stb, boot_cyc : std_logic := '0';
    -- capture the loader's write stream
    signal ld_addr    : std_logic_vector(8 downto 0) := (others => '0');
    signal ld_data    : std_logic_vector(31 downto 0) := (others => '0');
    signal ld_pending : std_logic := '0';
    type wstate_t is (W_IDLE, W_ACK);
    signal wstate     : wstate_t := W_IDLE;

    signal console_ack  : std_logic := '0';
    signal diag_rd_code, diag_wrote, diag_idle : std_logic := '0';
begin
    sd_clk <= clk;   -- no-PLL: SDRAM clock straight from the oscillator

    process (clk)
    begin
        if rising_edge(clk) then
            prescaler <= prescaler + 1;
            if rst_n = '0' then reset <= '1'; reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then reset <= '0';
            else reset <= '1'; reset_cnt <= reset_cnt + 1; end if;
        end if;
    end process;

    cpu_reset <= reset or not boot_done;

    cpu : entity work.Kronos
        generic map (address_size => 19)
        port map (rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => cpu_ireq, clk_i => clk, rst_i => cpu_reset,
            adr_o => cpu_adr, dat_i => cpu_dat_i, dat_o => cpu_dat_o,
            we_o => cpu_we, stb_o => cpu_stb, cyc_o => cpu_cyc,
            ack_i => cpu_ack, err_i => cpu_err, lock_o => cpu_lock);

    cpu_console   <= '1' when cpu_adr = "1111111000000000000" else '0';
    cpu_stb_sdram <= cpu_cyc and cpu_stb and (not cpu_console);

    -- Wishbone mux: loader-bridge during boot, CPU after
    sdc_adr   <= boot_adr when boot_done = '0' else cpu_adr;
    sdc_dat_i <= boot_dat when boot_done = '0' else cpu_dat_o;
    sdc_we    <= boot_we  when boot_done = '0' else cpu_we;
    sdc_stb   <= boot_stb when boot_done = '0' else cpu_stb_sdram;
    sdc_cyc   <= boot_cyc when boot_done = '0' else cpu_stb_sdram;

    sdc : entity work.sdram_controller
        generic map (ADDR_BITS => 19, T_INIT => SD_T_INIT, T_REFI => SD_T_REFI)
        port map (clk => clk, reset => reset,
            wb_adr => sdc_adr, wb_dat_i => sdc_dat_i, wb_dat_o => sdc_dat_o,
            wb_we => sdc_we, wb_stb => sdc_stb, wb_cyc => sdc_cyc, wb_ack => sdc_ack, ready => sdc_ready,
            read_lat => conv_std_logic_vector(SD_READ_LAT, 4),
            sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
            sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
            sd_dqml => sd_dqml, sd_dqmh => sd_dqmh);

    cpu_ack   <= console_ack when cpu_console = '1' else sdc_ack;
    cpu_dat_i <= X"00000001" when cpu_console = '1' else sdc_dat_o;
    cpu_err   <= '0';

    -- SD boot loader: start once SDRAM is ready (so the bridge can write it)
    ldr_reset <= reset or not sdc_ready;
    loader : entity work.sd_boot_loader
        generic map (NUM_SECTORS => 4, CLK_DIV => SD_CLK_DIV)
        port map (clk => clk, reset => ldr_reset,
            wr_addr => ldr_addr, wr_data => ldr_data, wr_en => ldr_wen,
            done => ldr_done, fail => ldr_fail,
            sd_clk => sd_sclk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    -- bridge: each loader word -> one SDRAM Wishbone write (SD is far slower than
    -- an SDRAM write, so no buffering needed); release the CPU when all flushed.
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                ld_pending <= '0'; wstate <= W_IDLE; boot_done <= '0';
                boot_we <= '0'; boot_stb <= '0'; boot_cyc <= '0';
            else
                if ldr_wen = '1' then
                    ld_addr <= ldr_addr; ld_data <= ldr_data; ld_pending <= '1';
                end if;
                case wstate is
                    when W_IDLE =>
                        if ld_pending = '1' then
                            boot_adr <= "0000000000" & ld_addr;   -- word address 0..511
                            boot_dat <= ld_data;
                            boot_we <= '1'; boot_stb <= '1'; boot_cyc <= '1';
                            wstate <= W_ACK;
                        end if;
                    when W_ACK =>
                        if sdc_ack = '1' then
                            boot_we <= '0'; boot_stb <= '0'; boot_cyc <= '0';
                            ld_pending <= '0'; wstate <= W_IDLE;
                        end if;
                end case;
                -- boot complete: loader done and the last write flushed
                if ldr_done = '1' and ld_pending = '0' and wstate = W_IDLE then
                    boot_done <= '1';
                end if;
            end if;
        end if;
    end process;

    -- console (0x7F000): 1-cycle ack + diagnostics
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                console_ack <= '0'; diag_rd_code <= '0'; diag_wrote <= '0'; diag_idle <= '0';
            else
                if cpu_console = '1' and cpu_cyc = '1' and cpu_stb = '1' and console_ack = '0' then
                    console_ack <= '1'; else console_ack <= '0'; end if;
                if cpu_console = '1' and cpu_stb = '1' and cpu_we = '1' and cpu_dat_o(7 downto 0) = X"23" then
                    diag_wrote <= '1'; end if;
                if boot_done = '1' and sdc_ack = '1' and cpu_we = '0' and sdc_dat_o = X"07F00012" then
                    diag_rd_code <= '1'; end if;
                if cpu_idle = '1' then diag_idle <= '1'; end if;
            end if;
        end if;
    end process;

    led(0) <= prescaler(23);   -- heartbeat
    led(1) <= sdc_ready;       -- SDRAM ready
    led(2) <= ldr_done;        -- SD read complete (512 words off the card)
    led(3) <= boot_done;       -- image in SDRAM, CPU released
    led(4) <= diag_rd_code;    -- CPU fetched code from SDRAM
    led(5) <= diag_wrote;      -- CPU wrote '#'
    led(6) <= diag_idle;       -- CPU halted
    led(7) <= ldr_fail;        -- SD card error
    led(8) <= reset;
end architecture Behaviour;
