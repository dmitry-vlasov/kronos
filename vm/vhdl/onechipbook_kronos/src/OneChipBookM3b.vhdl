library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- OneChipBook Kronos M3b: boot the REAL Excelsior OS from the SD card.
--
-- Differences from M3a (stub boot):
--   * sd_disk_controller replaces sd_boot_loader+bridge: it auto-loads xd0.dsk
--     sectors 0-3 (the genuine two-stage boot code) into SDRAM at word 0, then
--     serves VM-compatible io2 disk reads via registers on the I/O page.
--   * dl11_console at I/O page 0xFB8-0xFBB (= word 0x7FFB8): the booter/OS
--     console, bridged to a real UART on the DB9 (57600 8N1).
--   * requires the VM-compatible microcode (local Microcode.vhdl with io0/io1/
--     io2 etc.) -- see Kronos.mkas changes in this port.
--
-- I/O page = top 4KB of the word address space (0x7F000-0x7FFFF, the CPU's
-- hardwired rg_io window):
--   0x000            legacy console (stub-boot diag; harmless to the real OS)
--   0x010-0x017      sd_disk_controller registers (io2 microcode target)
--   0xFB8-0xFBB      DL11 console (RCSR/RBUF/XCSR/XBUF)
--   anything else    reads 0, writes ignored (always acks)

entity OneChipBookM3b is
    generic (
        RESET_CYCLES : integer := 200000;
        SD_T_INIT    : integer := 5000;
        SD_T_REFI    : integer := 150;
        SD_READ_LAT  : integer := 3;         -- measured on hardware (M2)
        SD_CLK_DIV   : integer := 64;        -- SPI = clk/(2*DIV); 64 => ~168 kHz
        BAUD_DIV     : integer := 373;       -- 21.47727 MHz / 57600
        DISK_4KB     : integer := 197        -- xd0.dsk = 808960 bytes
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
        -- UART (DB9 #1)
        uart_txd : out   std_logic;
        uart_rxd : in    std_logic;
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
        sd_clk   : out   std_logic;
        -- debug taps (unconnected in synthesis; used by the testbench)
        dbg_adr  : out   std_logic_vector(18 downto 0);
        dbg_stb  : out   std_logic;
        dbg_we   : out   std_logic;
        dbg_dat  : out   std_logic_vector(31 downto 0);
        dbg_dati : out   std_logic_vector(31 downto 0);
        dbg_ack  : out   std_logic
    );
end OneChipBookM3b;

architecture Behaviour of OneChipBookM3b is
    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');

    -- CPU
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq   : std_logic_vector(3 downto 0) := (others => '0');
    signal cpu_adr    : std_logic_vector(18 downto 0);
    signal cpu_dat_i, cpu_dat_o : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_cyc, cpu_stb, cpu_ack, cpu_err, cpu_lock : std_logic;
    signal cpu_reset  : std_logic;

    -- I/O page decode
    signal sel_iopage, sel_disk, sel_dl11, sel_legacy : std_logic;
    signal io_ack     : std_logic := '0';
    signal io_rdata   : std_logic_vector(31 downto 0);
    signal cpu_stb_sdram : std_logic;

    -- SDRAM controller bus (arbitrated CPU / disk DMA)
    signal sdc_adr    : std_logic_vector(18 downto 0);
    signal sdc_dat_i, sdc_dat_o : std_logic_vector(31 downto 0);
    signal sdc_we, sdc_stb, sdc_cyc, sdc_ack, sdc_ready : std_logic;
    signal granted_dma : std_logic := '0';

    -- disk controller
    signal dsk_rdata  : std_logic_vector(31 downto 0);
    signal dma_adr    : std_logic_vector(18 downto 0);
    signal dma_dat    : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, dma_ack : std_logic;
    signal boot_done, boot_fail, disk_busy : std_logic;
    signal disk_reset : std_logic;
    signal disk_stb, dl11_stb : std_logic;

    -- DL11
    signal dl11_rdata : std_logic_vector(31 downto 0);
    signal dl11_rx_irq, dl11_tx_irq : std_logic;
    signal con_byte   : std_logic_vector(7 downto 0);
    signal con_strobe : std_logic;
    signal con_stb    : std_logic;
    signal con_reg    : std_logic_vector(1 downto 0);

    -- diag
    signal tx_blink   : std_logic_vector(20 downto 0) := (others => '0');
    signal diag_wrote : std_logic := '0';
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

    -- ------------------------------------------------ I/O page decode
    sel_iopage <= '1' when cpu_adr(18 downto 12) = "1111111" else '0';
    sel_disk   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 3) = "000000010" else '0';
    sel_dl11   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 2) = "1111101110" else '0';
    sel_legacy <= '1' when sel_iopage = '1' and cpu_adr(11 downto 0) = X"000" else '0';

    cpu_stb_sdram <= cpu_cyc and cpu_stb and not sel_iopage;

    -- one ack (and one register strobe) per I/O-page transaction
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                io_ack <= '0'; diag_wrote <= '0';
            else
                io_ack <= sel_iopage and cpu_cyc and cpu_stb and not io_ack;
                if sel_legacy = '1' and cpu_stb = '1' and cpu_we = '1' then
                    diag_wrote <= '1';
                end if;
            end if;
        end if;
    end process;

    io_rdata <= dsk_rdata   when sel_disk = '1' else
                dl11_rdata  when sel_dl11 = '1' else
                X"00000001" when sel_legacy = '1' else
                (others => '0');

    cpu_dat_i <= io_rdata when sel_iopage = '1' else sdc_dat_o;
    cpu_ack   <= io_ack   when sel_iopage = '1' else (sdc_ack and not granted_dma);
    cpu_err   <= '0';

    -- ------------------------------------------------ SDRAM arbiter
    -- Disk DMA gets the bus only between CPU transactions; one word per grant.
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                granted_dma <= '0';
            elsif granted_dma = '1' then
                if sdc_ack = '1' then granted_dma <= '0'; end if;
            elsif dma_stb = '1' and cpu_stb_sdram = '0' then
                granted_dma <= '1';
            end if;
        end if;
    end process;

    sdc_adr   <= dma_adr when granted_dma = '1' else cpu_adr;
    sdc_dat_i <= dma_dat when granted_dma = '1' else cpu_dat_o;
    sdc_we    <= dma_we  when granted_dma = '1' else cpu_we;
    sdc_stb   <= dma_stb when granted_dma = '1' else cpu_stb_sdram;
    sdc_cyc   <= dma_stb when granted_dma = '1' else cpu_stb_sdram;
    dma_ack   <= sdc_ack and granted_dma;

    sdc : entity work.sdram_controller
        generic map (ADDR_BITS => 19, T_INIT => SD_T_INIT, T_REFI => SD_T_REFI)
        port map (clk => clk, reset => reset,
            wb_adr => sdc_adr, wb_dat_i => sdc_dat_i, wb_dat_o => sdc_dat_o,
            wb_we => sdc_we, wb_stb => sdc_stb, wb_cyc => sdc_cyc, wb_ack => sdc_ack, ready => sdc_ready,
            read_lat => conv_std_logic_vector(SD_READ_LAT, 4),
            sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
            sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
            sd_dqml => sd_dqml, sd_dqmh => sd_dqmh);

    -- ------------------------------------------------ disk controller
    -- held in reset until the SDRAM can accept the boot image
    disk_reset <= reset or not sdc_ready;
    disk_stb   <= sel_disk and cpu_cyc and cpu_stb and not io_ack;
    dl11_stb   <= sel_dl11 and cpu_cyc and cpu_stb and not io_ack;

    -- BOOT_SECTORS = 8: the VM's ReadBooter reads 4096 bytes = 8 sectors = 1024
    -- words of boot code (vm/int/src/Kronos3vm.cpp), and zero-inits memory. The
    -- disk's words 512-1023 are zero, so loading 8 sectors zero-inits that region
    -- to match the VM (loading only 4 left it as SDRAM garbage -> boot trapped).
    disk : entity work.sd_disk_controller
        generic map (CLK_DIV => SD_CLK_DIV, BOOT_SECTORS => 8, DISK_4KB => DISK_4KB)
        port map (clk => clk, reset => disk_reset,
            reg_adr => cpu_adr(2 downto 0), reg_dat_i => cpu_dat_o, reg_dat_o => dsk_rdata,
            reg_stb => disk_stb, reg_we => cpu_we,
            dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
            dma_we => dma_we, dma_ack => dma_ack,
            boot_done => boot_done, boot_fail => boot_fail, busy_o => disk_busy,
            sd_clk => sd_sclk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    -- ------------------------------------------------ DL11 console + UART
    -- The real Excelsior boot chain writes its console via a MEMORY-MAPPED
    -- console at word 0x7F000 (like the bring-up stub), NOT the DL11 inp/out
    -- registers. So a write to 0x7F000 is steered into the DL11's XBUF (reg 3)
    -- and transmitted on the UART; genuine DL11 register access (0xFB8-0xFBB)
    -- still works for code that uses inp/out. (con_stb = either source.)
    con_stb    <= dl11_stb or (sel_legacy and cpu_cyc and cpu_stb and cpu_we and not io_ack);
    con_reg    <= "11" when (sel_legacy = '1' and cpu_we = '1') else cpu_adr(1 downto 0);

    console : entity work.dl11_console
        generic map (BAUD_DIV => BAUD_DIV)
        port map (clk => clk, reset => reset,
            reg_adr => con_reg, reg_dat_i => cpu_dat_o, reg_dat_o => dl11_rdata,
            reg_stb => con_stb, reg_we => cpu_we,
            rx_irq => dl11_rx_irq, tx_irq => dl11_tx_irq,
            uart_txd => uart_txd, uart_rxd => uart_rxd,
            tx_byte => con_byte, tx_strobe => con_strobe);

    -- stretch UART TX activity so it is visible on a LED
    process (clk)
    begin
        if rising_edge(clk) then
            if con_strobe = '1' then tx_blink <= (others => '1');
            elsif tx_blink /= 0 then tx_blink <= tx_blink - 1; end if;
        end if;
    end process;

    led(0) <= prescaler(23);      -- heartbeat
    led(1) <= sdc_ready;          -- SDRAM ready
    led(2) <= boot_done;          -- boot code loaded from SD, CPU released
    led(3) <= disk_busy;          -- io2 disk operation in flight
    led(4) <= tx_blink(20);       -- console output activity
    led(5) <= diag_wrote;         -- legacy console write (stub image on card?)
    led(6) <= cpu_idle;           -- CPU idle/halted
    led(7) <= boot_fail;          -- SD boot failed
    led(8) <= reset;

    dbg_adr  <= cpu_adr;
    dbg_stb  <= cpu_cyc and cpu_stb;
    dbg_we   <= cpu_we;
    dbg_dat  <= cpu_dat_o;
    dbg_dati <= cpu_dat_i;
    dbg_ack  <= cpu_ack;
end architecture Behaviour;
