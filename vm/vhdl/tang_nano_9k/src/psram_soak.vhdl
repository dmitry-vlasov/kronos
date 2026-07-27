library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- PHASE 1 -- PSRAM SOAK TEST. No CPU, no cache, no disk.
--
-- The Gowin PSRAM IP is encrypted, so GHDL will never simulate it and its own
-- synthesis log carries several "simulation mismatch possible" notes. There is
-- therefore no way to validate the PHY except on hardware, which is why this
-- exists and why it comes before the CPU (doc/DESIGN.md sections 6.2 and 7).
--
-- WHAT IT ANSWERS. Four things the design currently only ASSUMES, plus the
-- integrity sweep. Implemented so far: T0 and T1.
--
--   T0 CALIBRATION -- does init_calib assert, per channel? Everything else
--      depends on it, so it is also on LED0/LED1.
--
--   T1 BURST DUMP  -- IMPLEMENTED. Writes 8 distinct words at a burst-aligned
--      address, reads the burst back and emits all 8 beats. Deliberately the
--      first test, because it settles three unknowns at once:
--        * the IP's WRITE-DATA ALIGNMENT relative to cmd_en -- undocumented,
--          the core is encrypted, and everything else is written against it;
--        * the beat ORDER within a burst;
--        * whether consecutive addr values OVERLAP in the 32-bit beat, which
--          is what distinguishes a 16-bit word address (4 MB/channel, 8 MB
--          total, matching Gowin's documented 64 Mb) from a 32-bit one
--          (8 MB/channel -> 16 MB total, and address_size becomes 22).
--
--   T2 CAPACITY    -- marker at 0 vs 2^20: is the upper half real, or aliased?
--   T3 BURST ALIGN -- does a burst start at `addr` (critical-word-first, free)
--      or at the aligned boundary (large bursts become latency-bearing)?
--   T4 INDEPENDENCE-- can both channels have a command in flight at once? This
--      is the premise of the phase-4 interleave (section 2.3).
--   T5 INTEGRITY   -- walking ones, address-in-address and LFSR over the whole
--      array, both channels, with a cycle counter for ns/burst.
--
-- T2..T5 are deliberately NOT written yet. Each has to be coded against the
-- real write-data alignment and beat order, and guessing those would only
-- produce tests that fail for the wrong reason. Read the T1 dump off the wire
-- first, then write them.
--
-- Reports over the on-board USB-C bridge at 57600, one record per line as
-- TAG=XXXXXXXX. That is deliberate: it proves the console before the CPU
-- depends on it.
--
-- CLOCKING -- and the reason the first hardware run produced unreadable
-- output. The test FSM runs in the IP's clk_out domain. The REPORTER AND UART
-- DO NOT: they run on the 27 MHz board oscillator, which is the only frequency
-- on this chip that is known rather than inferred.
--
-- The first build derived the baud divider from an ASSUMED clk_out of
-- 82.93 MHz (memory_clk/2, per CLKDIV DIV_MODE="2" in PSRAM_TOP.v, and per the
-- Gowin timing report). Hardware disagreed: the first byte came back as 0x1E,
-- which is exactly what 'C' (0x43) becomes when the transmitter runs at half
-- the receiver's baud. So clk_out is ~41.5 MHz, not 82.9 -- either memory_clk
-- is 165.86 and clk_out is /4, or the PLL is delivering 82.93 and clk_out is
-- /2. Those differ by whether the PSRAM runs at half its intended speed, which
-- would double every latency figure in doc/DESIGN.md section 2.4.
--
-- So this build MEASURES both clocks instead of trusting either. A divide-by-
-- 2048 tick from each is counted against exactly 27,000,000 cycles of the
-- board oscillator and reported as FRQM (memory_clk) and FRQP (clk_out), in
-- units of Hz/2048. Single-bit clock crossings only. The three cases are
-- cleanly distinguishable:
--
--   FRQM      FRQP      meaning
--   0001 3C59 0000 9E2C  PLL 165.9 MHz, clk_out = /2  -- what the tool claims
--   0001 3C59 0000 4F16  PLL 165.9 MHz, clk_out = /4  -- hypothesis A
--   0000 9E2C 0000 4F16  PLL  82.9 MHz, clk_out = /2  -- hypothesis B, and the
--                                                       PSRAM is running at
--                                                       HALF its intended
--                                                       speed, which doubles
--                                                       every latency figure
--                                                       in section 2.4.
-- ============================================================================

entity psram_soak is
    generic (
        CLK_HZ   : integer := 27000000;
        BAUD_DIV : integer := 469              -- 27 MHz / 57600
    );
    port (
        clk_27mhz : in  std_logic;
        btn_reset : in  std_logic;                      -- active low
        uart_rxd  : in  std_logic;
        uart_txd  : out std_logic;
        led       : out std_logic_vector(5 downto 0);

        O_psram_ck      : out   std_logic_vector(1 downto 0);
        O_psram_ck_n    : out   std_logic_vector(1 downto 0);
        O_psram_cs_n    : out   std_logic_vector(1 downto 0);
        O_psram_reset_n : out   std_logic_vector(1 downto 0);
        IO_psram_dq     : inout std_logic_vector(15 downto 0);
        IO_psram_rwds   : inout std_logic_vector(1 downto 0)
    );
end psram_soak;

architecture rtl of psram_soak is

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
            cmd0, cmd1      : in  std_logic;
            cmd_en0, cmd_en1: in  std_logic;
            addr0, addr1    : in  std_logic_vector(20 downto 0);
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

    -- Declared to mirror IDE/bin/prim_syn.vhd exactly (same names, same order).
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

    signal memory_clk, pll_lock, rst_n : std_logic;
    signal ps_clk : std_logic;

    signal ps_cmd, ps_cmd_en  : std_logic_vector(1 downto 0);
    signal ps_addr0, ps_addr1 : std_logic_vector(20 downto 0);
    signal ps_wr0, ps_wr1     : std_logic_vector(31 downto 0);
    signal ps_rd0, ps_rd1     : std_logic_vector(31 downto 0);
    signal ps_valid, ps_calib : std_logic_vector(1 downto 0);
    signal ps_mask0, ps_mask1 : std_logic_vector(3 downto 0);
    signal calib_done         : std_logic;

    -- ---------------------------------------------------------- test FSM
    type state_t is (S_WAIT_CALIB, S_SYNC, S_FREQ, S_CAL, S_CFG, S_SETTLE,
                     S_T1_WRITE, S_T1_GAP, S_T1_READ, S_T1_CAPTURE, S_T1_EMIT,
                     S_DONE, S_IDLE);
    signal state : state_t;

    type tag_t is (T_SYNC, T_FRQM, T_FRQP, T_CAL, T_CFG, T_BST, T_RES, T_LAT, T_DONE);
    signal tag, rep_tag : tag_t;
    signal val, rep_val : std_logic_vector(31 downto 0);

    signal cmd_q, cmd_en_q : std_logic_vector(1 downto 0) := "00";
    signal addr_q : std_logic_vector(20 downto 0) := (others => '0');
    signal wr_q   : std_logic_vector(31 downto 0) := (others => '0');
    signal idx    : integer range 0 to 7 := 0;
    -- The first build reported once and then idled forever, which made it
    -- almost impossible to capture: you had to press reset inside a three
    -- second window with the port already open. It now loops.
    signal rerun_ctr : unsigned(25 downto 0) := (others => '0');
    -- A burst is 8 beats arriving back to back; the reporter needs ~11
    -- character-times per record. Capture the whole burst into a buffer first,
    -- then emit at leisure.
    type burst_t is array(0 to 7) of std_logic_vector(31 downto 0);
    signal burst_buf : burst_t;
    signal cap_idx   : integer range 0 to 7 := 0;

    -- ------------------------------------------------------ protocol sweep
    -- The IP's write handshake is undocumented: the core is encrypted, the
    -- NPU reference driver that uses it is encrypted too, and the reference
    -- designs are online-only. Two candidate unknowns remain after the first
    -- two hardware runs, in which nothing we wrote ever landed:
    --
    --   * how many cycles wr_data lags cmd_en (0..3), and
    --   * whether data_mask is active-low (0 = write the byte, the HyperRAM
    --     RWDS convention) or active-high.
    --
    -- Guessing one per flash-and-capture cycle is far too slow. Sweep all
    -- eight combinations in ONE bitstream and report the read-back for each;
    -- whichever CFG is followed by 00010000 / 00030002 / 00050004 / 00070006
    -- is the correct protocol.
    signal cfg  : unsigned(2 downto 0) := (others => '0');
    signal wcnt : integer range 0 to 11 := 0;
    signal woff : integer range 0 to 3;
    signal gap_len : integer range 0 to 1023;
    signal gap_ctr : integer range 0 to 1023 := 0;
    signal ok      : std_logic := '1';
    -- READ LATENCY: cycles from the read cmd_en to the first rd_data_valid.
    -- This is the number the one-word cache line actually waits on, and it is
    -- what the burst buffer in section 2.2 has to be justified against -- so
    -- measure it rather than continue quoting a datasheet estimate.
    signal lat_ctr : integer range 0 to 255 := 0;
    signal lat_val : integer range 0 to 255 := 0;

    -- record handshake, ps_clk -> clk_27mhz. tag/val are held stable while the
    -- request is outstanding, so only the toggles need synchronising.
    signal req_tog  : std_logic := '0';
    signal ack_tog  : std_logic := '0';
    signal req_s1, req_s2, req_s3 : std_logic := '0';
    signal ack_s1, ack_s2, ack_s3 : std_logic := '0';
    signal rec_pending : std_logic := '0';

    -- ------------------------------------------------- frequency measurement
    -- Divide each clock by 2048 on its own domain, then count edges of the
    -- resulting slow tick against exactly 27,000,000 board cycles. Only a
    -- single bit crosses, so no multi-bit CDC hazard.
    signal mdiv : unsigned(10 downto 0) := (others => '0');
    signal pdiv : unsigned(10 downto 0) := (others => '0');
    signal mtick, ptick : std_logic := '0';
    signal mt1, mt2, mt3, pt1, pt2, pt3 : std_logic := '0';
    signal gate_ctr : unsigned(24 downto 0) := (others => '0');
    signal mcount, pcount : unsigned(31 downto 0) := (others => '0');
    signal mfreq,  pfreq  : unsigned(31 downto 0) := (others => '0');
    signal freq_ready : std_logic := '0';

    -- --------------------------------------------------------- reporter/UART
    type rep_state_t is (R_IDLE, R_TAG, R_EQ, R_HEX, R_CR, R_LF, R_ACK);
    signal rep_state : rep_state_t := R_IDLE;
    signal rep_i     : integer range 0 to 7 := 0;

    signal tx_byte  : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_stb   : std_logic := '0';
    signal tx_ready : std_logic;
    signal tx_sr    : std_logic_vector(9 downto 0) := (others => '1');
    signal tx_bits  : integer range 0 to 10 := 0;
    signal tx_div   : integer range 0 to 1023 := 0;

    -- 27 MHz / 57600 = 468.75. The UART lives here precisely BECAUSE 27 MHz is
    -- the one frequency on this chip that is known and not inferred.
    constant BAUD_DIV_27 : integer := 469;
    constant GATE_CYCLES : integer := 27000000;      -- exactly 1 s

    function hex(n : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable v : integer := to_integer(unsigned(n));
    begin
        if v < 10 then return std_logic_vector(to_unsigned(48 + v, 8));
        else            return std_logic_vector(to_unsigned(55 + v, 8));
        end if;
    end function;

    function tag_char(t : tag_t; i : integer) return std_logic_vector is
        type s4 is array(0 to 3) of character;
        variable s : s4;
    begin
        case t is
            when T_SYNC => s := ('U','U','U','U');
            when T_CFG  => s := ('C','F','G',' ');
            when T_RES  => s := ('R','E','S',' ');
            when T_LAT  => s := ('L','A','T',' ');
            when T_FRQM => s := ('F','R','Q','M');
            when T_FRQP => s := ('F','R','Q','P');
            when T_CAL  => s := ('C','A','L',' ');
            when T_BST  => s := ('B','S','T',' ');
            when T_DONE => s := ('D','O','N','E');
        end case;
        return std_logic_vector(to_unsigned(character'pos(s(i)), 8));
    end function;

begin

    rst_n <= btn_reset;

    -- 27 MHz * 43 / 7 = 165.857 MHz. VCO = 165.857 * 4 = 663.4 MHz, in band.
    pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW1NR-9C",
                     IDIV_SEL => 6, FBDIV_SEL => 42, ODIV_SEL => 4)
        port map (CLKIN => clk_27mhz, CLKFB => '0', RESET => '0', RESET_P => '0',
                  IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
                  PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                  LOCK => pll_lock, CLKOUT => memory_clk,
                  CLKOUTD => open, CLKOUTP => open, CLKOUTD3 => open);

    psram : PSRAM_Memory_Interface_HS_2CH_Top
        port map (
            clk => clk_27mhz, rst_n => rst_n,
            memory_clk => memory_clk, pll_lock => pll_lock,
            O_psram_ck => O_psram_ck, O_psram_ck_n => O_psram_ck_n,
            IO_psram_rwds => IO_psram_rwds, O_psram_reset_n => O_psram_reset_n,
            IO_psram_dq => IO_psram_dq, O_psram_cs_n => O_psram_cs_n,
            init_calib0 => ps_calib(0), init_calib1 => ps_calib(1),
            clk_out => ps_clk,
            cmd0 => ps_cmd(0), cmd1 => ps_cmd(1),
            cmd_en0 => ps_cmd_en(0), cmd_en1 => ps_cmd_en(1),
            addr0 => ps_addr0, addr1 => ps_addr1,
            wr_data0 => ps_wr0, wr_data1 => ps_wr1,
            rd_data0 => ps_rd0, rd_data1 => ps_rd1,
            rd_data_valid0 => ps_valid(0), rd_data_valid1 => ps_valid(1),
            data_mask0 => ps_mask0, data_mask1 => ps_mask1);

    calib_done <= ps_calib(0) and ps_calib(1);

    -- ============================================ clock dividers (own domains)
    process (memory_clk) begin
        if rising_edge(memory_clk) then
            mdiv <= mdiv + 1;
            if mdiv = 0 then mtick <= not mtick; end if;
        end if;
    end process;

    process (ps_clk) begin
        if rising_edge(ps_clk) then
            pdiv <= pdiv + 1;
            if pdiv = 0 then ptick <= not ptick; end if;
        end if;
    end process;

    -- ===================================== frequency counter (27 MHz domain)
    process (clk_27mhz) begin
        if rising_edge(clk_27mhz) then
            mt1 <= mtick; mt2 <= mt1; mt3 <= mt2;
            pt1 <= ptick; pt2 <= pt1; pt3 <= pt2;
            if gate_ctr = GATE_CYCLES - 1 then
                gate_ctr   <= (others => '0');
                mfreq      <= mcount;
                pfreq      <= pcount;
                mcount     <= (others => '0');
                pcount     <= (others => '0');
                freq_ready <= '1';
            else
                gate_ctr <= gate_ctr + 1;
                if mt3 /= mt2 then mcount <= mcount + 1; end if;
                if pt3 /= pt2 then pcount <= pcount + 1; end if;
            end if;
        end if;
    end process;

    -- ================================================ test FSM (ps_clk domain)
    process (ps_clk, rst_n)
    begin
        if rst_n = '0' then
            state   <= S_WAIT_CALIB;
            idx     <= 0;
            req_tog <= '0';
            rec_pending <= '0';
            cmd_en_q <= "00";
        elsif rising_edge(ps_clk) then
            cmd_en_q <= "00";
            ack_s1 <= ack_tog; ack_s2 <= ack_s1; ack_s3 <= ack_s2;

            if rec_pending = '1' then
                -- a record is in flight; wait for the reporter to acknowledge.
                -- This back-pressure is what the first build lacked: the FSM
                -- emitted all 8 burst beats in a few cycles while the reporter
                -- needed ~11 character-times each, so 7 of 8 were silently lost.
                if ack_s3 /= ack_s2 then
                    rec_pending <= '0';
                end if;
            else
                case state is

                when S_WAIT_CALIB =>
                    -- freq_ready is in the 27 MHz domain but only gates a state
                    -- change here, and it is a level that stays high forever.
                    if calib_done = '1' and freq_ready = '1' then
                        state <= S_SYNC;
                    end if;

                when S_SYNC =>
                    -- Four 0x55 bytes. 'U' alternates every bit, so it is the
                    -- classic baud-calibration character: if the host sees
                    -- 'UUUU' the line rate is right, and if it sees anything
                    -- else the received value gives the ratio directly.
                    tag <= T_SYNC; val <= X"55555555";
                    req_tog <= not req_tog; rec_pending <= '1';
                    state <= S_FREQ;

                when S_FREQ =>
                    tag <= T_FRQM; val <= std_logic_vector(mfreq);
                    req_tog <= not req_tog; rec_pending <= '1';
                    state <= S_CAL;

                when S_CAL =>
                    tag <= T_FRQP; val <= std_logic_vector(pfreq);
                    req_tog <= not req_tog; rec_pending <= '1';
                    state <= S_CFG;
                    idx <= 0; cfg <= (others => '0');

                when S_CFG =>
                    tag <= T_CFG;
                    -- self-describing: woff in bits 19:16, gap in bits 15:0
                    val <= X"000" & std_logic_vector(to_unsigned(woff, 4)) &
                           std_logic_vector(to_unsigned(gap_len, 16));
                    req_tog <= not req_tog; rec_pending <= '1';
                    wcnt <= 0; gap_ctr <= 0; ok <= '1';
                    state <= S_SETTLE;

                when S_SETTLE =>
                    -- always leave the bus quiet before a write, so the only
                    -- variable under test is the write-to-read spacing
                    if gap_ctr = 1023 then gap_ctr <= 0; state <= S_T1_WRITE;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_T1_WRITE =>
                    -- ONE burst-write command, then 8 data beats, delayed by
                    -- `woff` cycles relative to cmd_en. Each beat carries its
                    -- two HALFWORD indices so any rotation is visible at once.
                    cmd_q  <= "11";
                    addr_q <= (others => '0');
                    if wcnt = 0 then
                        cmd_en_q <= "11";
                    end if;
                    if wcnt >= woff then
                        wr_q <= std_logic_vector(to_unsigned(2*(wcnt-woff) + 1, 16)) &
                                std_logic_vector(to_unsigned(2*(wcnt-woff), 16));
                    else
                        wr_q <= (others => '0');
                    end if;
                    if wcnt = 7 + woff then
                        wcnt <= 0; gap_ctr <= 0; state <= S_T1_GAP;
                    else
                        wcnt <= wcnt + 1;
                    end if;

                when S_T1_GAP =>
                    -- let the write burst actually finish on the wire
                    if gap_ctr = gap_len then gap_ctr <= 0; state <= S_T1_READ;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_T1_READ =>
                    cmd_q    <= "00";                     -- read
                    cmd_en_q <= "01";                     -- channel 0
                    addr_q   <= (others => '0');
                    cap_idx  <= 0; lat_ctr <= 0;
                    state    <= S_T1_CAPTURE;

                when S_T1_CAPTURE =>
                    if ps_valid(0) = '0' and cap_idx = 0 then
                        lat_ctr <= lat_ctr + 1;
                    end if;
                    if ps_valid(0) = '1' then
                        if cap_idx = 0 then lat_val <= lat_ctr; end if;
                        burst_buf(cap_idx) <= ps_rd0;
                        if ps_rd0 /= (std_logic_vector(to_unsigned(2*cap_idx+1,16)) &
                                      std_logic_vector(to_unsigned(2*cap_idx,16))) then
                            ok <= '0';
                        end if;
                        if cap_idx = 7 then
                            cap_idx <= 0; idx <= 0; state <= S_T1_EMIT;
                        else
                            cap_idx <= cap_idx + 1;
                        end if;
                    end if;

                when S_T1_EMIT =>
                    -- one verdict plus two beats per configuration
                    if idx = 0 then
                        tag <= T_RES; val <= X"0000000" & "000" & ok;
                    elsif idx = 1 then
                        tag <= T_LAT;
                        val <= std_logic_vector(to_unsigned(lat_val, 32));
                    else
                        tag <= T_BST; val <= burst_buf(idx - 2);
                    end if;
                    req_tog <= not req_tog; rec_pending <= '1';
                    if idx = 3 then
                        idx <= 0; ok <= '1';
                        if cfg = 7 then state <= S_DONE;
                        else cfg <= cfg + 1; state <= S_CFG; end if;
                    else
                        idx <= idx + 1;
                    end if;

                when S_DONE =>
                    tag <= T_DONE; val <= X"0000000" & "00" & ps_calib;
                    req_tog <= not req_tog; rec_pending <= '1';
                    state <= S_IDLE;

                when S_IDLE =>
                    -- restart roughly twice a second so a capture started at
                    -- any moment sees a full report
                    rerun_ctr <= rerun_ctr + 1;
                    if rerun_ctr = 0 then
                        state <= S_SYNC;
                    end if;

                end case;
            end if;
        end if;
    end process;

    ps_cmd <= cmd_q;  ps_cmd_en <= cmd_en_q;
    ps_addr0 <= addr_q; ps_addr1 <= addr_q;
    ps_wr0 <= wr_q;     ps_wr1 <= wr_q;
    -- SWEEP AXIS CHANGED after the first sweep came back. data_mask polarity
    -- is NOT the variable: cfg 0 vs 4 and 1 vs 5 were byte-identical, so the
    -- mask was being ignored entirely -- no write was reaching the array in any
    -- configuration. What did move the read-back was `woff`, and woff also
    -- shifts WHEN THE READ COMMAND IS ISSUED (read fired 8+woff cycles after
    -- the write command). The IP exposes no ready/busy output, so nothing
    -- stopped that read from colliding with a write burst still in flight --
    -- CA + latency + 8 beats on the wire. Sweep the SPACING instead.
    -- woff = 0 is PROVEN: wr_data must accompany cmd_en on the same cycle.
    -- Now bisect the minimum command spacing, which 8 fails and 32 passes.
    -- This number goes straight into psram_controller as a hard requirement.
    woff <= 0;
    -- finer bisect: 8 fails and 12 passes, so step one cycle at a time
    with cfg select gap_len <=
         8 when "000",   9 when "001",  10 when "010",  11 when "011",
        12 when "100",  13 when "101",  14 when "110",  16 when others;
    ps_mask0 <= "0000";                  -- active-low, proven irrelevant so far
    ps_mask1 <= "0000";

    -- ============================= reporter + UART (27 MHz -- the KNOWN clock)
    process (clk_27mhz)
    begin
        if rising_edge(clk_27mhz) then
            tx_stb <= '0';
            req_s1 <= req_tog; req_s2 <= req_s1; req_s3 <= req_s2;

            case rep_state is
            when R_IDLE =>
                if req_s3 /= req_s2 then
                    rep_tag <= tag; rep_val <= val;   -- stable while pending
                    rep_i <= 0; rep_state <= R_TAG;
                end if;
            when R_TAG =>
                -- gate on tx_stb='0' too: tx_bits does not rise until the cycle
                -- AFTER the strobe, so testing tx_ready alone issues a second
                -- byte that the transmitter is not yet ready to take and drops.
                if tx_ready = '1' and tx_stb = '0' then
                    tx_byte <= tag_char(rep_tag, rep_i); tx_stb <= '1';
                    if rep_i = 3 then rep_i <= 0; rep_state <= R_EQ;
                    else rep_i <= rep_i + 1; end if;
                end if;
            when R_EQ =>
                if tx_ready = '1' and tx_stb = '0' then
                    tx_byte <= X"3D"; tx_stb <= '1';   -- '='
                    rep_i <= 0; rep_state <= R_HEX;
                end if;
            when R_HEX =>
                if tx_ready = '1' and tx_stb = '0' then
                    tx_byte <= hex(rep_val(31 - 4*rep_i downto 28 - 4*rep_i));
                    tx_stb  <= '1';
                    if rep_i = 7 then rep_i <= 0; rep_state <= R_CR;
                    else rep_i <= rep_i + 1; end if;
                end if;
            when R_CR =>
                if tx_ready = '1' and tx_stb = '0' then
                    tx_byte <= X"0D"; tx_stb <= '1'; rep_state <= R_LF;
                end if;
            when R_LF =>
                if tx_ready = '1' and tx_stb = '0' then
                    tx_byte <= X"0A"; tx_stb <= '1'; rep_state <= R_ACK;
                end if;
            when R_ACK =>
                if tx_ready = '1' and tx_stb = '0' then
                    ack_tog   <= not ack_tog;
                    rep_state <= R_IDLE;
                end if;
            end case;

            -- UART TX, 8N1
            if tx_bits = 0 then
                uart_txd <= '1';
                if tx_stb = '1' then
                    tx_sr <= '1' & tx_byte & '0';      -- stop, data, start
                    tx_bits <= 10;
                    tx_div  <= BAUD_DIV_27 - 1;
                end if;
            else
                if tx_div = 0 then
                    uart_txd <= tx_sr(0);
                    tx_sr    <= '1' & tx_sr(9 downto 1);
                    tx_bits  <= tx_bits - 1;
                    tx_div   <= BAUD_DIV_27 - 1;
                else
                    tx_div <= tx_div - 1;
                end if;
            end if;
        end if;
    end process;

    tx_ready <= '1' when tx_bits = 0 else '0';

    -- Board LEDs are ACTIVE LOW: driving '0' lights them.
    led(0) <= not ps_calib(0);
    led(1) <= not ps_calib(1);
    led(2) <= not pll_lock;
    led(3) <= '0' when state = S_IDLE else '1';   -- LIT when the run finished
    led(4) <= not freq_ready;                     -- lit once the 1 s gate closed
    led(5) <= '1';

end architecture rtl;
