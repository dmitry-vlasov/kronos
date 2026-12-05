library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- ============================================================================
-- Kronos on the Tang Nano 20K, with the 8 MB in-package SDRAM as system memory.
--
-- This is the Tang Nano 9K machine (branch tang-nano-9k-psram,
-- vm/vhdl/tang_nano_9k/src/TangNano9K.vhdl, 22,831 dhrystones on silicon) with
-- one substitution:
--
--   psram_controller -> sdram20k   (the GW2AR-18's 2M x 32 SDRAM: one Kronos
--                                   word per column, open rows, no IP core)
--
-- and the board's facts:
--
--   * The 20K sits on the OneChipBook's internal-slot carrier with its buttons
--     and LEDs facing the carrier (doc/BUS.md 5b), so the reset is POWER-ON
--     only and the UART (the BL616's second interface, pins 69/70) is the only
--     output. The LEDs are kept, with the 9K's meanings, for a bench board.
--   * The address map was the 9K's exactly (8 MB = 21-bit word addresses,
--     the I/O page at 0x1FF000) until 2026-11-24, when the IGD480 mode
--     (GPU.md 13, step 2) needed the planes at their original 1F8000h-1FFFFFh,
--     under the I/O page: the word address is 22 bits now, so rg_io =
--     FFFFF000h truncates to 0x3FF000 and the whole SDRAM is addressable.
--     Nothing above 0x200000 but the I/O page and the bus window answers;
--     the split-cache generator's non-cacheable gate takes its width from
--     the CPU's address_size, every OS-visible constant carries over.
--   * It is NODE 1 of the interprocessor bus (doc/BUS.md), the card side of
--     the same kbus_node the host runs as node 0, with the host's register
--     map: registers at I/O words 0E0h-0E8h, the payload window at 7F4000h --
--     which this 22-bit machine sees as 0x3FF0E0 and 0x3F4000, inside its own
--     I/O page and the empty space above the SDRAM (0x1FF0E0 and 0x1F4000 at
--     21 bits). So the host's kbusd binary drives this node unchanged.
--   * kbus_alive gates EVERYTHING: until the host's BCLK runs, the node is
--     held in reset and every bus pin is high-Z (a card driving an unpowered
--     host half-powers it -- seen 2026-10-24). Meanwhile the CPU still gets
--     an answer: reads 0, a one-cycle ack, so kbusd reports "no bus node"
--     instead of hanging the machine on a node that never acks.
--
-- The I/O decode, the CPU/DMA arbiter and the interrupt wiring are carried over
-- VERBATIM from the 9K top, which carried them verbatim from OneChipBook.vhdl:
-- debugged on silicon twice, not re-derived.
-- ============================================================================

entity TangNano20K is
    generic (
        -- Every time-derived constant follows from this: the UART divisor,
        -- the OS's 50 Hz tick, the SD controller's watchdog and every SDRAM
        -- timing (sdram20k converts nanoseconds with it).
        -- 27 MHz * 17 / 9 = 51.000 MHz since 2026-11-29 evening (Fmax 57.0 at
        -- this constraint; 95 min of DOOM + idle on silicon, identical). The
        -- OLD core stopped at 54.0/57.86 within minutes (ROADMAP dir 4); the
        -- direction-8 core runs both, and THE FLASH is 57.86 (build.sh
        -- CLK_MHZ=58 TAKE=1 BURST=1 OC_PER=16.3 DLINE=1 WBUF=1). Also,
        -- nothing between 51.0 and 54.0 can be made from 27 MHz (the phase
        -- detector, 27 / (IDIV+1), must stay >= 3 MHz). Before: 27 * 13 / 7 =
        -- 50.143 (build.sh CLK_MHZ=50, 2026-11-29), 27 * 12 / 7 = 46.286 from
        -- 2026-11-27 (CLK_MHZ=46), 27 * 8 / 7 = 30.857 (CLK_MHZ=30, the 9K's).
        CLK_HZ       : integer := 51000000;
        PLL_IDIV     : integer := 8;         -- CLK = 27 * (FBDIV+1) / (IDIV+1)
        PLL_FBDIV    : integer := 16;
        PLL_ODIV     : integer := 16;        -- VCO = CLK * ODIV = 816 MHz (500..1250)
        -- The SDRAM interface's two timing knobs (2026-11-27, the 46 MHz work):
        -- the device clock's phase (CLKOUTP, PSDA_SEL x 22.5 degrees behind
        -- CLKOUT; "1000" = 180, see sdram20k's CLOCKING note) and the read
        -- capture's extra cycles (sdram20k CAP_ADJ). The SiP SDRAM's pins have
        -- no I/O registers, so the fabric routing (~5-9 ns, the timing report
        -- with build.sh SDRAM_IO=1) is part of the window; GHDL's ideal model
        -- cannot judge these two -- the board does.
        -- 46 MHz needs CAP_ADJ 1 (0 fails on silicon); phase 270 degrees, the
        -- one validated by DOOM's trace (every phase booted with CAP_ADJ 1).
        -- 50 MHz (2026-11-29), CAP_ADJ 1, the phase swept on silicon in 45-
        -- degree steps (boot, dry, ~100 s of demo1 against the host): 0, 45
        -- and 90 do not boot; 135..315 all pass -> 225 degrees, the middle.
        -- 51 MHz keeps 225 degrees (not swept again: the 95-min soak ran on it).
        SDRAM_PSDA    : string  := "1010";
        SDRAM_CAP_ADJ : integer := 1;
        SD_CLK_DIV   : integer := 64;        -- SPI = clk/(2*DIV) during init: AT LEAST this (SD_DIV)
        BOOT_SECTORS : integer := 8;
        DISK_4KB     : integer := 197;
        DISK1_4KB    : integer := 5210;
        -- Hold the CPU after configuration so a console opened right after
        -- `openFPGALoader` sees the first line. An OBSERVATION AID, nothing
        -- more: the 9K's notorious 15 s hold turned out to be covering the SD
        -- N_RC bug (fixed in sd_reader, f511645), not a memory-system need,
        -- and this board has no PSRAM burst buffer to flush. Simulation sets 0.
        BOOT_DELAY_S : integer := 3;
        -- Top of RAM in 64K-word blocks (27 = 6912 KB, 31 would be 7.75 MB). A generic only so that
        -- simulation can shrink it (memory_top() writes and reads back all of
        -- RAM before the first console line). MUST MATCH the cache generator's
        -- argument (src/mk_datacache_split.py, run by build.sh).
        RAM_TOP_BLK  : integer := 27;        -- 6912 KB: 1B0000h.. is the GPU's (GPU.md 5), since step 2d
        SDRAM_INIT_US : integer := 200;
        -- the prefetching byte fetcher (src/Fetch.vhdl; direction 8 phase 2
        -- step 1): build.sh FETCH=1, which also builds the PREFETCH=1 cache
        -- the fetcher's port protocol needs -- never set this without it
        PREFETCH     : integer := 0;
        -- the imm8 fuse (step 2, Decode + the fetch unit's second lane):
        -- build.sh FUSE=1 (which implies FETCH=1); needs PREFETCH
        FUSE         : integer := 0;
        -- the branch commits + target hints (step 3, Decode + the fetch
        -- unit's side slot): build.sh TAKE=1 (implies FUSE=1); needs FUSE
        TAKE         : integer := 0;
        WITH_KBUS    : boolean := true;
        KBUS_NODE    : natural := 1;
        KBUS_TX_AW   : natural := 8;         -- 256-word transmit buffer
        KBUS_RX_AW   : natural := 8;         -- 256-word receive buffer
        -- true = NOT the Kronos machine: the CPU and the disk stay in reset and
        -- src/mem_bist.vhdl tests the SDRAM for ever, printing a line per pass
        -- on the console (build.sh MEMTEST=1; ROADMAP direction 4 q. 6)
        MEMTEST      : boolean := false;
        -- the hang report (src/hang_report.vhdl, 2026-11-29): Ctrl-] prints the
        -- CPU's state after disk_report's line. Debug only (build.sh HANG_REPORT=1):
        -- off, the debug ports drive nothing and the image is the shipped one
        HANG_REPORT  : boolean := false;
        -- PERF_SPLIT (build.sh PERF_SPLIT=1, 2026-12-03): perf_ctr banks 2/3, the stall
        -- split (src/perf_ctr.vhdl). Off = the events are constant '0' and vanish.
        PERF_SPLIT   : boolean := false;
        -- SIM ONLY (run_boot_sim.sh TRI=1): print every dispatched
        -- instruction's PC and opcode between TRI_FROM/TRI_TO (ms of sim
        -- time) -- "TRI <pc> <op>" lines on stdout, for diffing two cores'
        -- executed streams (direction 8). Synthesis ignores all three.
        TRACE_INSTR  : boolean := false;
        TRI_FROM_MS  : integer := 0;
        TRI_TO_MS    : integer := 0;
        -- bisection knob (build.sh WRFAKE=1): disk writes are consumed, not done
        WRITE_FAKE   : boolean := false;
        -- The video return path (doc/GPU.md, step 2c): the OneChipBook's text
        -- console lives here, fed over CON_TX, and goes back to the host as
        -- palette indexes with a 64.8 MHz pixel clock from the second PLL.
        -- It is independent of the CPU and the bus (own clock, own reset).
        -- false = the pads stay quiet and nothing is built.
        WITH_VIDEO   : boolean := true
    );
    port (
        clk_27mhz : in    std_logic;
        -- (the six LEDs are gone: their pads 15-20 carry VD0-5 of the video
        -- return path since 2026-11-22, and they faced the carrier anyway)
        -- the video return path to the host (GPU.md 10 / CARRIER-WIRING.md)
        vid_pclk  : out   std_logic;                    -- pad 49: the pixel clock, centre-aligned
        vid_hs    : out   std_logic;                    -- 54
        vid_vs    : out   std_logic;                    -- 55
        vid_vd    : out   std_logic_vector(7 downto 0); -- 15 16 17 18 19 20 26 79
        con_rx    : in    std_logic;                    -- 25: CON_TX from the host
        pa_en     : out   std_logic;                    -- 51: the module's amplifier, off
        uart_txd  : out   std_logic;
        uart_rxd  : in    std_logic;
        -- TF card, SPI mode
        sd_clk    : out   std_logic;
        sd_mosi   : out   std_logic;
        sd_cs     : out   std_logic;
        sd_miso   : in    std_logic;
        -- in-package SDRAM. THESE NAMES ARE FIXED: GowinSynthesis binds the
        -- GW2AR's internal SDRAM die by port name; they get no IO_LOC.
        O_sdram_clk   : out   std_logic;
        O_sdram_cke   : out   std_logic;
        O_sdram_cs_n  : out   std_logic;
        O_sdram_cas_n : out   std_logic;
        O_sdram_ras_n : out   std_logic;
        O_sdram_wen_n : out   std_logic;
        O_sdram_dqm   : out   std_logic_vector(3 downto 0);
        O_sdram_addr  : out   std_logic_vector(10 downto 0);
        O_sdram_ba    : out   std_logic_vector(1 downto 0);
        IO_sdram_dq   : inout std_logic_vector(31 downto 0);
        -- the interprocessor bus (doc/BUS.md 5b: the internal-slot carrier)
        bclk      : in    std_logic;
        bd        : inout std_logic_vector(7 downto 0);
        frame_n   : inout std_logic;
        vld_n     : inout std_logic;
        rdy_n     : inout std_logic;
        req_n     : out   std_logic;
        gnt_n     : in    std_logic
    );
end TangNano20K;

architecture Behaviour of TangNano20K is

    constant ADDR_BITS : integer := 22;                 -- Kronos WORD address: 21 bits of SDRAM
                                                        -- + 1 so the I/O page sits above it (GPU.md 13 step 2)
    constant TICK_DIV  : integer := CLK_HZ / 50;        -- OS 50 Hz tick
    constant BAUD_DIV  : integer := CLK_HZ / 57600;
    -- The SD card's initialisation must run at <= 400 kHz; the divider was a
    -- fixed 64 (391.7 kHz at 50.14 MHz, 452 at 57.86): at least SD_CLK_DIV,
    -- more when the clock needs it (2026-11-29). Reads after init use the
    -- reader's own CLK_DIV_FAST.
    function imax2(a, b : integer) return integer is
    begin
        if a > b then return a; else return b; end if;
    end function;
    constant SD_DIV    : integer := imax2(SD_CLK_DIV, (CLK_HZ + 799999) / 800000);

    -- memory_top() sizes RAM by writing a block top and reading it back, so
    -- there must be a page above this that is neither RAM nor the I/O page,
    -- and it must be a 64K-word multiple: the GPU's memory reads 0 until
    -- GPU_WIN opens it. The I/O page is 0x3FF000 (rg_io = 0xFFFFF000 truncated
    -- to 22 bits); 0x200000..0x3FEFFF, above the SDRAM, is dead but for the
    -- bus window.
    -- The pages above the SDRAM, as the CPU truncates them to ADDR_BITS:
    constant IO_PAGE   : std_logic_vector(ADDR_BITS-13 downto 0) := (others => '1');            -- rg_io FFFFF000h
    constant KWIN_PAGE : std_logic_vector(ADDR_BITS-13 downto 0) :=
        conv_std_logic_vector(16#7F4# mod 2 ** (ADDR_BITS-12), ADDR_BITS-12);                   -- the host's 7F4000h
    constant RAM_TOP : std_logic_vector(ADDR_BITS-1 downto 0) :=
        conv_std_logic_vector(RAM_TOP_BLK * 65536, ADDR_BITS);

    signal clk, reset, cpu_reset : std_logic;
    -- power-on reset: the configured fabric starts with this at zero
    signal por_ctr : std_logic_vector(7 downto 0) := (others => '0');

    signal cpu_adr   : std_logic_vector(ADDR_BITS-1 downto 0);
    signal cpu_dat_i, cpu_dat_o : std_logic_vector(31 downto 0);
    signal cpu_we, cpu_stb, cpu_cyc, cpu_ack, cpu_err, cpu_lock : std_logic;
    signal cpu_halted, cpu_idle : std_logic;
    signal cpu_ireq  : std_logic_vector(3 downto 0);

    -- the GPU (doc/GPU.md 5, 6): its registers at I/O page 100h-13Fh, its memory
    -- above RAM_TOP up to the end of the SDRAM (the IGD480 planes end at
    -- 1FFFFFh), its line port into the SDRAM
    constant GPU_TOP_W : natural := 16#200000#;
    constant GPU_TOP : std_logic_vector(ADDR_BITS-1 downto 0) := conv_std_logic_vector(GPU_TOP_W, ADDR_BITS);
    signal sel_gpu, gpu_stb, gpu_irq, gpu_win, in_gpumem, gpu_mem_ok : std_logic;
    signal gpu_rdata : std_logic_vector(31 downto 0);
    signal ln_req, ln_ack, ln_vld, ln_done : std_logic;
    signal ln_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal ln_len : std_logic_vector(7 downto 0);
    signal ln_dat : std_logic_vector(31 downto 0);
    -- the node's DMA path into the GPU's memory (GPU.md 7, step 2d second half):
    -- the hardware-served packet out of kbus_regs, the SDRAM's write port, and
    -- the engine's registers at 0Ch-0Fh of the GPU block
    signal hw_pkt, hw_free : std_logic;
    signal hw_hdr, hw_q : std_logic_vector(31 downto 0);
    signal hw_raddr : std_logic_vector(7 downto 0);
    signal wr_req, wr_vld, wr_ack, wr_rdy, wr_done : std_logic;
    signal wr_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal wr_len : std_logic_vector(7 downto 0);
    signal wr_dat : std_logic_vector(31 downto 0);
    signal wr_msk : std_logic_vector(3 downto 0);
    signal sel_dma, scan_stb, gdma_stb : std_logic;
    signal scan_rdata, dma_rdata : std_logic_vector(31 downto 0);
    -- the sound (GPU.md 8, registers 20h-3Fh): samples ride in the sync pulse
    signal sel_aud, gaud_stb, scan_hs : std_logic;
    signal aud_rdata : std_logic_vector(31 downto 0);
    signal scan_vd : std_logic_vector(7 downto 0);
    -- the blitter (registers 10h-17h): its reads share the line port with the
    -- scanout, its writes the write port with the DMA engine (gpu_arb)
    signal s_ln_req, s_ln_ack, s_ln_vld, s_ln_done : std_logic;
    signal s_ln_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal s_ln_len : std_logic_vector(7 downto 0);
    signal b_ln_req, b_ln_ack, b_ln_vld, b_ln_done : std_logic;
    signal b_ln_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal b_ln_len : std_logic_vector(7 downto 0);
    -- the sound's voices read the line port ahead of the blitter (an inner arbiter)
    signal a_ln_req, a_ln_ack, a_ln_vld, a_ln_done : std_logic;
    signal a_ln_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal a_ln_len : std_logic_vector(7 downto 0);
    signal ab_ln_req, ab_ln_ack, ab_ln_vld, ab_ln_done : std_logic;
    signal ab_ln_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal ab_ln_len : std_logic_vector(7 downto 0);
    signal d_wr_req, d_wr_vld, d_wr_ack, d_wr_rdy, d_wr_done : std_logic;
    signal d_wr_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal d_wr_len : std_logic_vector(7 downto 0);
    signal d_wr_dat : std_logic_vector(31 downto 0);
    signal b_wr_req, b_wr_vld, b_wr_ack, b_wr_rdy, b_wr_done : std_logic;
    signal b_wr_adr : std_logic_vector(ADDR_BITS-1 downto 0);
    signal b_wr_len : std_logic_vector(7 downto 0);
    signal b_wr_dat : std_logic_vector(31 downto 0);
    signal b_wr_msk : std_logic_vector(3 downto 0);
    signal sel_blt, gblt_stb : std_logic;
    signal blt_rdata : std_logic_vector(31 downto 0);
    function hw_mask(v : boolean) return std_logic_vector is
    begin
        if v then return x"0014"; else return x"0000"; end if;      -- channels 2 and 4 served by hardware
    end function;
    constant KBUS_HW : std_logic_vector(15 downto 0) := hw_mask(WITH_VIDEO);
    signal con_hs, con_vs : std_logic;
    signal con_vd : std_logic_vector(7 downto 0);
    -- the IGD480's registers at memory 1F0000h-1F00FFh (igd_regs, GPU.md 13)
    signal sel_igd, igd_stb : std_logic;
    signal igd_ack : std_logic := '0';
    signal igd_rdata, igd_sdat, igd_sq : std_logic_vector(31 downto 0);
    signal igd_vbl, igd_swe : std_logic;

    signal sel_iopage, sel_disk, sel_dl11, sel_legacy, sel_oor : std_logic;
    signal cpu_stb_mem : std_logic;
    signal io_ack, oor_ack : std_logic := '0';
    -- io_rdw: the extra cycle of an I/O READ; io_hold: no strobe after the first
    -- cycle; io_q: the read data from a register (see the ack process)
    signal io_rdw, io_hold : std_logic := '0';
    signal io_rdata, io_q : std_logic_vector(31 downto 0);

    signal mem_adr   : std_logic_vector(ADDR_BITS-1 downto 0);
    signal cpu_bl    : std_logic_vector(1 downto 0);   -- the cache's burst ask
    signal mem_blen  : std_logic_vector(1 downto 0);
    signal mem_dat_i, mem_dat_o : std_logic_vector(31 downto 0);
    signal mem_we, mem_stb, mem_cyc, mem_ack, mem_ready : std_logic;
    signal granted_dma : std_logic := '0';

    signal dma_adr   : std_logic_vector(22 downto 0);
    signal dma_dat   : std_logic_vector(31 downto 0);
    signal dma_stb, dma_we, dma_ack : std_logic;
    signal boot_done, boot_fail, disk_busy : std_logic;
    signal disk_dbg : std_logic_vector(1 downto 0);
    signal dd_st, dd_rst : std_logic_vector(4 downto 0);
    signal dd_ops, dd_fail : std_logic_vector(15 downto 0);
    signal dd_wdn, dd_rrs : std_logic_vector(7 downto 0);
    signal dd_lba : std_logic_vector(31 downto 0);
    signal rep_byte : std_logic_vector(7 downto 0);
    signal rep_stb : std_logic;
    signal dr_byte, mt_byte : std_logic_vector(7 downto 0);
    signal dr_stb, mt_stb : std_logic;
    -- the hang report (2026-11-29, the 54 MHz hang: src/hang_report.vhdl)
    constant HR_NW : integer := 8;
    signal dbg_cpu, dbg_pc : std_logic_vector(31 downto 0);
    signal dbg_dc, sd_dbg  : std_logic_vector(7 downto 0);
    signal hr_byte : std_logic_vector(7 downto 0);
    signal hr_stb, hr_busy, dr_printing : std_logic;
    signal hr_cyc, hr_stall, hr_iage : std_logic_vector(31 downto 0) := (others => '0');
    signal hr_intn  : std_logic_vector(20 downto 0) := (others => '0');
    signal hr_iuadr : std_logic_vector(10 downto 0) := (others => '0');
    signal hr_inent, hr_frozen : std_logic := '0';
    signal hr_live, hr_frz : std_logic_vector(HR_NW * 32 - 1 downto 0) := (others => '0');
    signal mt_adr : std_logic_vector(20 downto 0);
    signal mt_dat : std_logic_vector(31 downto 0);
    signal mt_we, mt_stbm : std_logic;
    -- LATCHED, because the events are one-clock strobes a lamp cannot show
    -- (the 9K's invisible-LED lesson)
    signal tx_seen, disk_seen : std_logic := '0';
    signal dsk_rdata : std_logic_vector(31 downto 0);
    -- the soft clock (src/soft_clock.vhdl): the CPU sets the disk controller's
    -- time of day, which XD.m plants as the OS clock on every disk access
    signal sel_sclk, sclk_stb, sclk_valid : std_logic;
    -- the memory path's performance counters (src/perf_ctr.vhdl, I/O 050h-057h)
    signal sel_perf, perf_stb : std_logic;
    -- the data cache's clean walk (2026-11-30): a store to I/O word 058h
    -- completes once every dirty word is in the SDRAM (the blitter then copies
    -- DOOM's frame out of RAM); a read: 434Ch << 16 + the cleans so far when the
    -- cache has the walk, 0 when it has not
    signal sel_clean, cpu_clean, cpu_clean_ok : std_logic;
    signal clean_cnt : std_logic_vector(15 downto 0) := (others => '0');
    signal perf_rdata : std_logic_vector(31 downto 0);
    signal sd_st_req, sd_st_hit, ev_cpu_rd, ev_cpu_wr, ev_rowmiss : std_logic;
    -- perf_ctr bank 1 (direction 8 phase 0): CPU-path events, registered once
    signal ev_instr, ev_dstall, ev_istall, ev_mispred : std_logic := '0';
    signal ev_draw, ev_stall, ev_draws, mispred1      : std_logic := '0';
    signal dbg_cpu1 : std_logic_vector(31 downto 0) := (others => '0');
    signal dbg_dc1  : std_logic_vector(7 downto 0)  := (others => '0');
    -- perf_ctr banks 2/3 (the stall split, 2026-12-03): the two readinesses and
    -- the class of the executing instruction (the last unstalled dispatch)
    signal dbg_rdy, dbg_rdy1 : std_logic_vector(1 downto 0) := "11";
    signal last_cls : std_logic_vector(2 downto 0) := "000";   -- 1 LJ 2 SJ 3 CL 4 RT 5 SY
    signal ev_dwait, ev_fwait, ev_fw_lj, ev_fw_sj, ev_fw_cl, ev_fw_rt, ev_fw_sy : std_logic := '0';
    signal ev_fw_ev, ev_fw_mem, ev_n_lj, ev_n_sj, ev_n_cl, ev_n_rt, ev_n_sy     : std_logic := '0';
    signal fwait1 : std_logic := '0';
    signal sclk_rdata : std_logic_vector(31 downto 0);
    signal sclk_year  : integer range 0 to 4095;
    signal sclk_month : integer range 0 to 15;
    signal sclk_day   : integer range 0 to 31;
    signal sclk_hour  : integer range 0 to 31;
    signal sclk_min, sclk_sec : integer range 0 to 63;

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

    signal cpu_clk, sdram_clk, pll_lock : std_logic;
    -- video: its own PLL and reset
    signal vclk, vpll_lock : std_logic;
    signal vrst_s : std_logic_vector(3 downto 0) := (others => '1');

    signal disk_reset : std_logic;
    signal hold_cpu : std_logic := '1';
    signal hold_ctr : integer range 0 to CLK_HZ * BOOT_DELAY_S + 1 := 0;
    signal disk_stb, dl11_stb : std_logic;

    -- interprocessor bus
    signal sel_kreg, sel_kwin, sel_kbus : std_logic;
    signal kbus_stb, kbus_ack, kbus_irq, kb_ack, kb_irq : std_logic;
    signal kbus_rdata, kb_rdata : std_logic_vector(31 downto 0);
    signal kb_alive, kb_rst, kb_dead_ack : std_logic := '0';
    signal kb_bd_o : std_logic_vector(7 downto 0);
    signal kb_own, kb_frame_o, kb_vld_o, kb_rdy_o, kb_rdy_oe, kb_req_o : std_logic;
    signal kb_bclk_x, kb_frame_x, kb_vld_x, kb_rdy_x, kb_gnt_x : std_logic;
    signal kb_bd_x : std_logic_vector(7 downto 0);

    signal tick : std_logic := '0';
    signal tick_ctr : integer range 0 to TICK_DIV-1 := 0;

begin

    clk <= cpu_clk;

    -- One PLL, two outputs at the same frequency: CLKOUT runs everything,
    -- CLKOUTP (PSDA_SEL "1000" = 8 x 22.5 = 180 degrees) is the SDRAM's own
    -- clock pin -- see the CLOCKING note in sdram20k.vhdl for why the half-
    -- cycle shift is the whole of the interface timing.
    pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW2AR-18C",
                     IDIV_SEL => PLL_IDIV, FBDIV_SEL => PLL_FBDIV,
                     ODIV_SEL => PLL_ODIV, PSDA_SEL => SDRAM_PSDA,
                     DUTYDA_SEL => "1000")
        port map (CLKIN => clk_27mhz, CLKFB => '0',
                  IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
                  RESET => '0', RESET_P => '0',
                  PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                  LOCK => pll_lock, CLKOUT => cpu_clk,
                  CLKOUTD => open, CLKOUTP => sdram_clk, CLKOUTD3 => open);

    O_sdram_clk <= sdram_clk;

    -- ------------------------------------------------ the video return path
    -- 27 MHz x 12 / 5 = 64.8 MHz; CLKOUTP, the same clock 315 degrees later, is
    -- PCLK on the slot. It was 202.5 (the probe pair's eye centre, 2026-10-26)
    -- until the sound's sweep of 2026-11-30 (GPU.md 8): the host samples HS in an
    -- I/O cell and VD in the palette RAM's address register, and only in the band
    -- 247.5..0 degrees do both land in the same PCLK -- 202.5 lost hundreds of
    -- samples a second, 45 and 90 put the payload a whole clock off. 315 = the
    -- band's middle; build.sh VPSDA= builds another phase.
    g_video : if WITH_VIDEO generate
        vpll : rPLL
            generic map (FCLKIN => "27", DEVICE => "GW2AR-18C",
                         IDIV_SEL => 4, FBDIV_SEL => 11, ODIV_SEL => 16,
                         PSDA_SEL => "1110", DUTYDA_SEL => "1000")   -- 315 degrees, see above
            port map (CLKIN => clk_27mhz, CLKFB => '0',
                      IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
                      RESET => '0', RESET_P => '0',
                      PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                      LOCK => vpll_lock, CLKOUT => vclk,
                      CLKOUTD => open, CLKOUTP => vid_pclk, CLKOUTD3 => open);
        process (vclk)
        begin
            if rising_edge(vclk) then
                vrst_s <= vrst_s(2 downto 0) & (not vpll_lock);
            end if;
        end process;
        vcon : entity work.vid_console
            port map (pclk => vclk, reset => vrst_s(3), rxd => con_rx,
                      hs => con_hs, vs => con_vs, vd => con_vd, frame => open);
        -- the scanout engine: the console or a framebuffer in the SDRAM (step 2d)
        scan : entity work.vid_scan
            generic map (ADDR_BITS => ADDR_BITS)
            port map (clk => clk, reset => reset,
                      reg_adr => cpu_adr(5 downto 0), reg_dat_i => cpu_dat_o, reg_dat_o => scan_rdata,
                      reg_stb => scan_stb, reg_we => cpu_we, irq => gpu_irq, win_open => gpu_win,
                      igd_we => igd_swe, igd_dat => igd_sdat, igd_shift_o => igd_sq, vblank => igd_vbl,
                      ln_req => s_ln_req, ln_adr => s_ln_adr, ln_len => s_ln_len, ln_ack => s_ln_ack,
                      ln_dat => ln_dat, ln_vld => s_ln_vld, ln_done => s_ln_done,
                      pclk => vclk, prst => vrst_s(3), con_hs => con_hs, con_vs => con_vs, con_vd => con_vd,
                      hs => scan_hs, vs => vid_vs, vd => scan_vd);
        vid_hs <= scan_hs;
        -- the sound: a stereo sample in every sync pulse (GPU.md 8, ../gpu/card/gpu_aud.vhdl)
        aud : entity work.gpu_aud
            generic map (ADDR_BITS => ADDR_BITS)
            port map (clk => clk, reset => reset,
                      reg_adr => cpu_adr(4 downto 0), reg_dat_i => cpu_dat_o, reg_dat_o => aud_rdata,
                      reg_stb => gaud_stb, reg_we => cpu_we,
                      ln_req => a_ln_req, ln_adr => a_ln_adr, ln_len => a_ln_len, ln_ack => a_ln_ack,
                      ln_dat => ln_dat, ln_vld => a_ln_vld,
                      pclk => vclk, hs_i => scan_hs, vd_i => scan_vd, vd_o => vid_vd);
        -- the IGD480's registers at memory 1F0000h.. (its 1990 driver's view, GPU.md 13)
        igd : entity work.igd_regs
            port map (clk => clk, reset => reset,
                      adr => cpu_adr(7 downto 0), dat_i => cpu_dat_o, dat_o => igd_rdata, stb => igd_stb, we => cpu_we,
                      vblank => igd_vbl, shift_q => igd_sq, shift_d => igd_sdat, shift_we => igd_swe, pal_changed => open);
        pa_en <= '0';
        -- the node's DMA path: bus channels 2 and 4 straight into the GPU's memory
        sel_dma   <= '1' when cpu_adr(5 downto 2) = "0011" else '0';     -- 0Ch-0Fh of the block
        sel_blt   <= '1' when cpu_adr(5 downto 4) = "01" else '0';       -- 10h-1Fh: the blitter (18h = TXT_CHAR)
        sel_aud   <= cpu_adr(5);                                         -- 20h-3Fh: the sound
        scan_stb  <= gpu_stb and not sel_dma and not sel_blt and not sel_aud;
        gdma_stb  <= gpu_stb and sel_dma;
        gblt_stb  <= gpu_stb and sel_blt;
        gaud_stb  <= gpu_stb and sel_aud;
        gpu_rdata <= dma_rdata when sel_dma = '1' else blt_rdata when sel_blt = '1' else
                     aud_rdata when sel_aud = '1' else scan_rdata;
        dma : entity work.gpu_dma
            generic map (ADDR_BITS => ADDR_BITS, RD_LAT => 1, LO => RAM_TOP_BLK * 65536, HI => GPU_TOP_W)
            port map (clk => clk, reset => kb_rst,
                      reg_adr => cpu_adr(1 downto 0), reg_dat_i => cpu_dat_o, reg_dat_o => dma_rdata,
                      reg_stb => gdma_stb, reg_we => cpu_we,
                      hw_pkt => hw_pkt, hw_hdr => hw_hdr, hw_raddr => hw_raddr, hw_q => hw_q, hw_free => hw_free,
                      wr_req => d_wr_req, wr_adr => d_wr_adr, wr_len => d_wr_len, wr_dat => d_wr_dat, wr_vld => d_wr_vld,
                      wr_ack => d_wr_ack, wr_rdy => d_wr_rdy, wr_done => d_wr_done);
        -- the blitter and the text drawer (GPU.md 6, registers 10h-18h), behind the two arbiters
        blt : entity work.gpu_blt
            generic map (ADDR_BITS => ADDR_BITS, RD_LAT => 1, LO => RAM_TOP_BLK * 65536, HI => GPU_TOP_W)
            port map (clk => clk, reset => reset,
                      reg_adr => cpu_adr(3 downto 0), reg_dat_i => cpu_dat_o, reg_dat_o => blt_rdata,
                      reg_stb => gblt_stb, reg_we => cpu_we,
                      ln_req => b_ln_req, ln_adr => b_ln_adr, ln_len => b_ln_len, ln_ack => b_ln_ack,
                      ln_dat => ln_dat, ln_vld => b_ln_vld, ln_done => b_ln_done,
                      wr_req => b_wr_req, wr_adr => b_wr_adr, wr_len => b_wr_len, wr_dat => b_wr_dat,
                      wr_msk => b_wr_msk, wr_vld => b_wr_vld,
                      wr_ack => b_wr_ack, wr_rdy => b_wr_rdy, wr_done => b_wr_done, busy => open);
        lna : entity work.ln_arb
            generic map (ADDR_BITS => ADDR_BITS)
            port map (clk => clk, reset => reset,
                      a_req => s_ln_req, a_adr => s_ln_adr, a_len => s_ln_len,
                      a_ack => s_ln_ack, a_vld => s_ln_vld, a_done => s_ln_done,
                      b_req => ab_ln_req, b_adr => ab_ln_adr, b_len => ab_ln_len,
                      b_ack => ab_ln_ack, b_vld => ab_ln_vld, b_done => ab_ln_done,
                      m_req => ln_req, m_adr => ln_adr, m_len => ln_len,
                      m_ack => ln_ack, m_vld => ln_vld, m_done => ln_done);
        -- behind the scanout: the sound's voices (one word, ~3 k reads a second
        -- each) ahead of the blitter
        lnb : entity work.ln_arb
            generic map (ADDR_BITS => ADDR_BITS)
            port map (clk => clk, reset => reset,
                      a_req => a_ln_req, a_adr => a_ln_adr, a_len => a_ln_len,
                      a_ack => a_ln_ack, a_vld => a_ln_vld, a_done => a_ln_done,
                      b_req => b_ln_req, b_adr => b_ln_adr, b_len => b_ln_len,
                      b_ack => b_ln_ack, b_vld => b_ln_vld, b_done => b_ln_done,
                      m_req => ab_ln_req, m_adr => ab_ln_adr, m_len => ab_ln_len,
                      m_ack => ab_ln_ack, m_vld => ab_ln_vld, m_done => ab_ln_done);
        wra : entity work.wr_arb
            generic map (ADDR_BITS => ADDR_BITS)
            port map (clk => clk, reset => reset,
                      a_req => d_wr_req, a_adr => d_wr_adr, a_len => d_wr_len, a_dat => d_wr_dat,
                      a_msk => "1111", a_vld => d_wr_vld, a_ack => d_wr_ack, a_rdy => d_wr_rdy, a_done => d_wr_done,
                      b_req => b_wr_req, b_adr => b_wr_adr, b_len => b_wr_len, b_dat => b_wr_dat,
                      b_msk => b_wr_msk, b_vld => b_wr_vld, b_ack => b_wr_ack, b_rdy => b_wr_rdy, b_done => b_wr_done,
                      m_req => wr_req, m_adr => wr_adr, m_len => wr_len, m_dat => wr_dat, m_msk => wr_msk,
                      m_vld => wr_vld, m_ack => wr_ack, m_rdy => wr_rdy, m_done => wr_done);
    end generate;
    g_no_video : if not WITH_VIDEO generate
        vid_pclk <= '0'; vid_hs <= '1'; vid_vs <= '1'; vid_vd <= (others => '0'); pa_en <= '0';
        gpu_rdata <= (others => '0'); gpu_irq <= '0'; gpu_win <= '0'; igd_rdata <= (others => '0');
        ln_req <= '0'; ln_adr <= (others => '0'); ln_len <= (others => '0');
        wr_req <= '0'; wr_vld <= '0'; wr_adr <= (others => '0'); wr_len <= (others => '0'); wr_dat <= (others => '0');
        wr_msk <= "1111";
        hw_raddr <= (others => '0'); hw_free <= '0';
    end generate;

    -- Power-on reset, held until the PLL has locked and 255 clocks more. There
    -- is no reset button within reach on the carrier.
    process (clk)
    begin
        if rising_edge(clk) then
            if pll_lock = '0' then
                por_ctr <= (others => '0');
            elsif por_ctr /= X"FF" then
                por_ctr <= por_ctr + 1;
            end if;
        end if;
    end process;
    reset <= '1' when por_ctr /= X"FF" else '0';

    -- The CPU stays in reset until the boot sector is in memory and the
    -- SDRAM is initialised, then BOOT_DELAY_S more.
    cpu_reset <= '1' when MEMTEST else
                 reset or (not boot_done) or (not mem_ready) or hold_cpu;

    hold : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                hold_ctr <= 0;
                hold_cpu <= '1';
            elsif hold_ctr >= CLK_HZ * BOOT_DELAY_S then
                hold_cpu <= '0';
            else
                hold_ctr <= hold_ctr + 1;
            end if;
        end if;
    end process;

    cpu : entity work.Kronos
        generic map (address_size => ADDR_BITS, PREFETCH => PREFETCH,
                     FUSE => FUSE, TAKE => TAKE)
        port map (
            rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => cpu_ireq, clk_i => clk, rst_i => cpu_reset,
            adr_o => cpu_adr, bl_o => cpu_bl, dat_i => cpu_dat_i, dat_o => cpu_dat_o,
            we_o => cpu_we, stb_o => cpu_stb, cyc_o => cpu_cyc,
            ack_i => cpu_ack, err_i => cpu_err, lock_o => cpu_lock,
            clean_req => cpu_clean, clean_ok => cpu_clean_ok,
            dbg_cpu => dbg_cpu, dbg_pc => dbg_pc, dbg_dc => dbg_dc, dbg_rdy => dbg_rdy);

    -- ------------------------------------------------ interrupts
    -- Line 0 = console receive (level, clears on RBUF read) -> trap 0Ch;
    -- line 1 = the 50 Hz tick (pulse, latched in Decode) -> trap 01h.
    cpu_ireq(0) <= dl11_rx_irq;
    cpu_ireq(1) <= tick;
    cpu_ireq(2) <= gpu_irq;            -- the GPU's vblank (GPU.md 6, IRQ register)
    cpu_ireq(3) <= kbus_irq;           -- the interprocessor bus (trap 13h)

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
    sel_iopage <= '1' when cpu_adr(ADDR_BITS-1 downto 12) = IO_PAGE else '0';
    sel_disk   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 3) = "000000010" else '0';
    sel_dl11   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 2) = "1111101110" else '0';
    sel_sclk   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 3) = "000000110" else '0';   -- 030h-037h
    sel_perf   <= '1' when sel_iopage = '1' and cpu_adr(11 downto 3) = "000001010" else '0';   -- 050h-057h
    sel_legacy <= '1' when sel_iopage = '1' and cpu_adr(11 downto 0) = X"000" else '0';
    sel_clean  <= '1' when sel_iopage = '1' and cpu_adr(11 downto 0) = X"058" else '0';
    -- raised for the whole of a store to it: the cache acts on that store's ack
    cpu_clean  <= sel_clean and cpu_we and cpu_cyc and cpu_stb;
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                clean_cnt <= (others => '0');
            elsif cpu_clean = '1' and io_ack = '1' then
                clean_cnt <= clean_cnt + 1;
            end if;
        end if;
    end process;

    -- Out of range (>= RAM_TOP, not I/O): reads 0, writes dropped, one-cycle
    -- ack -- what lets memory_top() find the top of RAM. cpu_err stays low:
    -- a memory-fault trap during early boot derails the CPU.
    -- THE GPU'S MEMORY (RAM_TOP .. GPU_TOP, GPU.md 5) is the exception: writes
    -- always reach the SDRAM (so a program can draw), reads do too once the
    -- GPU_WIN register is set -- while it is clear they read 0, so the boot-time
    -- probe still stops at RAM_TOP.
    in_gpumem  <= '1' when cpu_adr >= RAM_TOP and cpu_adr < GPU_TOP else '0';
    gpu_mem_ok <= in_gpumem and (cpu_we or gpu_win);
    sel_oor <= '1' when cpu_cyc = '1' and cpu_stb = '1' and sel_iopage = '0'
                        and sel_kwin = '0' and sel_igd = '0' and cpu_adr >= RAM_TOP and gpu_mem_ok = '0' else '0';
    cpu_stb_mem <= cpu_cyc and cpu_stb and not sel_iopage and not sel_oor
                   and not sel_kwin and not sel_igd;

    -- Interprocessor bus, decoded as on the host: 16 registers at I/O words
    -- 0E0h.., and a 4K-word window where every address is the payload register
    -- (one WMV moves a payload) at 7F4000h = 0x3F4000 here, above the SDRAM.
    -- The node makes its own ack (a payload write is HELD until the engine has
    -- taken it), so io_ack must not answer for it.
    sel_kreg <= '1' when WITH_KBUS and sel_iopage = '1' and cpu_adr(11 downto 4) = X"0E" else '0';
    sel_kwin <= '1' when WITH_KBUS and cpu_adr(ADDR_BITS-1 downto 12) = KWIN_PAGE else '0';
    sel_kbus <= sel_kreg or sel_kwin;

    -- the GPU's registers: I/O words 100h-13Fh (GPU.md 6)
    sel_gpu <= '1' when WITH_VIDEO and sel_iopage = '1' and cpu_adr(11 downto 6) = "000100" else '0';
    gpu_stb <= sel_gpu and cpu_cyc and cpu_stb and not io_hold;

    -- the IGD480's registers (GPU.md 13): the memory words 1F0000h-1F00FFh are
    -- registers, not SDRAM, whatever GPU_WIN says -- the 1990 driver reads them
    sel_igd <= '1' when WITH_VIDEO and cpu_adr(ADDR_BITS-1 downto 8) = conv_std_logic_vector(16#1F00#, ADDR_BITS-8) else '0';
    igd_stb <= sel_igd and cpu_cyc and cpu_stb and not igd_ack;

    -- An I/O READ takes one cycle more than a write (since 2026-11-30, the sound):
    -- io_q latches io_rdata at the end of the cycle the CPU used to sample it in,
    -- so it reads the same value, but the decode -> register mux -> CPU path (the
    -- instruction cache's fill RAM at its end) is cut in two: it was the card's
    -- critical path once the sound's registers joined the GPU's mux (Fmax 62.0 ->
    -- 52.3 MHz at 51.0). The strobes see only the first cycle (io_hold).
    io_hold <= io_ack or io_rdw;
    process (clk)
    begin
        if rising_edge(clk) then
            io_q <= io_rdata;
            if reset = '1' then
                io_ack <= '0'; io_rdw <= '0'; oor_ack <= '0'; igd_ack <= '0';
            else
                io_rdw  <= sel_iopage and not sel_kreg and cpu_cyc and cpu_stb and not io_hold and not cpu_we;
                io_ack  <= (sel_iopage and not sel_kreg and cpu_cyc and cpu_stb and not io_hold and cpu_we) or io_rdw;
                oor_ack <= sel_oor    and cpu_cyc and cpu_stb and not oor_ack;
                igd_ack <= sel_igd    and cpu_cyc and cpu_stb and not igd_ack;
            end if;
        end if;
    end process;

    io_rdata <= dsk_rdata   when sel_disk = '1'   else
                sclk_rdata  when sel_sclk = '1'   else
                perf_rdata  when sel_perf = '1'   else
                dl11_rdata  when sel_dl11 = '1'   else
                gpu_rdata   when sel_gpu = '1'    else
                X"00000001" when sel_legacy = '1' else
                X"434C" & clean_cnt when sel_clean = '1' and cpu_clean_ok = '1' else
                (others => '0');

    cpu_dat_i <= (others => '0') when sel_oor = '1'    else
                 kbus_rdata      when sel_kbus = '1'   else
                 io_q            when sel_iopage = '1' else
                 igd_rdata       when sel_igd = '1'    else
                 mem_dat_o;
    cpu_ack   <= oor_ack  when sel_oor = '1'    else
                 kbus_ack when sel_kbus = '1'   else
                 io_ack   when sel_iopage = '1' else
                 igd_ack  when sel_igd = '1'    else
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

    mem_adr   <= ext(mt_adr, ADDR_BITS) when MEMTEST else
                 dma_adr(ADDR_BITS-1 downto 0) when granted_dma = '1' else cpu_adr;
    mem_dat_i <= mt_dat when MEMTEST else
                 dma_dat when granted_dma = '1' else cpu_dat_o;
    mem_we    <= mt_we  when MEMTEST else
                 dma_we  when granted_dma = '1' else cpu_we;
    mem_stb   <= mt_stbm when MEMTEST else
                 dma_stb when granted_dma = '1' else cpu_stb_mem;
    mem_cyc   <= mt_stbm when MEMTEST else
                 dma_stb when granted_dma = '1' else cpu_stb_mem;
    dma_ack   <= mem_ack and granted_dma;
    -- burst reads reach the SDRAM only from the CPU's cache; the disk DMA
    -- and the memtest stay single-word
    mem_blen  <= "00" when MEMTEST or granted_dma = '1' else cpu_bl;

    mem : entity work.sdram20k
        generic map (CLK_HZ => CLK_HZ, ADDR_BITS => ADDR_BITS,
                     T_INIT_US => SDRAM_INIT_US, CAP_ADJ => SDRAM_CAP_ADJ)
        port map (
            clk => clk, reset => reset,
            wb_adr => mem_adr, wb_blen => mem_blen, wb_dat_i => mem_dat_i, wb_dat_o => mem_dat_o,
            wb_we => mem_we, wb_stb => mem_stb, wb_cyc => mem_cyc,
            wb_ack => mem_ack, ready => mem_ready,
            stat_req => sd_st_req, stat_hit => sd_st_hit,
            ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
            ln_dat => ln_dat, ln_vld => ln_vld, ln_done => ln_done,
            wr_req => wr_req, wr_adr => wr_adr, wr_len => wr_len, wr_dat => wr_dat, wr_vld => wr_vld,
            wr_msk => wr_msk, wr_ack => wr_ack, wr_rdy => wr_rdy, wr_done => wr_done,
            sd_cke => O_sdram_cke, sd_cs_n => O_sdram_cs_n,
            sd_ras_n => O_sdram_ras_n, sd_cas_n => O_sdram_cas_n,
            sd_we_n => O_sdram_wen_n, sd_dqm => O_sdram_dqm,
            sd_a => O_sdram_addr, sd_ba => O_sdram_ba, sd_dq => IO_sdram_dq,
            dbg_st => sd_dbg);

    -- ------------------------------------------------ disk
    -- held in reset until the memory can take the boot DMA
    disk_reset <= '1' when MEMTEST else reset or (not mem_ready);
    disk_stb   <= sel_disk and cpu_cyc and cpu_stb and not io_hold;
    sclk_stb   <= sel_sclk and cpu_cyc and cpu_stb and not io_hold;
    perf_stb   <= sel_perf and cpu_cyc and cpu_stb and not io_hold;

    -- the memory path's counters: what a DOOM frame spends waiting for the SDRAM
    ev_cpu_rd <= mem_ack and not granted_dma and not cpu_we;
    ev_cpu_wr <= mem_ack and not granted_dma and cpu_we;
    ev_rowmiss <= sd_st_req and not sd_st_hit;
    -- bank 1's events, derived from the debug buses (dbg_cpu = uadr(31..21) &
    -- int(20..16) & stall(15) & ready_d(14) & ready_s(13) & ... & cmd_end(2) &
    -- ...; dbg_dc(6) = the data cache's way mispredict) and registered once --
    -- a clock of skew is nothing to a counter, and the 11-bit range compare
    -- stays off the CPU's own paths. Drawer range 416h..53Dh = dcol..fdvz in
    -- the microcode listing (mkas.py -l src/Kronos.mkas on the OCB tree);
    -- re-check it whenever Kronos.mkas changes.
    perf_ev2 : process (clk)
        variable draw : std_logic;
    begin
        if rising_edge(clk) then
            -- 416h = "10000010110", 53Dh = "10100111101" (std_logic_unsigned compare)
            if dbg_cpu1(31 downto 21) >= "10000010110"
               and dbg_cpu1(31 downto 21) <= "10100111101" then
                draw := '1';
            else
                draw := '0';
            end if;
            -- the taps read a PIPELINED copy of the debug buses (dbg_cpu1,
            -- registered below): the raw stall bit's cone plus the route to
            -- this corner owned the worst paths of the IWAYS=2 build. Every
            -- event shifts one cycle together, which a counter cannot see.
            ev_instr   <= dbg_cpu1(2) and not dbg_cpu1(15);                 -- cmd_end, unstalled
            ev_dstall  <= dbg_cpu1(15) and not dbg_cpu1(14);                -- stalled, D not ready
            ev_istall  <= dbg_cpu1(15) and dbg_cpu1(14) and not dbg_cpu1(13); -- stalled, I not ready
            ev_stall   <= dbg_cpu1(15);
            ev_draw    <= draw;
            ev_draws   <= draw and dbg_cpu1(15);
            mispred1   <= dbg_dc1(6);
            ev_mispred <= dbg_dc1(6) and not mispred1;                      -- one count per mispredict
            dbg_cpu1   <= dbg_cpu;
            dbg_dc1    <= dbg_dc;
        end if;
    end process;

    -- BANKS 2/3 (perf_ctr.vhdl's header): the stall split. All inputs are the
    -- pipelined copies (dbg_cpu1, dbg_dc1, dbg_rdy1), so the events stay
    -- aligned with each other. A dispatch = cmd_end on an unstalled clock; its
    -- µaddress is 111 & opcode (interrupt/error vectors classify as 0).
    g_split : if PERF_SPLIT generate
    perf_ev3 : process (clk)
        variable op   : std_logic_vector(7 downto 0);
        variable cls  : std_logic_vector(2 downto 0);
        variable disp, fw : std_logic;
    begin
        if rising_edge(clk) then
            op := dbg_cpu1(28 downto 21);
            cls := "000";
            if dbg_cpu1(31 downto 29) = "111" then
                case op is
                    when x"18" | x"19" | x"1C" | x"1D" => cls := "001";
                    when x"1A" | x"1B" | x"1E" | x"1F" => cls := "010";
                    when x"CC" | x"CD" | x"CE" | x"CF" | x"F7" => cls := "011";
                    when x"CA" => cls := "100";
                    when x"FC" => cls := "101";
                    when others =>
                        if op(7 downto 4) = x"D" then cls := "011"; end if;
                end case;
            end if;
            disp := dbg_cpu1(2) and not dbg_cpu1(15);
            if disp = '1' then
                last_cls <= cls;
            end if;
            ev_n_lj <= '0'; ev_n_sj <= '0'; ev_n_cl <= '0'; ev_n_rt <= '0'; ev_n_sy <= '0';
            if disp = '1' then
                case cls is
                    when "001" => ev_n_lj <= '1';
                    when "010" => ev_n_sj <= '1';
                    when "011" => ev_n_cl <= '1';
                    when "100" => ev_n_rt <= '1';
                    when "101" => ev_n_sy <= '1';
                    when others => null;
                end case;
            end if;
            fw := dbg_cpu1(15) and dbg_rdy1(1) and not dbg_rdy1(0);
            ev_dwait <= dbg_cpu1(15) and not dbg_rdy1(1);
            ev_fwait <= fw;
            fwait1   <= fw;
            ev_fw_ev <= fw and not fwait1;
            if dbg_dc1(5 downto 3) = "100" then ev_fw_mem <= fw; else ev_fw_mem <= '0'; end if;
            ev_fw_lj <= '0'; ev_fw_sj <= '0'; ev_fw_cl <= '0'; ev_fw_rt <= '0'; ev_fw_sy <= '0';
            if fw = '1' then
                case last_cls is
                    when "001" => ev_fw_lj <= '1';
                    when "010" => ev_fw_sj <= '1';
                    when "011" => ev_fw_cl <= '1';
                    when "100" => ev_fw_rt <= '1';
                    when "101" => ev_fw_sy <= '1';
                    when others => null;
                end case;
            end if;
            dbg_rdy1 <= dbg_rdy;
        end if;
    end process;
    end generate g_split;

    perf : entity work.perf_ctr
        generic map (BANKS => 2 + 2 * boolean'pos(PERF_SPLIT))
        port map (clk => clk, reset => reset, stb => perf_stb, we => cpu_we,
                  adr => cpu_adr(2 downto 0), dat_i => cpu_dat_o, dat_o => perf_rdata,
                  ev_rd => ev_cpu_rd, ev_wr => ev_cpu_wr, ev_busy => cpu_stb_mem,
                  ev_rowmiss => ev_rowmiss, ev_idle => cpu_idle,
                  ev_access => sd_st_req,
                  ev_instr => ev_instr, ev_dstall => ev_dstall,
                  ev_istall => ev_istall, ev_mispred => ev_mispred,
                  ev_draw => ev_draw, ev_stall => ev_stall,
                  ev_draws => ev_draws,
                  ev_dwait => ev_dwait, ev_fwait => ev_fwait, ev_fw_lj => ev_fw_lj,
                  ev_fw_sj => ev_fw_sj, ev_fw_cl => ev_fw_cl, ev_fw_rt => ev_fw_rt,
                  ev_fw_sy => ev_fw_sy,
                  ev_fw_ev => ev_fw_ev, ev_fw_mem => ev_fw_mem, ev_n_lj => ev_n_lj,
                  ev_n_sj => ev_n_sj, ev_n_cl => ev_n_cl, ev_n_rt => ev_n_rt,
                  ev_n_sy => ev_n_sy);

    sclk : entity work.soft_clock
        port map (clk => clk, reset => reset, stb => sclk_stb, we => cpu_we,
                  adr => cpu_adr(2 downto 0), dat_i => cpu_dat_o, dat_o => sclk_rdata,
                  rtc_valid => sclk_valid, rtc_year => sclk_year, rtc_month => sclk_month,
                  rtc_day => sclk_day, rtc_hour => sclk_hour, rtc_min => sclk_min, rtc_sec => sclk_sec);
    dl11_stb   <= sel_dl11 and cpu_cyc and cpu_stb and not io_hold;

    disk : entity work.sd_disk_controller
        generic map (CLK_DIV => SD_DIV, BOOT_SECTORS => BOOT_SECTORS,
                     DISK_4KB => DISK_4KB, DISK1_4KB => DISK1_4KB,
                     CLK_HZ => CLK_HZ, WRITE_FAKE => WRITE_FAKE)
        port map (
            clk => clk, reset => disk_reset,
            reg_adr => cpu_adr(2 downto 0), reg_dat_i => cpu_dat_o,
            reg_dat_o => dsk_rdata,
            reg_stb => disk_stb,
            reg_we => cpu_we,
            dma_adr => dma_adr, dma_dat => dma_dat, dma_stb => dma_stb,
            dma_we => dma_we, dma_ack => dma_ack,
            boot_done => boot_done, boot_fail => boot_fail, busy_o => disk_busy,
            dbg_o => disk_dbg, dbg_st => dd_st, dbg_rst => dd_rst,
            dbg_ops => dd_ops, dbg_fail => dd_fail, dbg_wdn => dd_wdn,
            dbg_rrs => dd_rrs, dbg_lba => dd_lba,
            rtc_valid => sclk_valid, rtc_year => sclk_year, rtc_month => sclk_month,
            rtc_day => sclk_day, rtc_hour => sclk_hour, rtc_min => sclk_min, rtc_sec => sclk_sec,
            sd_clk => sd_clk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    -- ------------------------------------------------ interprocessor bus
    g_kbus : if WITH_KBUS generate
        -- the pins as the logic sees them (to_X01: a pulled-up line reads 'H'
        -- in simulation)
        kb_bclk_x  <= to_X01(bclk);
        kb_frame_x <= to_X01(frame_n);
        kb_vld_x   <= to_X01(vld_n);
        kb_rdy_x   <= to_X01(rdy_n);
        kb_gnt_x   <= to_X01(gnt_n);
        kb_bd_x    <= to_X01(bd);

        alive : entity work.kbus_alive
            port map (clk => clk, bclk => kb_bclk_x, alive => kb_alive);
        kb_rst <= reset or not kb_alive;

        kbus_stb <= sel_kbus and cpu_cyc and cpu_stb and not kb_ack and not kb_rst;

        node : entity work.kbus_node
            generic map (NODE_ID => KBUS_NODE, SYNC2X => false, MASTER => false,
                         N_NODES => 4, TX_BUF_AW => KBUS_TX_AW, RX_BUF_AW => KBUS_RX_AW,
                         RD_LAT => 1, T_PKT => 0, HW_CHANS => KBUS_HW)
            port map (
                cclk => clk, crst => kb_rst, stb => kbus_stb, we => cpu_we,
                win => sel_kwin, adr => cpu_adr(3 downto 0), dat_i => cpu_dat_o,
                dat_o => kb_rdata, ack => kb_ack, irq => kb_irq,
                hw_pkt => hw_pkt, hw_hdr => hw_hdr, hw_raddr => hw_raddr, hw_q => hw_q, hw_free => hw_free,
                bclk_i => kb_bclk_x, bclk_o => open, ce_r_o => open,
                bd_i => kb_bd_x, bd_o => kb_bd_o, own_oe => kb_own,
                frame_i => kb_frame_x, frame_o => kb_frame_o,
                vld_i => kb_vld_x, vld_o => kb_vld_o,
                rdy_i => kb_rdy_x, rdy_o => kb_rdy_o, rdy_oe => kb_rdy_oe,
                req_o => kb_req_o, gnt_i => kb_gnt_x, arb_gnt_n => open,
                dbg_tstate => open, dbg_rstate => open);

        -- while the bus is dead the node is in reset and never acks: answer
        -- for it, like unmapped memory (reads 0, one-cycle ack)
        process (clk)
        begin
            if rising_edge(clk) then
                kb_dead_ack <= sel_kbus and cpu_cyc and cpu_stb and kb_rst
                               and not kb_dead_ack;
            end if;
        end process;
        kbus_ack   <= kb_dead_ack when kb_rst = '1' else kb_ack;
        kbus_rdata <= (others => '0') when kb_rst = '1' else kb_rdata;
        kbus_irq   <= kb_irq and not kb_rst;

        -- nothing leaves the card unless BCLK runs
        bd      <= kb_bd_o    when kb_own = '1'    and kb_alive = '1' else (others => 'Z');
        frame_n <= kb_frame_o when kb_own = '1'    and kb_alive = '1' else 'Z';
        vld_n   <= kb_vld_o   when kb_own = '1'    and kb_alive = '1' else 'Z';
        rdy_n   <= kb_rdy_o   when kb_rdy_oe = '1' and kb_alive = '1' else 'Z';
        req_n   <= kb_req_o   when kb_alive = '1' else 'Z';
    end generate;
    g_no_kbus : if not WITH_KBUS generate
        kbus_stb <= '0'; kbus_ack <= '0'; kbus_irq <= '0';
        kbus_rdata <= (others => '0');
        kb_rst <= reset; hw_pkt <= '0'; hw_hdr <= (others => '0'); hw_q <= (others => '0');
        bd <= (others => 'Z'); frame_n <= 'Z'; vld_n <= 'Z'; rdy_n <= 'Z';
        req_n <= 'Z';
    end generate;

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
            tx_inj => rep_byte, tx_inj_stb => rep_stb,
            tx_idle => dl11_tx_idle, tx_inj_ack => dl11_tx_ack,
            tx_byte => dl11_tx_byte, tx_strobe => dl11_tx_stb,
            dbg_rx_ien => dl11_rx_ien, dbg_rbuf_rd => dl11_rbuf_rd);

    -- Ctrl-] on the console prints the disk path's state, no CPU involved
    -- (src/disk_report.vhdl; for the hang after rx3 transfers, 2026-10-25)
    dreport : entity work.disk_report
        generic map (BAUD_DIV => BAUD_DIV)
        port map (clk => clk, reset => reset, rxd => uart_rxd,
                  st => dd_st, rst => dd_rst, busy => disk_busy, err => disk_dbg(0),
                  wdn => dd_wdn, rrs => dd_rrs, ops => dd_ops, fail => dd_fail, lba => dd_lba,
                  tx_ready => dl11_tx_idle, tx_ack => dl11_tx_ack, cpu_busy => dl11_stb,
                  tx_byte => dr_byte, tx_stb => dr_stb, printing => dr_printing);

    -- ... and then the CPU's state (src/hang_report.vhdl; 2026-11-29, the card
    -- at 54 MHz hangs silently). Eight words, live and frozen:
    --   0 cycles (free-running)
    --   1 the core: uadr(11) int_act int_vec(3) idle1 | stall ready_d ready_s
    --     trap | int_en(4) | ireq(4) | i_read cmd_end trap_mem trap_sh
    --   2 the fetch PC (24) | the opcode byte
    --   3 cpu_adr (24) | cyc stb we ack granted_dma dma_stb mem_ack 0
    --   4 the cache: snoop_pend 0 port1(3) port0(3) | the SDRAM: ref_due ack_r
    --     0 state(5) | sel_iopage sel_kreg sel_kwin sel_oor sel_igd in_gpumem
    --     kb_rst kb_alive | io_ack oor_ack igd_ack kbus_ack kbus_irq gpu_irq
    --     tick dl11_rx_irq
    --   5 cycles the CPU has been stalled (saturating)
    --   6 cycles since the last interrupt entry (saturating)
    --   7 the last entry's microcode address (11) | entries counted (21)
    -- The frozen copy is taken ONCE, the first time the CPU has been stalled
    -- 2**22 cycles (~80 ms) or, after 1024 interrupts, has taken none for 2**26
    -- (~1.2 s); it reads 0 until then.
    -- synthesis translate_off
    g_tri : if TRACE_INSTR generate
        tri : process (clk)
            use std.textio.all;
            variable ln : line;
        begin
            if rising_edge(clk) then
                if dbg_cpu(2) = '1' and dbg_cpu(15) = '0'
                   and now >= TRI_FROM_MS * 1 ms and now < TRI_TO_MS * 1 ms then
                    write(ln, string'("TRI "));
                    write(ln, conv_integer(dbg_pc(31 downto 8)));
                    write(ln, string'(" "));
                    write(ln, conv_integer(dbg_pc(7 downto 0)));
                    writeline(output, ln);
                end if;
            end if;
        end process;
        -- the bus-write tracer: "TRW <adr>" on every CPU wishbone write ack
        -- in the window (step 3's kernel-hang hunt: are the console writes
        -- reaching the bus at all?)
        trw : process (clk)
            use std.textio.all;
            variable ln : line;
        begin
            if rising_edge(clk) then
                if now >= TRI_FROM_MS * 1 ms and now < TRI_TO_MS * 1 ms
                   and cpu_stb = '1' and cpu_we = '1' and cpu_ack = '1' then
                    write(ln, string'("TRW "));
                    write(ln, conv_integer(cpu_adr(21 downto 0)));
                    write(ln, string'(" "));
                    write(ln, conv_integer(cpu_dat_o(7 downto 0)));
                    writeline(output, ln);
                end if;
            end if;
        end process;
        -- the microcode-address tracer: "TRU <uadr> <stall>" on every uadr
        -- CHANGE in the window -- bounded by the window, names a wedged
        -- microcode loop directly (step 3's kernel-hang hunt)
        tru : process (clk)
            use std.textio.all;
            variable ln : line;
            variable last : std_logic_vector(10 downto 0) := (others => '1');
        begin
            if rising_edge(clk) then
                if now >= TRI_FROM_MS * 1 ms and now < TRI_TO_MS * 1 ms
                   and dbg_cpu(31 downto 21) /= last then
                    last := dbg_cpu(31 downto 21);
                    write(ln, string'("TRU "));
                    write(ln, conv_integer(dbg_cpu(31 downto 21)));
                    write(ln, string'(" "));
                    write(ln, conv_integer(dbg_cpu(15 downto 15)));
                    writeline(output, ln);
                end if;
            end if;
        end process;
    end generate;
    -- synthesis translate_on

    g_hang : if HANG_REPORT generate
        hr_live <= hr_cyc & dbg_cpu & dbg_pc
                   & ext(cpu_adr, 24) & cpu_cyc & cpu_stb & cpu_we & cpu_ack & granted_dma & dma_stb & mem_ack & '0'
                   & dbg_dc & sd_dbg
                   & sel_iopage & sel_kreg & sel_kwin & sel_oor & sel_igd & in_gpumem & kb_rst & kb_alive
                   & io_ack & oor_ack & igd_ack & kbus_ack & kbus_irq & gpu_irq & tick & dl11_rx_irq
                   & hr_stall & hr_iage & hr_iuadr & hr_intn;
        process (clk)
            variable entry : std_logic;
        begin
            if rising_edge(clk) then
                hr_cyc <= hr_cyc + 1;
                -- dbg_cpu(31 downto 21) = the microcode address; 6E0h + 2 x line =
                -- the interrupt entries ("1101110" & int_vec & "0", Decode)
                if dbg_cpu(31 downto 25) = "1101110" then entry := '1'; else entry := '0'; end if;
                hr_inent <= entry;
                if reset = '1' then
                    hr_stall <= (others => '0'); hr_iage <= (others => '0');
                    hr_intn <= (others => '0'); hr_frozen <= '0';
                else
                    if dbg_cpu(15) = '0' then hr_stall <= (others => '0');
                    elsif hr_stall /= x"FFFFFFFF" then hr_stall <= hr_stall + 1; end if;
                    if entry = '1' and hr_inent = '0' then
                        hr_iage <= (others => '0'); hr_iuadr <= dbg_cpu(31 downto 21);
                        if hr_intn /= ('1' & x"FFFFF") then hr_intn <= hr_intn + 1; end if;
                    elsif hr_iage /= x"FFFFFFFF" then
                        hr_iage <= hr_iage + 1;
                    end if;
                    if hr_frozen = '0' and (hr_stall = x"00400000" or
                       (hr_intn(20 downto 10) /= "00000000000" and hr_iage = x"04000000")) then
                        hr_frz <= hr_live; hr_frozen <= '1';
                    end if;
                end if;
            end if;
        end process;

        hreport : entity work.hang_report
            generic map (BAUD_DIV => BAUD_DIV, NW => HR_NW)
            port map (clk => clk, reset => reset, rxd => uart_rxd, hold => dr_printing,
                      live => hr_live, frz => hr_frz,
                      tx_ready => dl11_tx_idle, tx_ack => dl11_tx_ack, cpu_busy => dl11_stb,
                      tx_byte => hr_byte, tx_stb => hr_stb, busy => hr_busy);
    end generate;
    g_nohang : if not HANG_REPORT generate
        hr_byte <= (others => '0'); hr_stb <= '0'; hr_busy <= '0';
    end generate;

    -- (HANG_REPORT off: folds to the original `mt_byte when MEMTEST else dr_byte`)
    rep_byte <= mt_byte when MEMTEST else dr_byte when (not HANG_REPORT) or dr_printing = '1' else hr_byte;
    rep_stb  <= mt_stb  when MEMTEST else dr_stb or hr_stb;

    g_memtest : if MEMTEST generate
        bist : entity work.mem_bist
            port map (clk => clk, reset => reset, ready => mem_ready,
                      wb_adr => mt_adr, wb_dat_o => mt_dat, wb_dat_i => mem_dat_o,
                      wb_we => mt_we, wb_stb => mt_stbm, wb_ack => mem_ack,
                      tx_ready => dl11_tx_idle, tx_ack => dl11_tx_ack,
                      tx_byte => mt_byte, tx_stb => mt_stb);
    end generate;
    g_nomemtest : if not MEMTEST generate
        mt_adr <= (others => '0'); mt_dat <= (others => '0');
        mt_we <= '0'; mt_stbm <= '0'; mt_byte <= (others => '0'); mt_stb <= '0';
    end generate;

    -- ------------------------------------------------ LEDs (active low)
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

    -- (the LED status readout went with the LEDs; the same facts are on the UART)

end architecture Behaviour;
