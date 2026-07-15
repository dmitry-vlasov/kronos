library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use work.BootImage.all;

-- OneChipBook Kronos with 32 MB SDRAM as main memory (milestone M2).
--
-- The internal M4K bring-up RAM is replaced by the external SDRAM (via
-- sdram_controller) as the CPU's main memory, clearing the RAM wall that
-- capped the Tang Nano. SDRAM can't be initialised at configuration time, so a
-- small boot-copy FSM copies the stub image from an M4K ROM (BootImage) into
-- SDRAM at power-up, then releases the CPU to warm-restart out of SDRAM.
--
-- Clocking: pin 28 (21.48 MHz) -> altpll -> CPU/controller clock (c0) + the
-- SDRAM clock on pin 38 (c1, phase-shifted). GHDL can't elaborate the PLL, so
-- USE_PLL=false (simulation) clocks everything from `clk` directly.

entity OneChipKronosSDRAM is
    generic (
        -- USE_PLL=false: clock the CPU/controller straight from the 21.48 MHz
        -- oscillator and drive the SDRAM clock (pin 38) from logic -- no PLL
        -- needed for a first bring-up. Set true (+ a MegaWizard `sdram_pll`) for
        -- the robust, phase-tuned version.
        USE_PLL      : boolean := false;
        RESET_CYCLES : integer := 200000;   -- power-on delay (~9 ms); sim shrinks
        SD_T_INIT    : integer := 5000;     -- SDRAM power-up NOPs (~230 us > 100 us)
        SD_T_REFI    : integer := 150;      -- refresh every ~7 us
        SD_READ_LAT  : integer := 3         -- read-capture latency: 3 measured on hardware
                                            -- (self-test lit LED3); sim uses 4 explicitly
    );
    port (
        clk      : in    std_logic;                       -- board osc, pin 28 (21.48 MHz)
        rst_n    : in    std_logic;                       -- board reset, active-low (pin 153)
        led      : out   std_logic_vector(8 downto 0);    -- 9 status LEDs
        -- SDRAM device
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
        sd_clk   : out   std_logic                        -- pin 38 (PLL c1)
    );
end OneChipKronosSDRAM;

architecture Behaviour of OneChipKronosSDRAM is

    -- MegaWizard-generated PLL wrapper (inclk0=21.48 MHz -> c0 sys, c1 sdram).
    -- Generate with the Quartus MegaWizard (altpll) for synthesis; unused in sim.
    component sdram_pll
        port (inclk0 : in std_logic; c0 : out std_logic; c1 : out std_logic; locked : out std_logic);
    end component;

    signal clk_sys, sd_clk_int, pll_locked : std_logic;

    signal reset      : std_logic := '1';
    signal reset_cnt  : integer range 0 to RESET_CYCLES := 0;
    signal cpu_reset  : std_logic;
    signal prescaler  : std_logic_vector(23 downto 0) := (others => '0');

    -- Kronos / Wishbone
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq   : std_logic_vector(3 downto 0) := (others => '0');
    signal cpu_adr    : std_logic_vector(18 downto 0);
    signal cpu_dat_i, cpu_dat_o : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_cyc, cpu_stb, cpu_ack, cpu_err, cpu_lock : std_logic;
    signal cpu_console, cpu_stb_sdram : std_logic;

    -- SDRAM controller Wishbone (muxed boot-copy vs CPU)
    signal sdc_adr    : std_logic_vector(18 downto 0);
    signal sdc_dat_i, sdc_dat_o : std_logic_vector(31 downto 0);
    signal sdc_we, sdc_stb, sdc_cyc, sdc_ack, sdc_ready : std_logic;

    -- boot-copy FSM
    type bstate_t is (B_WAIT, B_REQ, B_ACKW, B_DONE);
    signal bstate    : bstate_t := B_WAIT;
    signal bcnt      : integer range 0 to BOOT_WORDS := 0;
    signal boot_done : std_logic := '0';
    signal boot_dat  : std_logic_vector(31 downto 0) := (others => '0');
    signal boot_we, boot_stb, boot_cyc : std_logic := '0';
    signal boot_ram  : boot_ram_type := init_boot_ram;

    -- console (0x7F000) + diagnostics
    signal console_ack  : std_logic := '0';
    signal diag_rd_code : std_logic := '0';
    signal diag_wrote   : std_logic := '0';
    signal diag_idle    : std_logic := '0';

begin
    -- ---- clocking ----
    gen_pll : if USE_PLL generate
        pll : sdram_pll port map (inclk0 => clk, c0 => clk_sys, c1 => sd_clk_int, locked => pll_locked);
    end generate;
    gen_nopll : if not USE_PLL generate
        clk_sys <= clk; sd_clk_int <= clk; pll_locked <= '1';
    end generate;
    sd_clk <= sd_clk_int;

    -- ---- reset: PLL lock + power-on delay, restarted while rst_n held ----
    process (clk_sys)
    begin
        if rising_edge(clk_sys) then
            prescaler <= prescaler + 1;
            if rst_n = '0' or pll_locked = '0' then
                reset <= '1'; reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then
                reset <= '0';
            else
                reset <= '1'; reset_cnt <= reset_cnt + 1;
            end if;
        end if;
    end process;

    cpu_reset <= reset or not boot_done;

    -- ---- CPU ----
    cpu : entity work.Kronos
        generic map (address_size => 19)
        port map (
            rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => cpu_ireq, clk_i => clk_sys, rst_i => cpu_reset,
            adr_o => cpu_adr, dat_i => cpu_dat_i, dat_o => cpu_dat_o,
            we_o => cpu_we, stb_o => cpu_stb, cyc_o => cpu_cyc,
            ack_i => cpu_ack, err_i => cpu_err, lock_o => cpu_lock);

    -- ---- address decode: console at 0x7F000, everything else is SDRAM ----
    cpu_console   <= '1' when cpu_adr = "1111111000000000000" else '0';
    cpu_stb_sdram <= cpu_cyc and cpu_stb and (not cpu_console);

    -- ---- Wishbone mux into the SDRAM controller ----
    sdc_adr   <= conv_std_logic_vector(bcnt, 19) when boot_done = '0' else cpu_adr;
    sdc_dat_i <= boot_dat when boot_done = '0' else cpu_dat_o;
    sdc_we    <= boot_we  when boot_done = '0' else cpu_we;
    sdc_stb   <= boot_stb when boot_done = '0' else cpu_stb_sdram;
    sdc_cyc   <= boot_cyc when boot_done = '0' else cpu_stb_sdram;

    sdc : entity work.sdram_controller
        generic map (ADDR_BITS => 19, T_INIT => SD_T_INIT, T_REFI => SD_T_REFI)
        port map (
            clk => clk_sys, reset => reset,
            wb_adr => sdc_adr, wb_dat_i => sdc_dat_i, wb_dat_o => sdc_dat_o,
            wb_we => sdc_we, wb_stb => sdc_stb, wb_cyc => sdc_cyc, wb_ack => sdc_ack, ready => sdc_ready,
            read_lat => conv_std_logic_vector(SD_READ_LAT, 4),
            sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
            sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
            sd_dqml => sd_dqml, sd_dqmh => sd_dqmh);

    -- ---- CPU bus feedback ----
    cpu_ack   <= console_ack when cpu_console = '1' else sdc_ack;
    cpu_dat_i <= X"00000001" when cpu_console = '1' else sdc_dat_o;
    cpu_err   <= '0';

    -- ---- boot-copy: BootImage M4K ROM -> SDRAM, then release the CPU ----
    process (clk_sys)
    begin
        if rising_edge(clk_sys) then
            if reset = '1' then
                bstate <= B_WAIT; bcnt <= 0; boot_done <= '0';
                boot_we <= '0'; boot_stb <= '0'; boot_cyc <= '0';
            else
                case bstate is
                    when B_WAIT =>
                        if sdc_ready = '1' then bcnt <= 0; bstate <= B_REQ; end if;
                    when B_REQ =>
                        boot_dat <= boot_ram(bcnt);
                        boot_we <= '1'; boot_stb <= '1'; boot_cyc <= '1';
                        bstate <= B_ACKW;
                    when B_ACKW =>
                        if sdc_ack = '1' then
                            boot_we <= '0'; boot_stb <= '0'; boot_cyc <= '0';
                            if bcnt = BOOT_WORDS-1 then bstate <= B_DONE;
                            else bcnt <= bcnt + 1; bstate <= B_REQ; end if;
                        end if;
                    when B_DONE =>
                        boot_done <= '1';
                end case;
            end if;
        end if;
    end process;

    -- ---- console (0x7F000): 1-cycle ack; capture diagnostics ----
    process (clk_sys)
    begin
        if rising_edge(clk_sys) then
            if reset = '1' then
                console_ack <= '0'; diag_rd_code <= '0'; diag_wrote <= '0'; diag_idle <= '0';
            else
                if cpu_console = '1' and cpu_cyc = '1' and cpu_stb = '1' and console_ack = '0' then
                    console_ack <= '1';
                else
                    console_ack <= '0';
                end if;
                -- CPU wrote '#' to the console => ran the booter
                if cpu_console = '1' and cpu_stb = '1' and cpu_we = '1' and cpu_dat_o(7 downto 0) = X"23" then
                    diag_wrote <= '1';
                end if;
                -- CPU read the boot code word from SDRAM
                if boot_done = '1' and sdc_ack = '1' and cpu_we = '0' and sdc_dat_o = X"07F00012" then
                    diag_rd_code <= '1';
                end if;
                if cpu_idle = '1' then diag_idle <= '1'; end if;
            end if;
        end if;
    end process;

    -- ---- 9 status LEDs (active-high) ----
    led(0) <= prescaler(23);       -- heartbeat
    led(1) <= sdc_ready;           -- SDRAM initialised
    led(2) <= boot_done;           -- boot image copied to SDRAM, CPU released
    led(3) <= diag_rd_code;        -- CPU fetched boot code from SDRAM
    led(4) <= diag_wrote;          -- CPU ran the booter (wrote '#')
    led(5) <= diag_idle;           -- CPU halted (booter completed)
    led(6) <= cpu_halted;
    led(7) <= reset;
    led(8) <= '0';

end architecture Behaviour;
