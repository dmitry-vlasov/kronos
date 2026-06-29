library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- Tang Nano 9K Board Implementation for Kronos CPU
--
-- Board: Sipeed Tang Nano 9K
-- FPGA: Gowin GW1NR-9 (GW1NR-LV9QN88PC6/I5)
-- Features:
--   - Kronos 32-bit CPU with caches
--   - UART via USB-Serial (115200 baud)
--   - HDMI text terminal output (640x480@60Hz)
--   - External PSRAM for main memory
--   - SPI Flash for program storage

entity TangNano9KBoard is
    port (
        -- 27 MHz crystal oscillator
        clk_27mhz   : in std_logic;

        -- Reset button (active low)
        btn_reset   : in std_logic;

        -- LEDs (6 onboard LEDs)
        led         : out std_logic_vector(5 downto 0);

        -- UART (connected to USB-Serial bridge)
        uart_txd    : out std_logic;
        uart_rxd    : in std_logic;

        -- HDMI output
        tmds_clk_p  : out std_logic;
        tmds_clk_n  : out std_logic;
        tmds_d_p    : out std_logic_vector(2 downto 0);
        tmds_d_n    : out std_logic_vector(2 downto 0);

        -- PSRAM (HyperRAM-like interface)
        -- TODO: Add PSRAM signals when implementing memory controller
        -- psram_clk   : out std_logic;
        -- psram_cs_n  : out std_logic;
        -- psram_dq    : inout std_logic_vector(7 downto 0);

        -- SPI Flash
        -- TODO: Add SPI Flash signals when implementing flash controller
        -- flash_sck   : out std_logic;
        -- flash_cs_n  : out std_logic;
        -- flash_mosi  : out std_logic;
        -- flash_miso  : in std_logic;

        -- Debug/Status
        debug_out   : out std_logic_vector(7 downto 0)
    );
end TangNano9KBoard;

architecture Behaviour of TangNano9KBoard is

    -- Clock signals
    signal clk_cpu      : std_logic;  -- CPU clock (27 MHz or 54 MHz)
    signal clk_pixel    : std_logic;  -- HDMI pixel clock (25 MHz)
    signal clk_5x_pixel : std_logic;  -- HDMI 5x pixel clock (125 MHz)
    signal pll_lock     : std_logic;
    signal sys_reset    : std_logic;
    signal sys_resetn   : std_logic;

    -- Kronos CPU signals
    signal cpu_halt     : std_logic;
    signal cpu_halted   : std_logic;
    signal cpu_idle     : std_logic;
    signal cpu_ireq     : std_logic_vector(3 downto 0);

    -- Wishbone bus signals
    signal wb_adr       : std_logic_vector(18 downto 0);  -- 512KB address space
    signal wb_dat_i     : std_logic_vector(31 downto 0);
    signal wb_dat_o     : std_logic_vector(31 downto 0);
    signal wb_we        : std_logic;
    signal wb_cyc       : std_logic;
    signal wb_stb       : std_logic;
    signal wb_ack       : std_logic;
    signal wb_err       : std_logic;
    signal wb_lock      : std_logic;

    -- Peripheral select signals
    signal stb_mem      : std_logic;
    signal stb_uart     : std_logic;
    signal ack_mem      : std_logic;
    signal ack_uart     : std_logic;

    -- UART signals
    signal uart_dat_o   : std_logic_vector(7 downto 0);
    signal uart_int     : std_logic;

    -- HDMI terminal signals
    signal hdmi_char_valid : std_logic;
    signal hdmi_char_ready : std_logic;
    signal hdmi_char_data  : std_logic_vector(7 downto 0);

    -- Internal memory (for now, until PSRAM is implemented)
    type ram_type is array(0 to 2047) of std_logic_vector(31 downto 0);
    signal internal_ram : ram_type := (others => (others => '0'));
    signal ram_dat_o : std_logic_vector(31 downto 0);

    -- Clock generation components (to be implemented)
    component Gowin_rPLL
        port (
            clkout: out std_logic;
            lock: out std_logic;
            clkin: in std_logic
        );
    end component;

    component Gowin_CLKDIV
        port (
            clkout: out std_logic;
            hclkin: in std_logic;
            resetn: in std_logic
        );
    end component;

begin

    -- TODO: Clock generation - placeholder for now
    -- Will need to generate:
    --   clk_cpu (27 MHz or 54 MHz)
    --   clk_pixel (25 MHz for 640x480@60Hz)
    --   clk_5x_pixel (125 MHz for TMDS serialization)
    clk_cpu <= clk_27mhz;
    clk_pixel <= clk_27mhz;  -- Temporary, will be 25 MHz
    clk_5x_pixel <= clk_27mhz;  -- Temporary, will be 125 MHz
    pll_lock <= '1';  -- Temporary

    -- Reset logic
    sys_reset <= not btn_reset;
    sys_resetn <= btn_reset;

    -- Kronos CPU instance
    cpu : entity work.Kronos
        generic map (
            address_size => 19)  -- 512KB address space
        port map (
            rs_mode  => "00",
            halt     => cpu_halt,
            halted   => cpu_halted,
            idle     => cpu_idle,
            ireq     => cpu_ireq,
            -- Wishbone interface
            clk_i    => clk_cpu,
            rst_i    => sys_reset,
            adr_o    => wb_adr,
            dat_i    => wb_dat_i,
            dat_o    => wb_dat_o,
            we_o     => wb_we,
            stb_o    => wb_stb,
            cyc_o    => wb_cyc,
            ack_i    => wb_ack,
            err_i    => wb_err,
            lock_o   => wb_lock
        );

    -- UART instance (using existing Kronos SerialPort)
    uart : entity work.SerialPort
        generic map (
            clock_sp_rate => real(27000000),  -- 27 MHz clock
            baud_rate => 115200)
        port map (
            rx_int   => uart_int,
            clock_sp => clk_cpu,
            TxD      => uart_txd,
            RxD      => uart_rxd,
            -- Wishbone interface
            clk_i    => clk_cpu,
            rst_i    => sys_reset,
            dat_i    => wb_dat_o(7 downto 0),
            dat_o    => uart_dat_o,
            stb_i    => stb_uart,
            we_i     => wb_we,
            ack_o    => ack_uart
        );

    -- TODO: HDMI terminal integration
    -- Will instantiate SVO HDMI terminal here
    -- For now, tie off outputs
    tmds_clk_p <= '0';
    tmds_clk_n <= '0';
    tmds_d_p <= (others => '0');
    tmds_d_n <= (others => '0');

    -- Interrupt signals
    cpu_ireq <= "000" & uart_int;
    cpu_halt <= '0';  -- No halt for now

    -- Address decoding
    -- Memory map:
    --   0x00000 - 0x7FFFF : Internal RAM (512KB, but we only implement 8KB for now)
    --   0x7FC00 - 0x7FC00 : UART
    stb_mem  <= wb_cyc and wb_stb when wb_adr(18 downto 11) /= "11111111" else '0';
    stb_uart <= wb_cyc and wb_stb when wb_adr(18 downto 0) = "1111111110000000000" else '0';

    -- Wishbone acknowledge
    wb_ack <= ack_mem or ack_uart;
    wb_err <= '0';  -- No errors for now

    -- Data input multiplexing
    wb_dat_i <=
        (31 downto 8 => '0') & uart_dat_o when stb_uart = '1' else
        ram_dat_o;

    -- Simple internal RAM (synchronous, 8KB = 2048 x 32-bit words)
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if stb_mem = '1' then
                if wb_we = '1' then
                    -- Write
                    internal_ram(conv_integer(unsigned(wb_adr(10 downto 0)))) <= wb_dat_o;
                end if;
                -- Read
                ram_dat_o <= internal_ram(conv_integer(unsigned(wb_adr(10 downto 0))));
                ack_mem <= '1';
            else
                ack_mem <= '0';
            end if;
        end if;
    end process;

    -- LED indicators
    led(0) <= cpu_halted;
    led(1) <= cpu_idle;
    led(2) <= wb_stb;
    led(3) <= stb_mem;
    led(4) <= stb_uart;
    led(5) <= pll_lock;

    -- Debug output
    debug_out <= wb_adr(7 downto 0);

end Behaviour;
