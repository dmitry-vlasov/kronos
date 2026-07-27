library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- PHASE 0 FIT PROBE -- THIS IS NOT A WORKING DESIGN AND MUST NEVER BE FLASHED
-- AS ONE. It exists to answer exactly one question: does a serial-console
-- Kronos plus the Gowin PSRAM IP fit in the GW1NR-9C's 8,640 logic units?
-- See doc/DESIGN.md section 4 -- the budget arithmetic says ~102%, which is
-- inside the error bars of comparing Cyclone LCs to Gowin logic units, so it
-- has to be measured rather than argued.
--
-- Every block is instantiated at its real size and wired so nothing can be
-- optimised away, but the interconnect between them is a STUB: a one-cycle
-- acknowledger and some XOR glue, not a memory system. Behaviour is meaningless.
--
-- NOT INCLUDED, and therefore missing from the measured total:
--   * psram_controller.vhdl  -- the CDC + burst buffers (doc/DESIGN.md 2.2),
--     estimated ~250 logic units plus ~512 FF for two 32-byte buffer entries.
--     ADD THAT TO WHATEVER THIS REPORTS before comparing against 8,640.
--   * the rPLL that will generate the 166 MHz memory clock. A PLL is a hard
--     block, so it costs no logic; here memory_clk is just the 27 MHz input and
--     pll_lock is tied high. Area-neutral, functionally nonsense.
-- ============================================================================

entity phase0_fit is
    port (
        clk_27mhz : in  std_logic;
        btn_reset : in  std_logic;                      -- active low
        uart_rxd  : in  std_logic;
        sd_miso   : in  std_logic;

        led       : out std_logic_vector(5 downto 0);
        uart_txd  : out std_logic;
        sd_clk    : out std_logic;
        sd_cs     : out std_logic;
        sd_mosi   : out std_logic;

        -- Embedded PSRAM. DISABLE_IO=true in the generated IP, so the pad
        -- buffers belong to the top level and these ports must exist here.
        O_psram_ck      : out   std_logic_vector(1 downto 0);
        O_psram_ck_n    : out   std_logic_vector(1 downto 0);
        O_psram_cs_n    : out   std_logic_vector(1 downto 0);
        O_psram_reset_n : out   std_logic_vector(1 downto 0);
        IO_psram_dq     : inout std_logic_vector(15 downto 0);
        IO_psram_rwds   : inout std_logic_vector(1 downto 0)
    );
end phase0_fit;

architecture probe of phase0_fit is

    -- The generated Gowin IP is Verilog; this is the mixed-language binding.
    -- Port names and widths are copied from the generated instantiation
    -- template src/psram_ip/.../psram_memory_interface_hs_2ch_tmp.v.
    component PSRAM_Memory_Interface_HS_2CH_Top
        port (
            clk             : in  std_logic;
            rst_n           : in  std_logic;
            memory_clk      : in  std_logic;
            pll_lock        : in  std_logic;
            O_psram_ck      : out std_logic_vector(1 downto 0);
            O_psram_ck_n    : out std_logic_vector(1 downto 0);
            IO_psram_rwds   : inout std_logic_vector(1 downto 0);
            O_psram_reset_n : out std_logic_vector(1 downto 0);
            IO_psram_dq     : inout std_logic_vector(15 downto 0);
            O_psram_cs_n    : out std_logic_vector(1 downto 0);
            init_calib0     : out std_logic;
            init_calib1     : out std_logic;
            clk_out         : out std_logic;
            cmd0            : in  std_logic;
            cmd1            : in  std_logic;
            cmd_en0         : in  std_logic;
            cmd_en1         : in  std_logic;
            addr0           : in  std_logic_vector(20 downto 0);
            addr1           : in  std_logic_vector(20 downto 0);
            wr_data0        : in  std_logic_vector(31 downto 0);
            wr_data1        : in  std_logic_vector(31 downto 0);
            rd_data0        : out std_logic_vector(31 downto 0);
            rd_data1        : out std_logic_vector(31 downto 0);
            rd_data_valid0  : out std_logic;
            rd_data_valid1  : out std_logic;
            data_mask0      : in  std_logic_vector(3 downto 0);
            data_mask1      : in  std_logic_vector(3 downto 0)
        );
    end component;

    constant ADDR_BITS : integer := 21;          -- 8 MB word address (doc/DESIGN.md 3)
    constant CLK_HZ    : integer := 27000000;

    signal clk, reset  : std_logic;

    -- CPU bus
    signal cpu_adr     : std_logic_vector(ADDR_BITS-1 downto 0);
    signal cpu_dat_i   : std_logic_vector(31 downto 0);
    signal cpu_dat_o   : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_stb, cpu_cyc, cpu_ack, cpu_lock : std_logic;
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq    : std_logic_vector(3 downto 0);

    -- PSRAM user side
    signal ps_cmd0, ps_cmd1, ps_cmd_en0, ps_cmd_en1 : std_logic;
    signal ps_addr0, ps_addr1     : std_logic_vector(20 downto 0);
    signal ps_wr0, ps_wr1         : std_logic_vector(31 downto 0);
    signal ps_rd0, ps_rd1         : std_logic_vector(31 downto 0);
    signal ps_valid0, ps_valid1   : std_logic;
    signal ps_calib0, ps_calib1   : std_logic;
    signal ps_clk_out             : std_logic;

    -- SD disk controller
    signal dma_adr   : std_logic_vector(22 downto 0);
    signal dma_dat   : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, dma_ack : std_logic;
    signal boot_done, boot_fail, disk_busy : std_logic;
    signal disk_dat_o : std_logic_vector(31 downto 0);

    -- DL11 console
    signal dl11_dat_o  : std_logic_vector(31 downto 0);
    signal dl11_rx_irq, dl11_tx_irq, dl11_tx_idle, dl11_tx_inj_ack : std_logic;
    signal dl11_tx_byte : std_logic_vector(7 downto 0);
    signal dl11_tx_stb, dl11_rx_ien, dl11_rbuf_rd : std_logic;

    -- perf_report
    signal perf_byte : std_logic_vector(7 downto 0);
    signal perf_stb  : std_logic;

    -- stub interconnect
    signal ack_d   : std_logic := '0';
    signal ticker  : unsigned(23 downto 0) := (others => '0');
    signal stir    : std_logic_vector(31 downto 0) := (others => '0');

begin

    clk   <= clk_27mhz;
    reset <= not btn_reset;

    -- ---------------------------------------------------------------- CPU
    cpu : entity work.Kronos
        generic map (address_size => ADDR_BITS)
        port map (
            rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => cpu_ireq, clk_i => clk, rst_i => reset,
            adr_o => cpu_adr, dat_i => cpu_dat_i, dat_o => cpu_dat_o,
            we_o => cpu_we, stb_o => cpu_stb, cyc_o => cpu_cyc,
            ack_i => cpu_ack, err_i => '0', lock_o => cpu_lock);

    cpu_ireq(0) <= dl11_rx_irq;
    cpu_ireq(1) <= ticker(19);
    cpu_ireq(2) <= '0';
    cpu_ireq(3) <= '0';

    -- ------------------------------------------------- STUB interconnect
    -- One-cycle acknowledge, and read data stirred from live sources so the CPU
    -- cannot be constant-folded away. This is emphatically not a memory system.
    process (clk)
    begin
        if rising_edge(clk) then
            ack_d  <= cpu_stb and cpu_cyc and not ack_d;
            ticker <= ticker + 1;
            stir   <= ps_rd0 xor ps_rd1 xor disk_dat_o xor dl11_dat_o;
        end if;
    end process;

    cpu_ack   <= ack_d;
    cpu_dat_i <= stir;

    -- ------------------------------------------------------------- PSRAM
    -- Channel 0 driven from the CPU, channel 1 from the disk DMA, so both
    -- halves of the 2CH core are exercised and neither is trimmed.
    ps_cmd_en0 <= cpu_stb and cpu_cyc;
    ps_cmd0    <= cpu_we;
    ps_addr0   <= cpu_adr(20 downto 0);
    ps_wr0     <= cpu_dat_o;

    ps_cmd_en1 <= dma_stb;
    ps_cmd1    <= dma_we;
    ps_addr1   <= dma_adr(20 downto 0);
    ps_wr1     <= dma_dat;

    psram : PSRAM_Memory_Interface_HS_2CH_Top
        port map (
            clk => clk, rst_n => btn_reset,
            memory_clk => clk, pll_lock => '1',      -- see banner: PLL comes later
            O_psram_ck => O_psram_ck, O_psram_ck_n => O_psram_ck_n,
            IO_psram_rwds => IO_psram_rwds, O_psram_reset_n => O_psram_reset_n,
            IO_psram_dq => IO_psram_dq, O_psram_cs_n => O_psram_cs_n,
            init_calib0 => ps_calib0, init_calib1 => ps_calib1,
            clk_out => ps_clk_out,
            cmd0 => ps_cmd0, cmd1 => ps_cmd1,
            cmd_en0 => ps_cmd_en0, cmd_en1 => ps_cmd_en1,
            addr0 => ps_addr0, addr1 => ps_addr1,
            wr_data0 => ps_wr0, wr_data1 => ps_wr1,
            rd_data0 => ps_rd0, rd_data1 => ps_rd1,
            rd_data_valid0 => ps_valid0, rd_data_valid1 => ps_valid1,
            data_mask0 => "0000", data_mask1 => "0000");

    -- --------------------------------------------------------------- disk
    disk : entity work.sd_disk_controller
        generic map (CLK_DIV => 64, BOOT_SECTORS => 4, CLK_HZ => CLK_HZ)
        port map (
            clk => clk, reset => reset,
            reg_adr => cpu_adr(2 downto 0), reg_dat_i => cpu_dat_o,
            reg_dat_o => disk_dat_o, reg_stb => cpu_stb, reg_we => cpu_we,
            dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
            dma_we => dma_we, dma_ack => dma_ack,
            boot_done => boot_done, boot_fail => boot_fail, busy_o => disk_busy,
            sd_clk => sd_clk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    dma_ack <= dma_stb;                      -- stub

    -- ------------------------------------------------------------ console
    console : entity work.dl11_console
        generic map (BAUD_DIV => CLK_HZ / 57600)     -- 469 at 27 MHz
        port map (
            clk => clk, reset => reset,
            reg_adr => cpu_adr(1 downto 0), reg_dat_i => cpu_dat_o,
            reg_dat_o => dl11_dat_o, reg_stb => cpu_stb, reg_we => cpu_we,
            rx_irq => dl11_rx_irq, tx_irq => dl11_tx_irq,
            uart_txd => uart_txd, uart_rxd => uart_rxd,
            tx_inj => perf_byte, tx_inj_stb => perf_stb,
            tx_idle => dl11_tx_idle, tx_inj_ack => dl11_tx_inj_ack,
            tx_byte => dl11_tx_byte, tx_strobe => dl11_tx_stb,
            dbg_rx_ien => dl11_rx_ien, dbg_rbuf_rd => dl11_rbuf_rd);

    perf : entity work.perf_report
        generic map (PERIOD => CLK_HZ * 2)
        port map (
            clk => clk, reset => reset, enable => '1',
            samerow => stir(7 downto 0), avgcyc => stir(15 downto 8),
            txnrate => stir(23 downto 16),
            tx_ready => dl11_tx_idle, tx_ack => dl11_tx_inj_ack,
            cpu_busy => dl11_tx_stb,
            tx_byte => perf_byte, tx_stb => perf_stb);

    -- ---------------------------------------------------------------- pins
    -- Collapse every leaf output into 6 LEDs so nothing is swept, without
    -- spending 100 pins on it -- the last port drove 86 unplaced debug pins and
    -- it cost a whole debugging cycle.
    led(0) <= cpu_halted xor cpu_idle xor cpu_lock xor cpu_we;
    led(1) <= ps_calib0 xor ps_calib1 xor ps_valid0 xor ps_valid1 xor ps_clk_out;
    led(2) <= boot_done xor boot_fail xor disk_busy;
    led(3) <= dl11_tx_irq xor dl11_rx_ien xor dl11_rbuf_rd xor dl11_tx_byte(0);
    led(4) <= stir(0) xor stir(31) xor cpu_adr(0) xor cpu_adr(ADDR_BITS-1);
    led(5) <= dma_adr(22) xor dma_adr(0) xor ticker(23);

end architecture probe;
