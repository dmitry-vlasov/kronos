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
--   - LCD text terminal (240x135 ST7789, 30x16 chars)
--   - HDMI text terminal output (640x480@60Hz) - TODO
--   - External PSRAM for main memory - TODO
--   - SD card for disk images - TODO

entity TangNano9KBoard is
    port (
        -- 27 MHz crystal oscillator
        clk_27mhz   : in std_logic;

        -- Reset button (active low) - REMOVED: Pin 3 has no physical button
        -- btn_reset   : in std_logic;

        -- LEDs (6 onboard LEDs)
        led         : out std_logic_vector(5 downto 0);

        -- UART (connected to USB-Serial bridge)
        uart_txd    : out std_logic;
        uart_rxd    : in std_logic;

        -- LCD SPI interface (240x135 ST7789 display)
        lcd_resetn  : out std_logic;
        lcd_clk     : out std_logic;
        lcd_cs      : out std_logic;
        lcd_rs      : out std_logic;  -- Register select (0=cmd, 1=data)
        lcd_data    : out std_logic;  -- SPI data

        -- HDMI output - REMOVED to avoid Bank 2 voltage conflict with LCD
        -- HDMI requires 3.3V differential on Bank 2, LCD requires 1.8V
        -- tmds_clk_p  : out std_logic;
        -- tmds_clk_n  : out std_logic;
        -- tmds_d_p    : out std_logic_vector(2 downto 0);
        -- tmds_d_n    : out std_logic_vector(2 downto 0);

        -- PSRAM (HyperRAM-like interface)
        -- TODO: Add PSRAM signals when implementing memory controller
        -- psram_clk   : out std_logic;
        -- psram_cs_n  : out std_logic;
        -- psram_dq    : inout std_logic_vector(7 downto 0);

        -- SPI Flash removed - pins 59-62 are dedicated MSPI for configuration

        -- microSD / TF card (SPI mode) - boot sector is loaded from here
        --   SCLK=36, MOSI=37, CS=38, MISO=39 (LVCMOS33)
        sd_clk      : out std_logic;
        sd_mosi     : out std_logic;
        sd_cs       : out std_logic;
        sd_miso     : in  std_logic;

        -- Debug/Status - REMOVED to avoid Bank 2 voltage conflict with LCD
        -- debug_out   : out std_logic_vector(7 downto 0)

        -- Dummy port to keep entity valid (VHDL requires at least one port after last comma)
        dummy       : out std_logic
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
    signal reset_timer  : std_logic_vector(19 downto 0) := (others => '0');
    signal debug_reset_count : std_logic_vector(19 downto 0) := (others => '0');  -- Debug signal
    signal reset_counter : std_logic_vector(19 downto 0) := (others => '0');  -- Binary counter
    signal reset_released : std_logic := '0';  -- Latch signal for reset release

    -- Boot state machine: loads the boot sector into BRAM on startup, then
    -- releases the CPU. Boot source is SD-first with a BootROM fallback:
    --   BS_SD     : load 512 words from the microSD card (sd_boot_loader)
    --   BS_SD_RB  : read-back self-test of the SD-loaded image (verify mem[6])
    --   BS_ROM    : fall back to copying the on-chip BootROM pROM (no/bad card)
    --   BS_ROM_RB : read-back self-test of the ROM-copied image
    --   BS_RUN    : boot complete, normal CPU operation
    -- (Gowin synthesizer doesn't preserve VHDL signal initialization for inferred
    -- BSRAM, so the image must be written in at runtime regardless of source.)
    type boot_st_t is (BS_SD, BS_SD_RB, BS_ROM, BS_ROM_RB, BS_RUN);
    signal boot_st      : boot_st_t := BS_SD;
    signal boot_done    : std_logic := '0';   -- '1' only in BS_RUN (releases CPU)
    signal boot_count   : std_logic_vector(9 downto 0) := (others => '0');  -- 0-512
    signal boot_writing : std_logic := '0';
    signal boot_wr_addr : std_logic_vector(11 downto 0) := (others => '0');
    signal boot_rom_data : std_logic_vector(31 downto 0);
    signal boot_data_hold : std_logic_vector(31 downto 0) := (others => '0');
    signal boot_settle    : integer range 0 to 7 := 0;
    constant SETTLE_CYCLES : integer := 3;  -- >= Gowin pROM read latency (2); copy waits this many cycles per word
    -- Read-back self-test counter (drives the RAM read address to word 6 and
    -- checks the read port returns 0x07F00012). Isolates "BSRAM read port works"
    -- from "CPU/cache reads correctly". Shared by BS_SD_RB and BS_ROM_RB.
    signal rb_cnt   : integer range 0 to 15 := 0;
    signal cpu_reset : std_logic;

    -- SD boot loader interface (reads boot sector from the microSD card)
    signal loader_wr_addr : std_logic_vector(8 downto 0);
    signal loader_wr_data : std_logic_vector(31 downto 0);
    signal loader_wr_en   : std_logic;
    signal loader_done    : std_logic;
    signal loader_fail    : std_logic;
    signal loader_reset   : std_logic;

    -- Unified RAM write port (muxed between boot copy and CPU write)
    signal ram_wr_en   : std_logic;
    signal ram_wr_addr : std_logic_vector(11 downto 0);
    signal ram_wr_data : std_logic_vector(31 downto 0);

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
    signal stb_mem_d1   : std_logic := '0';  -- delays ack_mem to match BSRAM read latency
    signal stb_uart     : std_logic;
    signal stb_lcd_text : std_logic;
    signal stb_disk     : std_logic;
    signal ack_mem      : std_logic;
    signal ack_uart     : std_logic;
    signal ack_lcd_text : std_logic;
    signal ack_disk     : std_logic;

    -- UART signals
    signal uart_dat_o   : std_logic_vector(7 downto 0);
    signal uart_int     : std_logic;
    signal uart_txd_int : std_logic;  -- Internal TXD signal for monitoring

    -- LED counter (OLD: increments when CPU accesses LCD - now replaced with CPU-controlled register)
    signal led_counter_reg : std_logic_vector(5 downto 0) := "000000";
    signal led_prescaler   : std_logic_vector(19 downto 0) := (others => '0');

    -- CPU-controlled LED register at 0x7FE00
    signal cpu_led_reg     : std_logic_vector(5 downto 0) := "000000";
    signal stb_led_output  : std_logic;

    -- Bus activity indicators (for debugging)
    signal disk_accessed    : std_logic := '0';
    signal peripheral_io    : std_logic := '0';
    signal memory_accessed  : std_logic := '0';
    signal bus_activity     : std_logic := '0';  -- ANY wishbone transaction
    signal uart_accessed    : std_logic := '0';  -- UART writes detected
    signal lcd_accessed     : std_logic := '0';  -- LCD writes detected
    signal uart_wr_counter  : std_logic_vector(19 downto 0) := (others => '0');  -- Counter for UART activity

    -- Diagnostic latches (sticky high) to localise the hardware bring-up failure.
    -- Surfaced on the LEDs in place of the old activity indicators.
    signal diag_copy_ok    : std_logic := '0';  -- boot copy wrote mem[6] = 0x07F00012 (WRITE path)
    signal diag_read_ok    : std_logic := '0';  -- CPU read back mem[6] = 0x07F00012 (READ path)
    signal diag_wrote_hash : std_logic := '0';  -- CPU wrote '#' to console (reached OUR boot code)
    signal diag_wrote_tee  : std_logic := '0';  -- CPU wrote 'T' to console (running Excelsior diagnostic)
    signal diag_cpu_idle   : std_logic := '0';  -- CPU reached IDLE (boot completed/halted)
    -- Read-chain trace (post-boot): which distinctive RAM words appeared on the
    -- read bus -> how far the warm-restart descriptor walk got before diverging.
    signal diag_rd_p    : std_logic := '0';  -- ram_dat_o=0x90       => CPU read mem[0]/[1] (P)
    signal diag_rd_g    : std_logic := '0';  -- ram_dat_o=0x000001B1 => CPU read mem[144] (G=433)
    signal diag_rd_code : std_logic := '0';  -- ram_dat_o=0x07F00012 => CPU fetched mem[6] (our code)

    -- UART test pattern generator signals
    signal test_uart_dat : std_logic_vector(7 downto 0);
    signal test_uart_stb : std_logic;
    signal test_uart_we  : std_logic;
    signal test_uart_ack : std_logic;

    -- Multiplexed UART signals (test pattern OR CPU)
    signal uart_dat_mux  : std_logic_vector(7 downto 0);
    signal uart_stb_mux  : std_logic;
    signal uart_we_mux   : std_logic;
    signal uart_ack_mux  : std_logic;

    constant ENABLE_UART_TEST : boolean := false;  -- Set to false to disable test pattern (DISABLED FOR SIMPLE TEST)

    -- Simple test counter for debugging
    signal test_counter : integer range 0 to 27000000 := 0;
    signal test_send_pulse : std_logic := '0';
    signal pulse_stretch_counter : integer range 0 to 1000 := 0;

    -- Direct LCD write test signals
    signal lcd_test_data : std_logic_vector(7 downto 0) := X"00";
    signal lcd_test_wr   : std_logic := '0';
    signal lcd_test_addr : std_logic_vector(9 downto 0) := (others => '0');

    -- HDMI terminal signals
    signal hdmi_char_valid : std_logic;
    signal hdmi_char_ready : std_logic;
    signal hdmi_char_data  : std_logic_vector(7 downto 0);

    -- LCD text buffer interface
    signal lcd_text_data   : std_logic_vector(7 downto 0);
    signal lcd_text_wr     : std_logic;
    signal lcd_text_addr   : std_logic_vector(9 downto 0);

    -- LCD text buffer signals for CPU, UART-to-LCD bridge, and scroller multiplexing
    signal lcd_cpu_data    : std_logic_vector(7 downto 0);
    signal lcd_cpu_wr      : std_logic;
    signal lcd_cpu_addr    : std_logic_vector(9 downto 0);

    -- Console cursor position for 0x7F000 writes
    signal console_cursor_x : integer range 0 to 29 := 0;
    signal console_cursor_y : integer range 0 to 15 := 0;
    signal lcd_buf_dat_o   : std_logic_vector(31 downto 0);

    -- LCD initialization state machine signals
    signal lcd_init_done   : std_logic := '0';
    signal lcd_init_addr   : integer range 0 to 511 := 0;
    signal lcd_init_data   : std_logic_vector(7 downto 0);
    signal lcd_init_wr     : std_logic := '0';

    -- (byte-addressing signals removed: bus uses word addresses)

    -- SPI Flash controller signals
    signal flash_cmd_read   : std_logic;
    signal flash_cmd_addr   : std_logic_vector(23 downto 0);
    signal flash_cmd_ready  : std_logic;
    signal flash_data_out   : std_logic_vector(7 downto 0);
    signal flash_data_valid : std_logic;
    signal disk_dat_o       : std_logic_vector(31 downto 0);

    -- Internal memory (for now, until PSRAM is implemented)
    type ram_type is array(0 to 4095) of std_logic_vector(31 downto 0);  -- 16KB main RAM

    -- LCD text buffer RAM (480 bytes for 30 columns x 16 rows)
    type lcd_ram_type is array(0 to 511) of std_logic_vector(7 downto 0);

    -- Initialize LCD text buffer - blank (all spaces)
    -- UART output will write to this buffer via UARTtoLCD
    function init_lcd_buffer return lcd_ram_type is
        variable temp : lcd_ram_type := (others => X"20");  -- Fill with spaces
    begin
        -- Blank screen - bootloader will write output here
        return temp;
    end function;

    -- LCD text RAM - let synthesizer choose implementation (distributed RAM or block RAM)
    signal lcd_text_ram : lcd_ram_type := init_lcd_buffer;

    -- Kronos LCD Text Scrolling Program
    -- This program scrolls text on the LCD display vertically (upward)
    --
    -- Memory map:
    --   0x7F000 - 0x7F3FF : LCD text buffer (30 columns x 16 rows) - MOVED
    --   0x7FC00 - 0x7FFFF : UART
    --
    -- Layout: 30 columns × 16 rows = 480 bytes
    -- Row 0: bytes 0-29, Row 1: bytes 30-59, ..., Row 15: bytes 450-479
    --
    -- Scrolling algorithm (vertical upward):
    -- 1. For row y from 0 to 14:
    --    - For col x from 0 to 29:
    --      - Copy byte[row(y+1) + x] to byte[row(y) + x]
    -- 2. Clear row 15 (fill with spaces)
    -- 3. Delay
    -- 4. Repeat
    --
    function init_boot_ram return ram_type is
        variable temp : ram_type := (others => (others => '0'));
    begin
        -- Boot ROM initialization (8KB BRAM, rs_mode="01" warm restart)
        -- Boot sector from xd0.dsk with PUSH32 bootloader code at words 6-102
        -- Process descriptor at word 144: G=433, F=mem[433]=6 -> code at word 6
        -- Word 316: Changed from 0x00010000 (64KB) to 0x00002000 (8KB)
        temp(0) := X"00000090";
        temp(1) := X"00000090";
        temp(2) := X"00304458";
        temp(3) := X"05010050";
        temp(4) := X"000A0A02";
        temp(5) := X"09D39F48";

        -- === MINIMAL BOOTLOADER CODE (words 6-102) ===
        -- PUSH32-based: each char = 2 words
        -- Word N:   0x07F00012 = PUSH32 0x7F000 (console word address)
        -- Word N+1: 0x70XX1000 = PUSH8(char) + STORE
        -- Message: "#booter: too small memory\r\nfailed to mount XD0\r\n"
        temp(6) := X"07F00012";  -- PUSH32 0x7F000
        temp(7) := X"70231000";  -- '#' (0x23) + STORE
        temp(8) := X"07F00012";
        temp(9) := X"70621000";  -- 'b'
        temp(10) := X"07F00012";
        temp(11) := X"706F1000";  -- 'o'
        temp(12) := X"07F00012";
        temp(13) := X"706F1000";  -- 'o'
        temp(14) := X"07F00012";
        temp(15) := X"70741000";  -- 't'
        temp(16) := X"07F00012";
        temp(17) := X"70651000";  -- 'e'
        temp(18) := X"07F00012";
        temp(19) := X"70721000";  -- 'r'
        temp(20) := X"07F00012";
        temp(21) := X"703A1000";  -- ':'
        temp(22) := X"07F00012";
        temp(23) := X"70201000";  -- ' '
        temp(24) := X"07F00012";
        temp(25) := X"70741000";  -- 't'
        temp(26) := X"07F00012";
        temp(27) := X"706F1000";  -- 'o'
        temp(28) := X"07F00012";
        temp(29) := X"706F1000";  -- 'o'
        temp(30) := X"07F00012";
        temp(31) := X"70201000";  -- ' '
        temp(32) := X"07F00012";
        temp(33) := X"70731000";  -- 's'
        temp(34) := X"07F00012";
        temp(35) := X"706D1000";  -- 'm'
        temp(36) := X"07F00012";
        temp(37) := X"70611000";  -- 'a'
        temp(38) := X"07F00012";
        temp(39) := X"706C1000";  -- 'l'
        temp(40) := X"07F00012";
        temp(41) := X"706C1000";  -- 'l'
        temp(42) := X"07F00012";
        temp(43) := X"70201000";  -- ' '
        temp(44) := X"07F00012";
        temp(45) := X"706D1000";  -- 'm'
        temp(46) := X"07F00012";
        temp(47) := X"70651000";  -- 'e'
        temp(48) := X"07F00012";
        temp(49) := X"706D1000";  -- 'm'
        temp(50) := X"07F00012";
        temp(51) := X"706F1000";  -- 'o'
        temp(52) := X"07F00012";
        temp(53) := X"70721000";  -- 'r'
        temp(54) := X"07F00012";
        temp(55) := X"70791000";  -- 'y'
        temp(56) := X"07F00012";
        temp(57) := X"700D1000";  -- '\r'
        temp(58) := X"07F00012";
        temp(59) := X"700A1000";  -- '\n'
        temp(60) := X"07F00012";
        temp(61) := X"70661000";  -- 'f'
        temp(62) := X"07F00012";
        temp(63) := X"70611000";  -- 'a'
        temp(64) := X"07F00012";
        temp(65) := X"70691000";  -- 'i'
        temp(66) := X"07F00012";
        temp(67) := X"706C1000";  -- 'l'
        temp(68) := X"07F00012";
        temp(69) := X"70651000";  -- 'e'
        temp(70) := X"07F00012";
        temp(71) := X"70641000";  -- 'd'
        temp(72) := X"07F00012";
        temp(73) := X"70201000";  -- ' '
        temp(74) := X"07F00012";
        temp(75) := X"70741000";  -- 't'
        temp(76) := X"07F00012";
        temp(77) := X"706F1000";  -- 'o'
        temp(78) := X"07F00012";
        temp(79) := X"70201000";  -- ' '
        temp(80) := X"07F00012";
        temp(81) := X"706D1000";  -- 'm'
        temp(82) := X"07F00012";
        temp(83) := X"706F1000";  -- 'o'
        temp(84) := X"07F00012";
        temp(85) := X"70751000";  -- 'u'
        temp(86) := X"07F00012";
        temp(87) := X"706E1000";  -- 'n'
        temp(88) := X"07F00012";
        temp(89) := X"70741000";  -- 't'
        temp(90) := X"07F00012";
        temp(91) := X"70201000";  -- ' '
        temp(92) := X"07F00012";
        temp(93) := X"70581000";  -- 'X'
        temp(94) := X"07F00012";
        temp(95) := X"70441000";  -- 'D'
        temp(96) := X"07F00012";
        temp(97) := X"70301000";  -- '0'
        temp(98) := X"07F00012";
        temp(99) := X"700D1000";  -- '\r'
        temp(100) := X"07F00012";
        temp(101) := X"700A1000";  -- '\n'
        temp(102) := X"00878300";  -- HALT: push 0, SETM, IDLE
        temp(103) := X"00000000";
        temp(104) := X"00000000";
        temp(105) := X"00000000";
        temp(106) := X"00000000";
        temp(107) := X"00000000";
        temp(108) := X"00000000";
        temp(109) := X"00000000";
        temp(110) := X"00000000";
        temp(111) := X"00000000";
        temp(112) := X"00000000";
        temp(113) := X"00000000";
        temp(114) := X"00000000";
        temp(115) := X"00000000";
        temp(116) := X"00000000";
        temp(117) := X"00000000";
        temp(118) := X"00000000";
        temp(119) := X"00000000";
        temp(120) := X"00000000";
        temp(121) := X"00000000";
        temp(122) := X"00000000";
        temp(123) := X"00000000";
        temp(124) := X"00000000";
        temp(125) := X"00000000";
        temp(126) := X"00000000";
        temp(127) := X"00000000";
        temp(128) := X"00000000";
        temp(129) := X"00000000";
        temp(130) := X"00000000";
        temp(131) := X"00000000";
        temp(132) := X"000000AB";
        temp(133) := X"000003B2";
        temp(134) := X"00000000";
        temp(135) := X"00000000";
        temp(136) := X"00000000";
        temp(137) := X"00000000";
        temp(138) := X"00000000";
        temp(139) := X"00000000";
        temp(140) := X"1C6D7EC0";
        temp(141) := X"00000000";
        temp(142) := X"00000000";
        temp(143) := X"00000000";
        temp(144) := X"000001B1";
        temp(145) := X"000001B7";
        temp(146) := X"00000000";
        temp(147) := X"00000000";
        temp(148) := X"000001BC";
        temp(149) := X"000003A5";
        temp(150) := X"00000000";
        temp(151) := X"00000000";
        temp(152) := X"00000000";
        temp(153) := X"00000000";
        temp(154) := X"00000000";
        temp(155) := X"00000000";
        temp(156) := X"00000000";
        temp(157) := X"00000000";
        temp(158) := X"00000000";
        temp(159) := X"00000000";
        -- === LEGACY LGW CODE (words 160-208, UNUSED - F now points to word 6) ===
        -- Kept for reference; CPU executes PUSH32 code at words 6-102 instead
        temp(160) := X"70231052";  -- '#'
        temp(161) := X"70621052";  -- 'b'
        temp(162) := X"706F1052";  -- 'o'
        temp(163) := X"706F1052";  -- 'o'
        temp(164) := X"70741052";  -- 't'
        temp(165) := X"70651052";  -- 'e'
        temp(166) := X"70721052";  -- 'r'
        temp(167) := X"703A1052";  -- ':'
        temp(168) := X"70201052";  -- ' '
        temp(169) := X"70741052";  -- 't'
        temp(170) := X"706F1052";  -- 'o'
        temp(171) := X"706F1052";  -- 'o'
        temp(172) := X"70201052";  -- ' '
        temp(173) := X"70731052";  -- 's'
        temp(174) := X"706D1052";  -- 'm'
        temp(175) := X"70611052";  -- 'a'
        temp(176) := X"706C1052";  -- 'l'
        temp(177) := X"706C1052";  -- 'l'
        temp(178) := X"70201052";  -- ' '
        temp(179) := X"706D1052";  -- 'm'
        temp(180) := X"70651052";  -- 'e'
        temp(181) := X"706D1052";  -- 'm'
        temp(182) := X"706F1052";  -- 'o'
        temp(183) := X"70721052";  -- 'r'
        temp(184) := X"70791052";  -- 'y'
        temp(185) := X"700D1052";  -- '\r'
        temp(186) := X"700A1052";  -- '\n'
        temp(187) := X"70661052";  -- 'f'
        temp(188) := X"70611052";  -- 'a'
        temp(189) := X"70691052";  -- 'i'
        temp(190) := X"706C1052";  -- 'l'
        temp(191) := X"70651052";  -- 'e'
        temp(192) := X"70641052";  -- 'd'
        temp(193) := X"70201052";  -- ' '
        temp(194) := X"70741052";  -- 't'
        temp(195) := X"706F1052";  -- 'o'
        temp(196) := X"70201052";  -- ' '
        temp(197) := X"706D1052";  -- 'm'
        temp(198) := X"706F1052";  -- 'o'
        temp(199) := X"70751052";  -- 'u'
        temp(200) := X"706E1052";  -- 'n'
        temp(201) := X"70741052";  -- 't'
        temp(202) := X"70201052";  -- ' '
        temp(203) := X"70581052";  -- 'X'
        temp(204) := X"70441052";  -- 'D'
        temp(205) := X"70301052";  -- '0'
        temp(206) := X"700D1052";  -- '\r'
        temp(207) := X"700A1052";  -- '\n'
        temp(208) := X"00878300";  -- HALT: push 0, SETM, IDLE
        temp(209) := X"616D7320";
        temp(210) := X"6D206C6C";
        temp(211) := X"726F6D65";
        temp(212) := X"000D0A79";
        temp(213) := X"6C696166";
        temp(214) := X"74206465";
        temp(215) := X"6F6D206F";
        temp(216) := X"20746E75";
        temp(217) := X"0D304458";
        temp(218) := X"0000000A";
        temp(219) := X"00316478";
        temp(220) := X"00000A0D";
        temp(221) := X"6D20424B";
        temp(222) := X"726F6D65";
        temp(223) := X"000A0D79";
        temp(224) := X"64616F4C";
        temp(225) := X"4F206465";
        temp(226) := X"000A0D4B";
        temp(227) := X"00000291";
        temp(228) := X"0000002C";
        temp(229) := X"0000003E";
        temp(230) := X"00000093";
        temp(231) := X"00000058";
        temp(232) := X"000000C1";
        temp(233) := X"0000011A";
        temp(234) := X"00000133";
        temp(235) := X"00000178";
        temp(236) := X"00000170";
        temp(237) := X"0000021C";
        temp(238) := X"BA1107E8";
        temp(239) := X"1EAC907F";
        temp(240) := X"7FBB1108";
        temp(241) := X"A97F1024";
        temp(242) := X"03C9CA91";
        temp(243) := X"36003534";
        temp(244) := X"1AA12426";
        temp(245) := X"4026250E";
        temp(246) := X"2625091A";
        temp(247) := X"0614D140";
        temp(248) := X"CA131FE4";
        temp(249) := X"353403C9";
        temp(250) := X"36AF0A25";
        temp(251) := X"358B0A25";
        temp(252) := X"25E50414";
        temp(253) := X"24151AAE";
        temp(254) := X"151AA200";
        temp(255) := X"67C566C5";
        temp(256) := X"C5502010";
        temp(257) := X"14E48807";
        temp(258) := X"151FE504";
        temp(259) := X"CDC52425";
        temp(260) := X"C566C504";
        temp(261) := X"26301067";
        temp(262) := X"07C55088";
        temp(263) := X"C9CAE488";
        temp(264) := X"04353404";
        temp(265) := X"370036C8";
        temp(266) := X"1AA10024";
        temp(267) := X"25340102";
        temp(268) := X"0E1AA000";
        temp(269) := X"2D102726";
        temp(270) := X"E4071450";
        temp(271) := X"25E50414";
        temp(272) := X"242535A6";
        temp(273) := X"002726D4";
        temp(274) := X"D20F2650";
        temp(275) := X"3406C9CA";
        temp(276) := X"36C80435";
        temp(277) := X"00243700";
        temp(278) := X"08021AA1";
        temp(279) := X"A2082434";
        temp(280) := X"27260D1A";
        temp(281) := X"14502010";
        temp(282) := X"0414E407";
        temp(283) := X"08121FE5";
        temp(284) := X"28388924";
        temp(285) := X"091AA200";
        temp(286) := X"358E0425";
        temp(287) := X"1FE50814";
        temp(288) := X"2838010E";
        temp(289) := X"161AA124";
        temp(290) := X"358E0425";
        temp(291) := X"02C22726";
        temp(292) := X"A90F2500";
        temp(293) := X"07145040";
        temp(294) := X"E40814E4";
        temp(295) := X"27261B1F";
        temp(296) := X"0F265000";
        temp(297) := X"03C9CAD2";
        temp(298) := X"04363534";
        temp(299) := X"8C032643";
        temp(300) := X"10001125";
        temp(301) := X"24041A92";
        temp(302) := X"24CA7000";
        temp(303) := X"C9CA7001";
        temp(304) := X"B5C80001";
        temp(305) := X"00120034";
        temp(306) := X"24000100";
        temp(307) := X"0012C089";
        temp(308) := X"34000100";
        temp(309) := X"56781224";
        temp(310) := X"24701234";
        temp(311) := X"56781260";
        temp(312) := X"AEA51234";
        temp(313) := X"0024121A";
        temp(314) := X"01000012";
        temp(315) := X"1224C000";
        temp(316) := X"00002000";  -- PATCHED: 8KB RAM limit (was 0x00010000 = 64KB)
        temp(317) := X"241F3488";
        temp(318) := X"CA890124";
        temp(319) := X"100007C2";
        temp(320) := X"CA81D21A";
        temp(321) := X"00110AC9";
        temp(322) := X"00113938";
        temp(323) := X"29023A3C";
        temp(324) := X"26D60614";
        temp(325) := X"29091EAE";
        temp(326) := X"39B51016";
        temp(327) := X"34B5880A";
        temp(328) := X"113DB560";
        temp(329) := X"0C880FFF";
        temp(330) := X"09293D8D";
        temp(331) := X"08293C88";
        temp(332) := X"602C3B88";
        temp(333) := X"011AA100";
        temp(334) := X"602B04D9";
        temp(335) := X"0C1AAEA9";
        temp(336) := X"1AA2082D";
        temp(337) := X"292AD901";
        temp(338) := X"111BC02D";
        temp(339) := X"A1006029";
        temp(340) := X"29D9011A";
        temp(341) := X"06142A60";
        temp(342) := X"1EAE26D6";
        temp(343) := X"4000110A";
        temp(344) := X"00114435";
        temp(345) := X"2A378901";
        temp(346) := X"55003860";
        temp(347) := X"1AA2002D";
        temp(348) := X"00112536";
        temp(349) := X"A3278804";
        temp(350) := X"0EC2071A";
        temp(351) := X"D21B1000";
        temp(352) := X"A1002881";
        temp(353) := X"28D9011A";
        temp(354) := X"D6061425";
        temp(355) := X"241EAE26";
        temp(356) := X"00110514";
        temp(357) := X"0A14E604";
        temp(358) := X"38602AE4";
        temp(359) := X"00110515";
        temp(360) := X"0D14E604";
        temp(361) := X"CA3B1FE5";
        temp(362) := X"881103C9";
        temp(363) := X"4434B540";
        temp(364) := X"40891170";
        temp(365) := X"35B534B5";
        temp(366) := X"44706042";
        temp(367) := X"89010011";
        temp(368) := X"36B534B5";
        temp(369) := X"70880824";
        temp(370) := X"880A2426";
        temp(371) := X"73002671";
        temp(372) := X"26720026";
        temp(373) := X"24267544";
        temp(374) := X"26741416";
        temp(375) := X"60267600";
        temp(376) := X"70880924";
        temp(377) := X"14346426";
        temp(378) := X"0524E504";
        temp(379) := X"E5041470";
        temp(380) := X"14700024";
        temp(381) := X"0124E504";
        temp(382) := X"E5041470";
        temp(383) := X"14700024";
        temp(384) := X"1124E504";
        temp(385) := X"14704000";
        temp(386) := X"4524E504";
        temp(387) := X"60602670";
        temp(388) := X"C01234B5";
        temp(389) := X"70008185";
        temp(390) := X"85B50614";
        temp(391) := X"0154D7CA";
        temp(392) := X"00130000";
        temp(393) := X"061AAE92";
        temp(394) := X"100015C2";
        temp(395) := X"C242D215";
        temp(396) := X"7060001B";
        temp(397) := X"10400242";
        temp(398) := X"C2538930";
        temp(399) := X"D202001C";
        temp(400) := X"08880144";
        temp(401) := X"C2D3048D";
        temp(402) := X"D20B001D";
        temp(403) := X"0020C2D8";
        temp(404) := X"00DAD20B";
        temp(405) := X"FFFFFFCA";
        temp(406) := X"00000002";
        temp(407) := X"00000001";
        temp(408) := X"1288D381";
        temp(409) := X"43666564";
        temp(410) := X"7365646F";
        temp(411) := X"00000000";
        temp(412) := X"02000102";
        temp(413) := X"1288D381";
        temp(414) := X"1C667B08";
        temp(415) := X"00000003";
        temp(416) := X"00000002";
        temp(417) := X"00000000";
        temp(418) := X"00000000";
        temp(419) := X"00000003";
        temp(420) := X"00000001";
        temp(421) := X"00000001";
        temp(422) := X"00000000";
        temp(423) := X"00000000";
        temp(424) := X"0000786D";
        temp(425) := X"00000001";
        temp(426) := X"00000AA8";
        temp(427) := X"00000000";
        temp(428) := X"43666564";
        temp(429) := X"7365646F";
        temp(430) := X"00000000";
        temp(431) := X"00000004";
        temp(432) := X"FFFFCA00";
        temp(433) := X"00000006";  -- F = 6 (code frame at word 6, PUSH32 bootloader)
        temp(434) := X"B5608410";
        temp(435) := X"0007F000";  -- Original xd0.dsk data (unused by PUSH32 bootloader)
        temp(436) := X"E8E8B581";
        temp(437) := X"01E9B1CE";
        temp(438) := X"FF111F88";
        temp(439) := X"00000000";
        temp(440) := X"00000000";
        temp(441) := X"00000000";
        temp(442) := X"00000000";
        temp(443) := X"00000000";
        temp(444) := X"00000000";
        temp(445) := X"00000000";
        temp(446) := X"00000000";
        temp(447) := X"00000000";
        temp(448) := X"00000000";
        temp(449) := X"00000000";
        temp(450) := X"00000000";
        temp(451) := X"00000000";
        temp(452) := X"00000000";
        temp(453) := X"00000000";
        temp(454) := X"00000000";
        temp(455) := X"00000000";
        temp(456) := X"00000000";
        temp(457) := X"00000000";
        temp(458) := X"00000000";
        temp(459) := X"00000000";
        temp(460) := X"00000000";
        temp(461) := X"00000000";
        temp(462) := X"00000000";
        temp(463) := X"00000000";
        temp(464) := X"00000000";
        temp(465) := X"00000000";
        temp(466) := X"00000000";
        temp(467) := X"00000000";
        temp(468) := X"00000000";
        temp(469) := X"00000000";
        temp(470) := X"00000000";
        temp(471) := X"00000000";
        temp(472) := X"00000000";
        temp(473) := X"00000000";
        temp(474) := X"00000000";
        temp(475) := X"00000000";
        temp(476) := X"00000000";
        temp(477) := X"00000000";
        temp(478) := X"00000000";
        temp(479) := X"00000000";
        temp(480) := X"00000000";
        temp(481) := X"00000000";
        temp(482) := X"00000000";
        temp(483) := X"00000000";
        temp(484) := X"00000000";
        temp(485) := X"00000000";
        temp(486) := X"00000000";
        temp(487) := X"00000000";
        temp(488) := X"00000000";
        temp(489) := X"00000000";
        temp(490) := X"00000000";
        temp(491) := X"00000000";
        temp(492) := X"00000000";
        temp(493) := X"00000000";
        temp(494) := X"00000000";
        temp(495) := X"00000000";
        temp(496) := X"00000000";
        temp(497) := X"00000000";
        temp(498) := X"00000000";
        temp(499) := X"00000000";
        temp(500) := X"00000000";
        temp(501) := X"00000000";
        temp(502) := X"00000000";
        temp(503) := X"00000000";
        temp(504) := X"00000000";
        temp(505) := X"00000000";
        temp(506) := X"00000000";
        temp(507) := X"00000000";
        temp(508) := X"00000000";
        temp(509) := X"00000000";
        temp(510) := X"00000000";
        temp(511) := X"00000000";



        -- Boot sector loaded: 512 words (2048 bytes)
        -- Remaining RAM initialized to zero

        return temp;
    end function;

    -- CPU execution test: Use actual valid instructions from boot ROM
    function init_cpu_test return ram_type is
        variable temp : ram_type := (others => (others => '0'));
    begin
        -- Use same instructions as boot ROM start (0x90 I/O operations)
        -- These are known-valid instructions from working Kronos system
        -- Fill memory with these instead of guessing at opcodes
        for i in 0 to 127 loop
            temp(i) := X"00000090";  -- Same as boot ROM start
        end loop;
        return temp;
    end function;

    -- Boot RAM (no VHDL init - loaded by boot state machine from boot_rom)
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

    -- LCD text display component (Verilog module)
    component lcd_text_display
        port (
            clk         : in std_logic;
            resetn      : in std_logic;
            text_data   : in std_logic_vector(7 downto 0);
            text_wr     : in std_logic;
            text_addr   : in std_logic_vector(9 downto 0);
            lcd_resetn  : out std_logic;
            lcd_clk     : out std_logic;
            lcd_cs      : out std_logic;
            lcd_rs      : out std_logic;
            lcd_data    : out std_logic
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

    -- Reset logic - Power-on reset timer
    -- Now that power_on_reset_monitor is disabled in Gowin config,
    -- we can control reset from VHDL
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            debug_reset_count <= reset_counter;
            
            -- Once reset_released is set, it stays set
            if reset_released = '0' then
                -- Still in reset state, increment counter
                reset_counter <= reset_counter + 1;
                
                -- Release reset after ~100000 cycles (~3.7ms at 27MHz)
                if reset_counter >= 100000 then
                    reset_released <= '1';
                end if;
            end if;
        end if;
    end process;
    
    -- Control reset based on counter
    sys_reset  <= '0' when reset_released = '1' else '1';
    sys_resetn <= '1' when reset_released = '1' else '0';

    -- CPU stays in reset until boot state machine finishes copying ROM to RAM
    cpu_reset <= sys_reset or not boot_done;

    -- Kronos CPU instance
    cpu : entity work.Kronos
        generic map (
            address_size => 19)  -- 512KB address space
        port map (
            rs_mode  => "01",  -- warm restart: reads P from mem[0], restores registers
            halt     => cpu_halt,
            halted   => cpu_halted,
            idle     => cpu_idle,
            ireq     => cpu_ireq,
            -- Wishbone interface
            clk_i    => clk_cpu,
            rst_i    => cpu_reset,  -- held until boot ROM copied to RAM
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

    -- Multiplex UART access: Test pattern generator OR CPU
    -- Priority: Test pattern > CPU (when test is enabled)
    -- TEMPORARY: Always use test signals for debugging
    uart_dat_mux <= test_uart_dat when (test_uart_stb = '1') else wb_dat_o(7 downto 0);
    uart_stb_mux <= test_uart_stb or stb_uart;
    uart_we_mux  <= test_uart_we  or wb_we;

    -- Route ACK back to appropriate source
    test_uart_ack <= uart_ack_mux;
    ack_uart      <= uart_ack_mux;

    -- UART instance (using existing Kronos SerialPort)
    -- Back to 57600 baud - trying systematic approach
    uart : entity work.SerialPort
        generic map (
            clock_sp_rate => real(27000000),  -- 27 MHz clock
            baud_rate => 57600)
        port map (
            rx_int   => uart_int,
            clock_sp => clk_cpu,
            TxD      => uart_txd_int,
            RxD      => uart_rxd,
            -- Wishbone interface (multiplexed)
            clk_i    => clk_cpu,
            rst_i    => sys_reset,
            dat_i    => uart_dat_mux,
            dat_o    => uart_dat_o,
            stb_i    => uart_stb_mux,
            we_i     => uart_we_mux,
            ack_o    => uart_ack_mux
        );

    -- Connect internal UART TX to external port
    uart_txd <= uart_txd_int;

    -- Console output: bootloader writes directly to display via 0x7F000

    -- RAM Disk Controller instance (emulates disk in block RAM for testing)
    ramdisk : entity work.RAMDiskController
        port map (
            clk_i  => clk_cpu,
            rst_i  => sys_reset,
            dat_i  => wb_dat_o,
            dat_o  => disk_dat_o,
            adr_i  => wb_adr(7 downto 0),
            stb_i  => stb_disk,
            we_i   => wb_we,
            ack_o  => ack_disk
        );

    -- UART test pattern generator - DISABLED FOR BOOT ROM TEST
    -- Commented out to avoid needing UARTTestPattern.vhdl in project
    -- test_pattern_gen : if ENABLE_UART_TEST generate
    --     uart_test : entity work.UARTTestPattern
    --         port map (
    --             clk_i  => clk_cpu,
    --             rst_i  => sys_reset,
    --             dat_o  => test_uart_dat,
    --             stb_o  => test_uart_stb,
    --             we_o   => test_uart_we,
    --             ack_i  => test_uart_ack
    --         );
    -- end generate;

    -- Disable test pattern if not enabled
    -- COMMENTED OUT: Using direct signal assignment below instead
    -- no_test_pattern : if not ENABLE_UART_TEST generate
    --     test_uart_dat <= X"00";
    --     test_uart_stb <= '0';
    --     test_uart_we  <= '0';
    -- end generate;

    -- TEST PATTERNS DISABLED FOR BOOT ROM TEST
    -- Disable all test pattern generators to allow CPU to run normally
    test_uart_dat <= X"00";
    test_uart_stb <= '0';
    test_uart_we  <= '0';

    -- HARDWARE TEST DISABLED - Let bootloader run freely
    -- The bootloader will output to UART which appears on LCD
    lcd_test_data <= X"00";
    lcd_test_wr <= '0';
    lcd_test_addr <= (others => '0');

    -- LCD text display controller
    lcd_display : lcd_text_display
        port map (
            clk        => clk_cpu,
            resetn     => sys_resetn,
            text_data  => lcd_text_data,
            text_wr    => lcd_text_wr,
            text_addr  => lcd_text_addr,
            lcd_resetn => lcd_resetn,
            lcd_clk    => lcd_clk,
            lcd_cs     => lcd_cs,
            lcd_rs     => lcd_rs,
            lcd_data   => lcd_data
        );

    -- SPI Flash Controller removed - configuration flash not accessible
    -- TODO: Implement SD card controller for disk boot instead

    -- TODO: HDMI terminal integration
    -- HDMI outputs removed from entity to avoid Bank 2 voltage conflict with LCD
    -- To add HDMI in future: use external level shifters for LCD or move LCD to different pins
    -- tmds_clk_p <= '0';
    -- tmds_clk_n <= '0';
    -- tmds_d_p <= (others => '0');
    -- tmds_d_n <= (others => '0');

    -- Interrupt signals - DISABLED FOR TESTING
    cpu_ireq <= "0000";  -- No interrupts for now (uart_int can cause issues)
    cpu_halt <= '0';  -- No halt for now

    -- Address decoding
    -- Memory map (CHANGED to match reference Digilent Spartan-3 board):
    --   0x00000 - 0x7DFFF : Internal RAM (512KB, but we only implement 8KB for now)
    --   0x7E000         : UART (exact address) - MATCHES REFERENCE BOARD!
    --   0x7EE00 - 0x7EEFF : LED output register (256 bytes, only low 6 bits used)
    --   0x7F010 - 0x7F01F : Disk controller (16 registers) - Matches reference ATA controller!
    --   0x7F800 - 0x7FBFF : LCD text buffer (1KB range, 480 bytes used for 30x16 text)
    -- Fixed: Ensure all addresses map to something to prevent bus hangs
    -- IMPORTANT: 0x7F000 (console output) is mapped to LCD text buffer for direct display
    stb_led_output <= '1' when (wb_cyc = '1' and wb_stb = '1' and wb_adr(18 downto 8) = "11111101110") else '0';  -- 0x7EE00
    stb_disk       <= '1' when (wb_cyc = '1' and wb_stb = '1' and wb_adr(18 downto 4) = "111111100000001") else '0';  -- 0x7F010-0x7F01F
    stb_lcd_text   <= '1' when (wb_cyc = '1' and wb_stb = '1' and (wb_adr(18 downto 10) = "111111110" or wb_adr(18 downto 0) = "1111111000000000000")) else '0';  -- 0x7F800 OR 0x7F000
    stb_uart       <= '1' when (wb_cyc = '1' and wb_stb = '1' and wb_adr(18 downto 0) = "1111111000000000000") else '0';  -- 0x7F000 EXACT MATCH - also goes to LCD
    stb_mem        <= '1' when (wb_cyc = '1' and wb_stb = '1' and stb_uart = '0' and stb_lcd_text = '0' and stb_led_output = '0' and stb_disk = '0') else '0';

    -- Wishbone acknowledge
    wb_ack <= ack_mem or ack_uart or ack_lcd_text or ack_disk or stb_led_output;
    wb_err <= '0';  -- No errors for now

    -- Data input multiplexing
    wb_dat_i <=
        (31 downto 8 => '0') & uart_dat_o when stb_uart = '1' else
        lcd_buf_dat_o when stb_lcd_text = '1' else
        disk_dat_o when stb_disk = '1' else
        ram_dat_o;

    -- CPU Instruction Fetch Counter - Proves CPU is Executing!
    -- LED control - allows CPU to write directly to LED register at 0x7EE00
    -- Also provides heartbeat counter for LED 0
    process(clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '1' then
                cpu_led_reg <= "000000";
                led_prescaler <= (others => '0');
            else
                -- Always increment prescaler for heartbeat LED
                led_prescaler <= led_prescaler + 1;

                if stb_led_output = '1' and wb_we = '1' then
                    -- CPU writes directly to LED register at 0x7EE00
                    -- This allows M-code programs to control LEDs directly
                    cpu_led_reg <= wb_dat_o(5 downto 0);
                end if;
            end if;
        end if;
    end process;

    -- Disk and peripheral activity indicator - latches when accessed
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '1' then
                disk_accessed <= '0';
                peripheral_io <= '0';
                memory_accessed <= '0';
                bus_activity <= '0';
                uart_accessed <= '0';
                lcd_accessed <= '0';
                uart_wr_counter <= (others => '0');
            else
                if stb_disk = '1' then
                    disk_accessed <= '1';  -- Latch high on first disk access
                end if;
                if stb_uart = '1' or stb_lcd_text = '1' then
                    peripheral_io <= '1';  -- Latch high on any peripheral I/O (UART or LCD)
                end if;
                if stb_mem = '1' then
                    memory_accessed <= '1';  -- Latch high on any memory access
                end if;
                if wb_stb = '1' then
                    bus_activity <= '1';  -- Latch high on ANY wishbone strobe
                end if;
                
                -- Track UART writes specifically
                if stb_uart = '1' and wb_we = '1' then
                    uart_accessed <= '1';  -- UART write detected
                    uart_wr_counter <= uart_wr_counter + 1;  -- Count UART writes
                end if;
                
                -- Track LCD text buffer writes
                if stb_lcd_text = '1' and wb_we = '1' then
                    lcd_accessed <= '1';  -- LCD write detected
                end if;
            end if;
        end if;
    end process;

    -- Combined into single process to avoid timing issues
    process (clk_cpu)
        variable stb_lcd_delayed : std_logic := '0';
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '1' then
                lcd_init_done <= '0';
                lcd_init_addr <= 0;
                lcd_init_data <= X"20";
                lcd_cpu_wr <= '0';
                ack_lcd_text <= '0';
                stb_lcd_delayed := '0';
                console_cursor_x <= 0;
                console_cursor_y <= 0;
            elsif lcd_init_done = '0' then
                -- Initialization phase: copy lcd_text_ram to display
                if lcd_init_addr < 480 then
                    lcd_cpu_data <= lcd_text_ram(lcd_init_addr);
                    lcd_cpu_addr <= conv_std_logic_vector(lcd_init_addr, 10);
                    lcd_cpu_wr <= '1';
                    lcd_init_addr <= lcd_init_addr + 1;
                else
                    lcd_cpu_wr <= '0';
                    lcd_init_done <= '1';
                end if;
                ack_lcd_text <= '0';
            else
                -- Normal operation: stops at bottom (no scrolling).
                -- Fire ONCE per write transaction (rising edge of stb_lcd_text):
                -- the Wishbone master holds stb high for several cycles until ack,
                -- and writing every cycle would print each character repeatedly.
                if stb_lcd_text = '1' and wb_we = '1' and stb_lcd_delayed = '0' then
                    if wb_adr(18 downto 0) = "1111111000000000000" then
                        -- Console write at 0x7F000 with filtering
                        if console_cursor_y <= 15 then
                            if wb_dat_o(7 downto 0) = X"0D" then
                                console_cursor_x <= 0;
                                lcd_cpu_wr <= '0';
                            elsif wb_dat_o(7 downto 0) = X"0A" then
                                if console_cursor_y < 15 then
                                    console_cursor_y <= console_cursor_y + 1;
                                end if;
                                lcd_cpu_wr <= '0';
                            elsif wb_dat_o(7 downto 0) >= X"20" and wb_dat_o(7 downto 0) <= X"7E" then
                                lcd_cpu_data <= wb_dat_o(7 downto 0);
                                lcd_cpu_addr <= conv_std_logic_vector(console_cursor_y * 30 + console_cursor_x, 10);
                                lcd_cpu_wr <= '1';
                                if console_cursor_x = 29 then
                                    console_cursor_x <= 0;
                                    if console_cursor_y < 15 then
                                        console_cursor_y <= console_cursor_y + 1;
                                    end if;
                                else
                                    console_cursor_x <= console_cursor_x + 1;
                                end if;
                            else
                                lcd_cpu_wr <= '0';
                            end if;
                        else
                            lcd_cpu_wr <= '0';
                        end if;
                    else
                        -- Direct write to LCD buffer at 0x7F800+
                        lcd_cpu_data <= wb_dat_o(7 downto 0);
                        lcd_cpu_addr <= wb_adr(9 downto 0);
                        lcd_cpu_wr <= '1';
                    end if;
                else
                    lcd_cpu_wr <= '0';
                end if;
                -- Acknowledge LCD buffer accesses
                ack_lcd_text <= stb_lcd_delayed;
                stb_lcd_delayed := stb_lcd_text;
            end if;
        end if;
    end process;

    -- CPU reads from LCD buffer return zeros (LCD display is write-only)
    -- LCD status register: bit 0 = ready to accept data
    lcd_buf_dat_o <= X"00000001";

    -- Multiplex LCD text buffer signals: Priority: TEST > CPU
    lcd_text_data <= lcd_test_data when lcd_test_wr = '1' else lcd_cpu_data;
    lcd_text_wr   <= lcd_test_wr when lcd_test_wr = '1' else lcd_cpu_wr;
    lcd_text_addr <= lcd_test_addr when lcd_test_wr = '1' else lcd_cpu_addr;

    -- Internal RAM - Word addressed
    -- Kronos bus uses WORD addresses (confirmed by DigilentSpartan3StarterBoard.vhdl
    -- which connects adr(17:0) directly to 256K x 32 SRAM).
    -- Each address selects a full 32-bit word.
    --
    -- Only 8KB (2048 words) of BRAM exists.
    -- wb_adr(10 downto 0) = word address (11 bits, 0-2047)
    -- wb_adr(18 downto 11) must be "00000000" for valid RAM access.
    -- Out-of-range addresses return 0 to prevent aliasing.

    -- RAM read is done synchronously in the RAM process below
    -- (required for Gowin BSRAM inference)

    -- Boot ROM entity: separate pROM, structurally identical to Microcode.vhdl
    -- This pattern is PROVEN to work with Gowin synthesizer (inferred as pROM).
    boot_rom_inst : entity work.BootROM
        port map (
            clock => clk_cpu,
            en    => '1',
            addr  => boot_count(8 downto 0),
            data  => boot_rom_data);

    -- SD boot loader: reads the 512-word boot sector from the microSD card and
    -- drives the RAM write port during BS_SD. CLK_DIV=64 => ~211 kHz SPI (safe
    -- for the card's 400 kHz init limit). On card error it asserts `fail`, and
    -- the boot FSM falls back to the on-chip BootROM.
    loader_reset <= sys_reset;
    sd_loader : entity work.sd_boot_loader
        generic map (NUM_SECTORS => 4, CLK_DIV => 64)
        port map (
            clk     => clk_cpu,
            reset   => loader_reset,
            wr_addr => loader_wr_addr,
            wr_data => loader_wr_data,
            wr_en   => loader_wr_en,
            done    => loader_done,
            fail    => loader_fail,
            sd_clk  => sd_clk,
            sd_cs   => sd_cs,
            sd_mosi => sd_mosi,
            sd_miso => sd_miso);

    -- Unified RAM write port mux. A single address/data/enable ensures Gowin
    -- infers BSRAM correctly. Three sources, selected by the boot state:
    --   BS_SD  -> SD loader   BS_ROM -> BootROM copy   BS_RUN -> CPU write
    ram_wr_en <= loader_wr_en when boot_st = BS_SD
                 else boot_writing when boot_st = BS_ROM
                 else '1' when (boot_st = BS_RUN and stb_mem = '1' and wb_we = '1' and wb_adr(18 downto 12) = "0000000")
                 else '0';

    ram_wr_addr <= ("000" & loader_wr_addr) when boot_st = BS_SD
                   else boot_wr_addr when (boot_st = BS_ROM or boot_st = BS_ROM_RB)
                   else "000000000110" when boot_st = BS_SD_RB   -- read-back: hold addr = word 6
                   else wb_adr(11 downto 0);

    ram_wr_data <= loader_wr_data when boot_st = BS_SD
                   else boot_data_hold when boot_st = BS_ROM
                   else wb_dat_o;

    -- Boot state machine: loads the boot sector into BRAM, self-tests it, then
    -- releases the CPU. Drives boot_st, boot_count, boot_done, boot_wr_addr,
    -- boot_writing, ack_mem.
    --
    -- BS_SD: the SD loader streams 512 words into RAM (via the write mux). On
    --   loader_done -> self-test (BS_SD_RB); on loader_fail (no/bad card) ->
    --   fall back to the on-chip BootROM (BS_ROM).
    -- BS_ROM: copy 512 words from BootROM pROM to BRAM. Latency-robust: hold each
    --   ROM address for SETTLE_CYCLES cycles so the data is valid regardless of
    --   pROM read latency (1 cycle in sim, 2 in the real Gowin pROM), then latch
    --   and write it. A fixed 1-cycle assumption previously caused an off-by-one
    --   copy on hardware (ram[k]=rom[k-1]), corrupting the descriptor chain.
    -- BS_SD_RB / BS_ROM_RB: hold read address = word 6, verify the RAM read port
    --   returns mem[6]=0x07F00012 (read path works, independent of the CPU).
    -- BS_RUN: boot_done='1', normal CPU operation.
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '1' then
                boot_st <= BS_SD;
                boot_done <= '0';
                boot_count <= (others => '0');
                boot_settle <= 0;
                boot_writing <= '0';
                boot_wr_addr <= (others => '0');
                boot_data_hold <= (others => '0');
                ack_mem <= '0';
                stb_mem_d1 <= '0';
                rb_cnt <= 0;
                diag_read_ok <= '0';
            else
                case boot_st is

                    when BS_SD =>
                        -- SD loader writes RAM via the mux; just watch its status.
                        boot_writing <= '0';
                        if loader_fail = '1' then
                            boot_st     <= BS_ROM;          -- no/bad card -> BootROM
                            boot_count  <= (others => '0');
                            boot_settle <= 0;
                        elsif loader_done = '1' then
                            boot_st <= BS_SD_RB;            -- card loaded -> self-test
                            rb_cnt  <= 0;
                        end if;
                        ack_mem <= '0';

                    when BS_SD_RB =>
                        -- read address held at word 6 by the mux; verify the read.
                        if rb_cnt < 8 then
                            rb_cnt <= rb_cnt + 1;
                            if ram_dat_o = X"07F00012" then
                                diag_read_ok <= '1';
                            end if;
                        else
                            boot_st   <= BS_RUN;
                            boot_done <= '1';
                        end if;
                        ack_mem <= '0';

                    when BS_ROM =>
                        if boot_settle < SETTLE_CYCLES then
                            boot_settle <= boot_settle + 1;
                            boot_writing <= '0';
                        else
                            boot_data_hold <= boot_rom_data;
                            boot_wr_addr <= "000" & boot_count(8 downto 0);
                            boot_writing <= '1';
                            boot_settle <= 0;
                            if boot_count = "1000000000" then  -- 512: copy complete
                                boot_st <= BS_ROM_RB;
                                boot_writing <= '0';
                                boot_wr_addr <= "000000000110";  -- read address = word 6
                                rb_cnt <= 0;
                            else
                                boot_count <= boot_count + 1;
                            end if;
                        end if;
                        ack_mem <= '0';

                    when BS_ROM_RB =>
                        boot_writing <= '0';
                        if rb_cnt < 8 then
                            rb_cnt <= rb_cnt + 1;
                            if ram_dat_o = X"07F00012" then
                                diag_read_ok <= '1';
                            end if;
                        else
                            boot_st   <= BS_RUN;
                            boot_done <= '1';
                        end if;
                        ack_mem <= '0';

                    when BS_RUN =>
                        -- Normal operation: ack one cycle later than stb so the
                        -- BSRAM read data (Gowin BSRAM registers its output ->
                        -- 2-cycle read latency) is valid when the CPU samples it.
                        -- A 1-cycle ack made the CPU read stale RAM and fault.
                        stb_mem_d1 <= stb_mem;
                        if stb_mem = '1' and stb_mem_d1 = '1' then
                            ack_mem <= '1';
                        else
                            ack_mem <= '0';
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- Single RAM process: synchronous read + write (SP BSRAM pattern)
    -- CRITICAL: Both read and write use the SAME address (ram_wr_addr) to match
    -- the original single-port pattern that Gowin infers as BSRAM.
    -- ram_wr_addr is muxed: boot_wr_addr during boot, wb_adr(10:0) after boot.
    -- During boot: CPU is in reset, ram_dat_o unused.
    -- After boot: ram_wr_addr = wb_adr(10:0), so read uses CPU address as expected.
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if ram_wr_en = '1' then
                internal_ram(conv_integer(ram_wr_addr)) <= ram_wr_data;
            end if;
            -- Out-of-range reads return 0 (NOT aliased to low RAM). Without this
            -- the booter's memory-sizing probe never finds the top of RAM and
            -- loops forever. (Out-of-range writes are already suppressed via
            -- ram_wr_en.) During boot the address is always in range.
            if boot_done = '0' or wb_adr(18 downto 12) = "0000000" then
                ram_dat_o <= internal_ram(conv_integer(ram_wr_addr));
            else
                ram_dat_o <= (others => '0');
            end if;
        end if;
    end process;

    -- Diagnostic latches: localise where the hardware boot diverges. Each is
    -- sticky (set once, stays set) and surfaced on an LED below.
    process (clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '1' then
                diag_wrote_hash <= '0';
                diag_wrote_tee  <= '0';
                diag_rd_p       <= '0';
                diag_rd_g       <= '0';
                diag_rd_code    <= '0';
                diag_cpu_idle   <= '0';
            else
                -- Read-chain trace: after boot, the RAM read bus (ram_dat_o)
                -- carries each word the CPU reads. Latch the distinctive descriptor
                -- values so we can see how far the warm-restart walk got.
                if boot_done = '1' then
                    if ram_dat_o = X"00000090" then diag_rd_p    <= '1'; end if;
                    if ram_dat_o = X"000001B1" then diag_rd_g    <= '1'; end if;
                    if ram_dat_o = X"07F00012" then diag_rd_code <= '1'; end if;
                    if cpu_idle = '1'           then diag_cpu_idle <= '1'; end if;
                end if;
                -- Console (0x7F000) bytes: '#' = our boot code; 'T' = Excelsior diag
                if stb_lcd_text = '1' and wb_we = '1'
                   and wb_adr(18 downto 0) = "1111111000000000000" then
                    if wb_dat_o(7 downto 0) = X"23" then  -- '#'
                        diag_wrote_hash <= '1';
                    end if;
                    if wb_dat_o(7 downto 0) = X"54" then  -- 'T'
                        diag_wrote_tee <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- LEDs = SD-BOOT STATUS (active-low -> LIT means TRUE). Tells the whole story
    -- of booting from the microSD card:
    -- LED0 = heartbeat (FPGA/clock alive)
    -- LED1 = SD loaded   : sd_boot_loader read 512 words from the card (boot OK)
    -- LED2 = SD failed   : card error -> fell back to the on-chip BootROM
    -- LED3 = CPU fetched : ram_dat_o = 0x07F00012  (CPU reached our boot code)
    -- LED4 = CPU ran     : wrote '#' to console     (executed the booter)
    -- LED5 = CPU halted  : reached IDLE             (booter ran to completion)
    led(0) <= not led_prescaler(19);
    led(1) <= not loader_done;
    led(2) <= not loader_fail;
    led(3) <= not diag_rd_code;
    led(4) <= not diag_wrote_hash;
    led(5) <= not diag_cpu_idle;
    -- Debug output - removed to avoid Bank 2 voltage conflict
    -- debug_out <= wb_adr(7 downto 0);

    -- Dummy signal (tie to ground)
    dummy <= '0';

end Behaviour;
