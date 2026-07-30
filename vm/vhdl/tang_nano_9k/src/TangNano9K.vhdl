library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- ============================================================================
-- Kronos on the Tang Nano 9K, with the 8 MB in-package PSRAM as system memory.
--
-- This is OneChipBook.vhdl's machine with three substitutions and a lot removed:
--
--   sdram_controller -> psram_controller   (the 2CH PSRAM IP behind a burst
--                                           buffer; doc/DESIGN.md sections 2.2-2.4)
--   address_size 23  -> 21                 (8 MB instead of 32 MB)
--   2-way cache      -> 5.0 direct-mapped  (section 4b: the 2-way version costs
--                                           9,414 logic units on Gowin vs 636)
--
-- Removed: VGA console, PS/2 keyboard, suspend-to-RAM, console self-test, the
-- DIP-selected panic readout and the debug pin taps. The console is the
-- on-board USB-C serial bridge, which is the whole reason a serial-only
-- configuration was chosen (section 4a).
--
-- The I/O decode, the CPU/DMA arbiter and the interrupt wiring are carried over
-- VERBATIM from OneChipBook.vhdl apart from the address width. Those were
-- debugged on real silicon over many iterations -- the io2 disk protocol, the
-- out-of-range read that lets memory_top() find the top of RAM, the interrupt
-- retarget to 0x0C -- and re-deriving them would be inventing new bugs.
-- ============================================================================

entity TangNano9K is
    generic (
        -- Every time-derived constant is computed from this, so changing the
        -- clock cannot silently leave the UART or the OS's 50 Hz tick
        -- calibrated for the old frequency.
        -- 30.0 MHz, from the second PLL, NOT the bare crystal.
        --
        -- The reachable set is coarse: the PLL's phase detector needs
        -- FCLKIN/(IDIV+1) >= 3 MHz, so with a 27 MHz input only IDIV+1 <= 9 is
        -- legal, and the frequencies just above 27 are 30.000, 30.375, 30.857,
        -- 31.5 ... 29.25 was tried first and rejected outright (PA2078: PFD
        -- 2.25 MHz).
        -- Everything time-derived below follows from this one number, which is
        -- the whole reason the clock can be changed at all: BAUD_DIV and
        -- TICK_DIV recompute, so the console stays at 57600 and the OS tick at
        -- 50 Hz. The split I/D cache is what makes this reachable -- it closes
        -- at 29.32 MHz where the unified cache closed at 27.14, because
        -- single-ported arrays take the collision and forwarding logic off the
        -- critical path.
        CLK_HZ       : integer := 30857142;
        SD_CLK_DIV   : integer := 64;        -- SPI = clk/(2*DIV)
        BOOT_SECTORS : integer := 8;
        DISK_4KB     : integer := 197;
        DISK1_4KB    : integer := 5210;
        RTC_YEAR     : integer := 2017;      -- Time.pack rejects anything later
        RTC_MONTH    : integer := 7;
        RTC_DAY      : integer := 27;
        -- Hold the CPU after reset so a capture can be opened before the board
        -- speaks.
        --
        -- WAS 15 SECONDS, AND THAT WAS THE WHOLE "SLOW BOOT". The machine
        -- itself starts in ~2-3 s (sizing 7.9 MB plus the OS load off SD); the
        -- other fifteen were this hold, waiting out a HOST problem -- the
        -- ModemManager probe that follows FT2232 re-enumeration and silently
        -- leaves the host reading at the wrong divisor. Paying for that on the
        -- board, on every power-up, forever, was the wrong place to fix it:
        -- console.py now FORCES the divisor itself (a real speed change, since
        -- re-applying the same value is a no-op to ftdi_sio) every 2 s until
        -- the first byte arrives, and takes flock so a second reader cannot
        -- steal the stream either.
        --
        -- BACK TO 15, THE ONLY VALUE WITH A PROVEN TRACK RECORD.
        --
        -- I changed this three times in one session on reasoning rather than
        -- evidence -- 15 -> 2 -> 0 -> 2 -> 15 -- and each step was defended
        -- with a story about what the hold "must" be doing. At 2 the board
        -- booted sometimes and hung others; at 0 it was silent. Only 15 has
        -- ever run a full session: login, kc, dry, native compiles.
        --
        -- What the hold actually protects is STILL NOT KNOWN. Two candidates,
        -- neither tested:
        --   * boot_done asserts on the last DMA ACK, which is not the same as
        --     the boot sectors being READABLE -- psram_controller
        --     write-combines into a burst buffer, so a CPU released too early
        --     could fetch a line not yet written back. (Weak: a flush is
        --     microseconds, which does not explain 2 s failing.)
        --   * something in PSRAM calibration or PLL settling that mem_ready
        --     and the LOCK outputs report before it is truly stable.
        --
        -- DO NOT lower this again without an instrument that can see a board
        -- that booted and later HUNG. The current LEDs cannot: tx_seen and
        -- disk_seen are latched, so they stay lit from boot and look identical
        -- whether the machine is running or dead. That blind spot is why this
        -- kept being misread as a console bug.
        BOOT_DELAY_S : integer := 15;
        -- Top of RAM in 64K-word blocks. 31 = 0x1F0000 = 7.75 MB, the hardware
        -- value; see RAM_TOP below for why it must be a 64K multiple.
        --
        -- It is a GENERIC purely so simulation can shrink it. memory_top()
        -- writes and reads back every word below this, and at 27 MHz that is
        -- ~2.4 SIMULATED SECONDS before the booter says anything at all -- days
        -- of GHDL. Sizing 512 KB instead takes ~156 ms (the figure the
        -- OneChipBook sim measured), which puts the console message, the disk
        -- load and "Loaded OK" inside a run that finishes in minutes. The CPU,
        -- the cache and the PSRAM path are identical either way; only how much
        -- memory the OS is told it has changes.
        RAM_TOP_BLK  : integer := 31
    );
    port (
        clk_27mhz : in    std_logic;
        btn_reset : in    std_logic;                    -- active low
        led       : out   std_logic_vector(5 downto 0); -- active low
        uart_txd  : out   std_logic;
        uart_rxd  : in    std_logic;
        -- TF card, SPI mode
        sd_clk    : out   std_logic;
        sd_mosi   : out   std_logic;
        sd_cs     : out   std_logic;
        sd_miso   : in    std_logic;
        -- embedded PSRAM
        O_psram_ck      : out   std_logic_vector(1 downto 0);
        O_psram_ck_n    : out   std_logic_vector(1 downto 0);
        O_psram_cs_n    : out   std_logic_vector(1 downto 0);
        O_psram_reset_n : out   std_logic_vector(1 downto 0);
        IO_psram_dq     : inout std_logic_vector(15 downto 0);
        IO_psram_rwds   : inout std_logic_vector(1 downto 0)
    );
end TangNano9K;

architecture Behaviour of TangNano9K is

    constant ADDR_BITS : integer := 21;                 -- Kronos WORD address
    constant TICK_DIV  : integer := CLK_HZ / 50;        -- OS 50 Hz tick
    constant BAUD_DIV  : integer := CLK_HZ / 57600;     -- 469 at 27 MHz

    -- Top of RAM the OS may use. memory_top() sizes RAM by writing a block top
    -- and reading it back, so there must be at least one page above this that
    -- is neither RAM nor the I/O page or the probe never terminates -- and it
    -- must be a 64K-word multiple because memory_top fills a 64K block first.
    -- 0x1F0000 = 2,031,616 words = 7.75 MB, leaving 0x1F0000..0x1FEFFF dead and
    -- the I/O page at 0x1FF000 (rg_io = 0xFFFFF000 truncated to 21 bits).
    constant RAM_TOP : std_logic_vector(ADDR_BITS-1 downto 0) :=
        conv_std_logic_vector(RAM_TOP_BLK * 65536, ADDR_BITS);

    signal clk, reset, cpu_reset : std_logic;
    signal rst_sync : std_logic_vector(3 downto 0) := (others => '1');

    signal cpu_adr   : std_logic_vector(ADDR_BITS-1 downto 0);
    signal cpu_dat_i, cpu_dat_o : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_stb, cpu_cyc, cpu_ack, cpu_err, cpu_lock : std_logic;
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq  : std_logic_vector(3 downto 0);

    signal sel_iopage, sel_disk, sel_dl11, sel_legacy, sel_oor : std_logic;
    signal cpu_stb_mem : std_logic;
    signal io_ack, oor_ack : std_logic := '0';
    signal io_rdata  : std_logic_vector(31 downto 0);

    signal mem_adr   : std_logic_vector(ADDR_BITS-1 downto 0);
    signal mem_dat_i, mem_dat_o : std_logic_vector(31 downto 0);
    signal mem_we, mem_stb, mem_cyc, mem_ack, mem_ready : std_logic;
    signal granted_dma : std_logic := '0';

    signal dma_adr   : std_logic_vector(22 downto 0);
    signal dma_dat   : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, dma_ack : std_logic;
    signal boot_done, boot_fail, disk_busy : std_logic;
    -- DIAGNOSTIC LATCHES. dl11_tx_stb is one clock per transmitted byte -- about
    -- 32 ns in the 174 us a byte takes at 57600 baud, a 0.02% duty cycle. As an
    -- LED that is not dim, it is INVISIBLE, so "LED4 dark" was being read as
    -- "the board never spoke" when it cannot show that either way. Latch it
    -- instead: once set, it stays set, and the lamp answers the actual question
    -- -- has the CPU ever reached the console? Same for the first disk request.
    signal tx_seen, disk_seen : std_logic := '0';
    signal dsk_rdata : std_logic_vector(31 downto 0);

    signal dl11_rdata : std_logic_vector(31 downto 0);
    signal dl11_rx_irq, dl11_tx_irq, dl11_tx_idle, dl11_tx_ack : std_logic;
    signal dl11_tx_byte : std_logic_vector(7 downto 0);
    signal dl11_tx_stb, dl11_rx_ien, dl11_rbuf_rd : std_logic;

    component rPLL
        generic (
            FCLKIN : string := "100.0"; DEVICE : string := "GW1N-4";
            DYN_IDIV_SEL : string := "false"; IDIV_SEL : integer := 0;
            DYN_FBDIV_SEL : string := "false"; FBDIV_SEL : integer := 0;
            DYN_ODIV_SEL : string := "false"; ODIV_SEL : integer := 8;
            PSDA_SEL : string := "0000"; DYN_DA_EN : string := "false";
            DUTYDA_SEL : string := "1000";
            CLKOUT_FT_DIR : bit := '1'; CLKOUTP_FT_DIR : bit := '1';
            CLKOUT_DLY_STEP : integer := 0; CLKOUTP_DLY_STEP : integer := 0;
            CLKOUTD3_SRC : string := "CLKOUT"; CLKFB_SEL : string := "internal";
            CLKOUT_BYPASS : string := "false"; CLKOUTP_BYPASS : string := "false";
            CLKOUTD_BYPASS : string := "false"; CLKOUTD_SRC : string := "CLKOUT";
            DYN_SDIV_SEL : integer := 2);
        port (
            CLKIN : in std_logic; CLKFB : in std_logic := '0';
            IDSEL, FBDSEL, ODSEL : in std_logic_vector(5 downto 0);
            RESET : in std_logic := '0'; RESET_P : in std_logic := '0';
            PSDA, FDLY, DUTYDA : in std_logic_vector(3 downto 0);
            LOCK, CLKOUT, CLKOUTD, CLKOUTP, CLKOUTD3 : out std_logic);
    end component;

    signal memory_clk, pll_lock : std_logic;
    signal cpu_clk, cpu_pll_lock : std_logic;

    -- OneChipBook holds the disk controller in reset until the memory
    -- controller is ready (disk_reset <= reset or not sdc_ready). Without it
    -- the boot DMA can start before the PSRAM has calibrated.
    signal disk_reset : std_logic;
    signal hold_cpu : std_logic := '1';
    -- "+ 1" so BOOT_DELAY_S = 0 cannot produce `range 0 to 0`: a degenerate
    -- single-value range whose increment below is out of bounds. Defensive --
    -- 0 is not a supported setting (see BOOT_DELAY_S), but it must not be
    -- silently mis-synthesised if someone tries it.
    signal hold_ctr : integer range 0 to CLK_HZ * BOOT_DELAY_S + 1 := 0;
    signal disk_stb, dl11_stb : std_logic;

    signal tick : std_logic := '0';
    signal tick_ctr : integer range 0 to TICK_DIV-1 := 0;

begin

    clk <= cpu_clk;

    -- CPU clock PLL: 27 * (9+1)/(8+1) = 30.0 MHz, VCO 480 MHz (400-1200 is
    -- the legal range) and PFD 3.0 MHz (3 MHz is the minimum). Separate from
    -- the memory PLL because that one is fixed at 166 MHz by the PSRAM IP; the
    -- device has two.
    cpu_pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW1NR-9C",
                     -- 27 * 8/7 = 30.857 MHz, PFD 3.857 MHz, VCO 494 MHz.
                     -- This is the CEILING with the current critical path:
                     -- 31.5 MHz was built and MISSED (29.95 achieved against
                     -- 31.50 required). The reachable set is coarse -- the PLL
                     -- phase detector needs FCLKIN/(IDIV+1) >= 3 MHz, so from
                     -- 27 MHz the steps are 30.000, 30.375, 30.857, 31.5 ...
                     IDIV_SEL => 6, FBDIV_SEL => 7, ODIV_SEL => 16)
        port map (CLKIN => clk_27mhz, CLKFB => '0',
                  IDSEL => "111111", FBDSEL => "111111", ODSEL => "111111",
                  RESET => '0', RESET_P => '0',
                  PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                  LOCK => cpu_pll_lock, CLKOUT => cpu_clk,
                  CLKOUTD => open, CLKOUTP => open, CLKOUTD3 => open);

    -- The PSRAM IP needs its own ~166 MHz memory clock; its user side then runs
    -- at half that. Wiring memory_clk to the 27 MHz oscillator -- which the fit
    -- probe did, because there it only had to synthesise -- would run the
    -- device at 13.5 MHz and it would simply never calibrate.
    -- 27 * 43 / 7 = 165.857 MHz, the closest to the W955D8MBYA -6 grade's
    -- 166 MHz ceiling without exceeding it. VCO = 165.857 * 4 = 663.4 MHz.
    pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW1NR-9C",
                     IDIV_SEL => 6, FBDIV_SEL => 42, ODIV_SEL => 4)
        port map (CLKIN => clk_27mhz, CLKFB => '0', RESET => '0', RESET_P => '0',
                  IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
                  PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                  LOCK => pll_lock, CLKOUT => memory_clk,
                  CLKOUTD => open, CLKOUTP => open, CLKOUTD3 => open);

    -- Hold reset until the synchroniser fills, so the CPU never sees a partial
    -- reset release on a metastable button edge.
    process (clk)
    begin
        if rising_edge(clk) then
            rst_sync <= rst_sync(2 downto 0) & btn_reset;
        end if;
    end process;
    reset <= not rst_sync(3);

    -- The CPU stays in reset until the boot sector is in memory AND the PSRAM
    -- has calibrated. Releasing it earlier would run it against a memory that
    -- is not answering yet.
    --
    -- ...and then for BOOT_DELAY_S seconds more. The boot chain prints its
    -- first line once and, at present, halts -- so every observation depends on
    -- having a capture already open in a window we kept missing. One capture
    -- caught "7936KB memory"; the empty ones that followed were a halted board
    -- with nothing left to say, which I mistook for intermittency and spent a
    -- build chasing as a timing problem. Holding the CPU for a few seconds
    -- makes the window impossible to miss: flash, start the capture, THEN the
    -- machine runs.
    cpu_reset <= reset or (not boot_done) or (not mem_ready)
                 or (not pll_lock) or (not cpu_pll_lock) or hold_cpu;

    hold : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                hold_ctr <= 0;
                hold_cpu <= '1';
            elsif hold_ctr >= CLK_HZ * BOOT_DELAY_S then
                -- >= and not = ..-1, so that BOOT_DELAY_S = 0 releases
                -- immediately instead of comparing against -1 and holding the
                -- CPU forever. Simulation sets 0; only hardware wants the hold.
                hold_cpu <= '0';
            else
                hold_ctr <= hold_ctr + 1;
            end if;
        end if;
    end process;

    cpu : entity work.Kronos
        generic map (address_size => ADDR_BITS)
        port map (
            rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => cpu_ireq, clk_i => clk, rst_i => cpu_reset,
            adr_o => cpu_adr, dat_i => cpu_dat_i, dat_o => cpu_dat_o,
            we_o => cpu_we, stb_o => cpu_stb, cyc_o => cpu_cyc,
            ack_i => cpu_ack, err_i => cpu_err, lock_o => cpu_lock);

    -- ------------------------------------------------ interrupts
    -- Console input is INTERRUPT-driven in this OS: with ireq tied off the
    -- login prompt ignores the keyboard entirely. Line 0 is level and clears
    -- when the OS reads RBUF; line 1 is latched in Decode and wants a pulse.
    -- Microcode maps line 0 -> trap 0x0C (the Kronos-3 console number, not the
    -- 5.0 "RS232" 0x10) and line 1 -> trap 0x01.
    cpu_ireq(0) <= dl11_rx_irq;
    cpu_ireq(1) <= tick;
    cpu_ireq(2) <= '0';
    cpu_ireq(3) <= '0';

    process (clk)
    begin
        if rising_edge(clk) then
            tick <= '0';
            if reset = '1' then
                tick_ctr <= 0;
            elsif tick_ctr = TICK_DIV-1 then
                tick_ctr <= 0;
                tick     <= '1';
            else
                tick_ctr <= tick_ctr + 1;
            end if;
        end if;
    end process;

    -- ------------------------------------------------ I/O page decode
    -- Carried over from OneChipBook, narrowed 23 -> 21 bits. The I/O page moves
    -- from 0x7FF000 to 0x1FF000 for free: it is rg_io = 0xFFFFF000 truncated to
    -- address_size, so it always rides the top of the space.
    sel_iopage <= '1' when cpu_adr(ADDR_BITS-1 downto 12) = "111111111" else '0';
    sel_disk   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 3) = "000000010" else '0';
    sel_dl11   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 2) = "1111101110" else '0';
    sel_legacy <= '1' when sel_iopage = '1' and cpu_adr(11 downto 0) = X"000" else '0';

    -- Out of range (>= RAM_TOP, not I/O): reads 0, writes dropped, one-cycle
    -- ack. This is what lets memory_top() find the top of RAM -- the PSRAM
    -- physically backs more than RAM_TOP, so without this the probe never
    -- terminates. It is also why cpu_err stays low: driving err raises a
    -- hardware memory-fault trap, and during early boot interrupt 3 is masked
    -- and its handler is not set up, so the trap derails the CPU instead.
    sel_oor <= '1' when cpu_cyc = '1' and cpu_stb = '1' and sel_iopage = '0'
                        and cpu_adr >= RAM_TOP else '0';
    cpu_stb_mem <= cpu_cyc and cpu_stb and not sel_iopage and not sel_oor;

    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                io_ack <= '0'; oor_ack <= '0';
            else
                io_ack  <= sel_iopage and cpu_cyc and cpu_stb and not io_ack;
                oor_ack <= sel_oor    and cpu_cyc and cpu_stb and not oor_ack;
            end if;
        end if;
    end process;

    io_rdata <= dsk_rdata   when sel_disk = '1'   else
                dl11_rdata  when sel_dl11 = '1'   else
                X"00000001" when sel_legacy = '1' else
                (others => '0');

    cpu_dat_i <= (others => '0') when sel_oor = '1'    else
                 io_rdata        when sel_iopage = '1' else
                 mem_dat_o;
    cpu_ack   <= oor_ack when sel_oor = '1'    else
                 io_ack  when sel_iopage = '1' else
                 (mem_ack and not granted_dma);
    cpu_err   <= '0';

    -- ------------------------------------------------ memory arbiter
    -- Disk DMA gets the bus only between CPU transactions; one word per grant.
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                granted_dma <= '0';
            elsif granted_dma = '1' then
                if mem_ack = '1' then granted_dma <= '0'; end if;
            elsif dma_stb = '1' and cpu_stb_mem = '0' then
                granted_dma <= '1';
            end if;
        end if;
    end process;

    mem_adr   <= dma_adr(ADDR_BITS-1 downto 0) when granted_dma = '1' else cpu_adr;
    mem_dat_i <= dma_dat when granted_dma = '1' else cpu_dat_o;
    mem_we    <= dma_we  when granted_dma = '1' else cpu_we;
    mem_stb   <= dma_stb when granted_dma = '1' else cpu_stb_mem;
    mem_cyc   <= dma_stb when granted_dma = '1' else cpu_stb_mem;
    dma_ack   <= mem_ack and granted_dma;

    mem : entity work.psram_controller
        -- BUF_ENTRIES stays at 2 for now. Four entries is worth real time on
        -- the dhrystone trace, but it pushed CLS to 94% and cost the FAST
        -- build its ps_clk closure (82.45 against 82.926 required) -- and the
        -- slow build that would have absorbed it emits corrupt data on
        -- hardware, because the PSRAM IP is generated for a 166 MHz memory
        -- clock and the slow variant runs it at 120. So: take the 8 KB cache
        -- (1.60x on its own, and it closes timing at full speed) and leave the
        -- buffer until either the IP is regenerated for 120 MHz or the
        -- burst-buffer critical path is pipelined.
        generic map (ADDR_BITS => ADDR_BITS, BUF_ENTRIES => 2,
                     -- BURST SIZE: 8 = 32 B (src/psram_ip), 16 = 64 B
                     -- (src/psram_ip2). Both are generated, both pass the full
                     -- test suite, and switching is three lines: this generic,
                     -- the .v path in kronos9k.tcl, and sim/psram_cfg.vhdl.
                     --
                     -- Measured on the real boot trace with per-size costs:
                     --            32 B     64 B
                     --   perf     3.58x    4.11x   vs the OneChipBook
                     --   logic    7,372    7,472
                     --   CLS      3,925    4,017
                     --   clk_27   28.378   27.242  MHz achieved, 27.0 required
                     --
                     -- 64 B is faster and it is what the phase-2 analysis
                     -- argued for -- but it leaves the CPU clock 0.9% of margin,
                     -- and phase 1 measured the placer swinging +-10 MHz on
                     -- identical source. Staying at 32 B until the machine
                     -- BOOTS: debugging a design that does not work on a build
                     -- that might also be marginal is a bad trade for 1.15x.
                     -- Revisit after reclaiming logic from sd_disk_controller
                     -- (2,144 LC, 1,252 registers, zero memory bits).
                     WORDS_BURST => 8)
        port map (
            clk => clk, reset => reset,
            memory_clk => memory_clk, pll_lock => pll_lock,
            wb_adr => mem_adr, wb_dat_i => mem_dat_i, wb_dat_o => mem_dat_o,
            wb_we => mem_we, wb_stb => mem_stb, wb_cyc => mem_cyc,
            wb_ack => mem_ack, ready => mem_ready,
            stat_req => open, stat_hit => open,
            O_psram_ck => O_psram_ck, O_psram_ck_n => O_psram_ck_n,
            O_psram_cs_n => O_psram_cs_n, O_psram_reset_n => O_psram_reset_n,
            IO_psram_dq => IO_psram_dq, IO_psram_rwds => IO_psram_rwds);

    -- ------------------------------------------------ disk
    disk_reset <= reset or (not mem_ready) or (not pll_lock);
    -- Named signals rather than expressions in the port maps: VHDL-93 forbids
    -- the latter (GowinSynthesis accepted them, GHDL correctly did not), and
    -- OneChipBook uses exactly these two names.
    disk_stb   <= sel_disk and cpu_cyc and cpu_stb and not io_ack;
    dl11_stb   <= sel_dl11 and cpu_cyc and cpu_stb and not io_ack;

    disk : entity work.sd_disk_controller
        generic map (CLK_DIV => SD_CLK_DIV, BOOT_SECTORS => BOOT_SECTORS,
                     DISK_4KB => DISK_4KB, DISK1_4KB => DISK1_4KB,
                     CLK_HZ => CLK_HZ, RTC_YEAR => RTC_YEAR,
                     RTC_MONTH => RTC_MONTH, RTC_DAY => RTC_DAY)
        port map (
            clk => clk, reset => disk_reset,
            reg_adr => cpu_adr(2 downto 0), reg_dat_i => cpu_dat_o,
            reg_dat_o => dsk_rdata,
            reg_stb => disk_stb,
            reg_we => cpu_we,
            dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
            dma_we => dma_we, dma_ack => dma_ack,
            boot_done => boot_done, boot_fail => boot_fail, busy_o => disk_busy,
            sd_clk => sd_clk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    -- ------------------------------------------------ console
    console : entity work.dl11_console
        generic map (BAUD_DIV => BAUD_DIV)
        port map (
            clk => clk, reset => reset,
            reg_adr => cpu_adr(1 downto 0), reg_dat_i => cpu_dat_o,
            reg_dat_o => dl11_rdata,
            reg_stb => dl11_stb,
            reg_we => cpu_we,
            rx_irq => dl11_rx_irq, tx_irq => dl11_tx_irq,
            uart_txd => uart_txd, uart_rxd => uart_rxd,
            tx_idle => dl11_tx_idle, tx_inj_ack => dl11_tx_ack,
            tx_byte => dl11_tx_byte, tx_strobe => dl11_tx_stb,
            dbg_rx_ien => dl11_rx_ien, dbg_rbuf_rd => dl11_rbuf_rd);

    -- ------------------------------------------------ LEDs (active low)
    -- The board's only other instrument. Keep them meaning the same things the
    -- soak test used, so a dark board is still diagnosable without a terminal.
    -- ALL SIX are active low, so every one of these must be inverted. led(2)
    -- and led(5) were not, which would have lit the FAILURE lamp whenever there
    -- was no failure -- a lying instrument during bring-up, which this project
    -- has already paid for once (onechipbook-uart-pinout: the probe that
    -- suppressed the bug it was measuring).
    -- Latch the two events that were previously shown as invisible strobes.
    diag : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                tx_seen   <= '0';
                disk_seen <= '0';
            else
                if dl11_tx_stb = '1' then tx_seen   <= '1'; end if;
                if disk_busy   = '1' then disk_seen <= '1'; end if;
            end if;
        end if;
    end process;

    led(0) <= not mem_ready;      -- lit: PSRAM calibrated
    led(1) <= not boot_done;      -- lit: boot sector loaded from the card
    led(2) <= not boot_fail;      -- lit: card init or read FAILED
    led(3) <= not disk_seen;      -- LATCHED lit: the CPU has issued a disk op
    led(4) <= not cpu_reset;      -- lit: THE CPU IS HELD IN RESET (not running)
    led(5) <= not tx_seen;        -- LATCHED lit: a console byte has been SENT
    --
    -- WHY THESE SIX: a silent board has exactly four possible explanations and
    -- this set separates them without a single guess. Read LED4 first.
    --
    --   LED4 lit                     -> the CPU never started. The hold is
    --                                   cpu_pll_lock / mem_ready / boot_done /
    --                                   BOOT_DELAY_S -- not the card, not the OS.
    --   LED4 dark + LED5 lit         -> the CPU RAN and DID transmit. The fault
    --                                   is then on the host side (port, baud,
    --                                   cable), not on the board at all.
    --   LED4 dark + LED5 dark + LED3 lit  -> ran, reached the disk, never spoke.
    --   LED4 dark + LED5/LED3 dark   -> ran and got stuck before any I/O.
    --
    -- cpu_halted lost its lamp to make room; it is recoverable from LED3/LED5
    -- and was never the ambiguous case. The old LED4 (dl11_tx_stb, unlatched)
    -- could not have lit for a human eye and must not be read as evidence.

end architecture Behaviour;
