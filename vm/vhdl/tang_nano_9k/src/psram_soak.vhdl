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
    type state_t is (S_WAIT_CALIB, S_SYNC, S_FREQ, S_CAL,
                     S_A_WR, S_A_GAP, S_A_RD4, S_A_CAP4, S_A_GAP8, S_A_RD8, S_A_CAP8,
                     S_I_BOTH, S_I_CAPB, S_I_GAP, S_I_ONE, S_I_CAPO,
                     S_M_WR1, S_M_G1, S_M_WR2, S_M_G2, S_M_RD, S_M_CAP, S_M_EMIT,
                     S_F_WR, S_F_GAP, S_V_RD, S_V_CAP, S_V_GAP, S_T5_EMIT,
                     S_DONE, S_IDLE);
    signal state : state_t;
    -- The FSM's own state decode became the critical path (6 levels, +0.032 ns
    -- of slack -- inside the placer's run-to-run noise). One-hot trades a few
    -- flip-flops, which are 78% free here, for a much shallower decode.
    attribute syn_encoding : string;
    attribute syn_encoding of state : signal is "onehot";

    type tag_t is (T_SYNC, T_FRQM, T_FRQP, T_LAT, T_AL4, T_AL8, T_IND,
                   T_MSK, T_PAT, T_ER0, T_ER1, T_TFL, T_TVR, T_DONE);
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
    signal burst_buf  : burst_t;
    signal cap_idx   : integer range 0 to 7 := 0;

    -- ================================================== phase-1 test state
    -- The IP's user protocol is now KNOWN (doc/DESIGN.md section 2.1a), all of
    -- it measured on this board:
    --   write  : cmd_en 1 cycle, cmd=1, addr, and wr_data beat 0 on the SAME
    --            cycle; beats 1..7 on consecutive cycles.
    --   read   : cmd_en 1 cycle, cmd=0, addr; 17 cycles later rd_data_valid
    --            pulses for 8 consecutive beats, in order from `addr`.
    --   spacing: >= ~18 cycles between commands. The IP has no ready/busy
    --            output, so this is the user's responsibility BY CONSTRUCTION,
    --            and violating it corrupts data silently.
    --   mask   : active low. addr counts 16-bit words, so one 32-byte burst
    --            spans 16 consecutive addresses.
    -- record handshake, ps_clk -> clk_27mhz. tag/val are held stable while the
    -- request is outstanding, so only the toggles need synchronising.
    signal req_tog  : std_logic := '0';
    signal ack_tog  : std_logic := '0';
    signal req_s1, req_s2, req_s3 : std_logic := '0';
    signal ack_s1, ack_s2, ack_s3 : std_logic := '0';
    signal rec_pending : std_logic := '0';

    -- ------------------------------------------------- frequency measurement
    -- Divide each clock by 2048 in its own domain, count the resulting tick
    -- against exactly 27,000,000 board cycles. Single-bit crossings only.
    signal mdiv, pdiv   : unsigned(10 downto 0) := (others => '0');
    signal mtick, ptick : std_logic := '0';
    signal mt1, mt2, mt3, pt1, pt2, pt3 : std_logic := '0';
    signal gate_ctr : unsigned(24 downto 0) := (others => '0');
    signal mcount, pcount : unsigned(31 downto 0) := (others => '0');
    signal mfreq,  pfreq  : unsigned(31 downto 0) := (others => '0');
    signal freq_ready : std_logic := '0';
    -- freq_ready and mfreq/pfreq are produced in the 27 MHz domain and consumed
    -- in the ps_clk FSM. The first version read them directly, with a comment
    -- waving it away as "a level that stays high forever". That was wrong twice:
    -- mfreq/pfreq are 32-bit MULTI-BIT crossings that could be sampled mid
    -- update, and the unconstrained path cost -10.197 ns of slack and held
    -- ps_clk to 67.4 MHz against an 82.93 MHz requirement.
    -- Fix: the counter FREEZES after its first one-second gate, so the values
    -- are static long before anything reads them, and freq_ready crosses
    -- through a two-flop synchroniser.
    signal frdy_s1, frdy_s2 : std_logic := '0';

    constant CMD_PERIOD : integer := 24;      -- 18 measured minimum, margin added
    constant N_BURSTS   : integer := 131072;  -- 2**21 addresses / 16 per burst

    signal wcnt    : integer range 0 to 7 := 0;
    signal ps_mask_q : std_logic_vector(3 downto 0) := "0000";
    -- Comparing against expect() in one cycle put the critical path at
    -- pat -> invert 32 bits -> compare -> increment err, for -1.5 ns of slack.
    -- Register the expected value and compare on the following cycle instead;
    -- 16 cycles per burst instead of 8 is free next to a 24-cycle command
    -- period. calib_r likewise breaks init_calib -> FSM condition.
    -- VERIFY BY SIGNATURE, not by buffer-and-compare.
    -- The compare-based version fought timing for five iterations: mux+compare
    -- was -3.1 ns, compare+counter-CE -1.6 ns, and splitting into three phases
    -- only got to +0.003 ns before the next edit swung it back to 71 MHz. The
    -- design was marginal and each fix moved the bottleneck rather than
    -- removing it.
    --
    -- A MISR removes it: expect() is pure wiring plus one inversion level, the
    -- difference is one XOR level, and folding it into a rotating signature is
    -- one more. Three levels total, no 8:1 mux, no wide counter enable, no
    -- second pass. sig ends at zero if and only if every beat matched; the
    -- rotation makes cancelling errors effectively impossible.
    signal sig0, sig1 : std_logic_vector(31 downto 0) := (others => '0');


    signal calib_r : std_logic := '0';
    -- bidx -> "is this the last burst?" -> state -> cyc_lo reset closed at
    -- +0.003 ns, i.e. with no margin worth having. bidx is stable for the whole
    -- CMD_PERIOD gap before either GAP state tests it, so a one-cycle-stale
    -- registered flag is safe and takes the 17-bit compare off the path.
    signal bidx_last : std_logic := '0';
    signal gap_ctr : integer range 0 to 1023 := 0;
    signal ok      : std_logic := '1';
    signal lat_ctr : integer range 0 to 255 := 0;
    signal lat_val : integer range 0 to 255 := 0;

    signal bidx    : unsigned(17 downto 0) := (others => '0');   -- burst index
    signal pat     : std_logic := '0';                           -- 0 = A, 1 = ~A
    -- Free-running: every reset of this counter added a mux, and the last one
    -- put init_calib -> cyc_lo on the critical path. Snapshot it at the phase
    -- boundaries instead and let the host subtract.
    signal cyc_lo  : unsigned(31 downto 0) := (others => '0');
    signal t_beg, t_fill, t_ver : unsigned(31 downto 0) := (others => '0');
    signal align0, align8 : std_logic_vector(31 downto 0) := (others => '0');
    signal ind_both, ind_one : integer range 0 to 255 := 0;
    signal emit_i  : integer range 0 to 15 := 0;

    -- base address of the current burst: 16 halfwords per burst
    function base_of(b : unsigned) return std_logic_vector is
    begin
        return std_logic_vector(resize(b(16 downto 0) & "0000", 21));
    end function;

    -- address-in-address payload: beat i of the burst at base carries the base
    -- and its own index, so a wrong address reads back as a wrong value.
    function expect(b : unsigned; i : integer; invert : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0);
    begin
        v := X"00" & base_of(b) & std_logic_vector(to_unsigned(i, 3));
        if invert = '1' then v := not v; end if;
        return v;
    end function;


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
            when T_FRQM => s := ('F','R','Q','M');
            when T_FRQP => s := ('F','R','Q','P');
            when T_LAT  => s := ('L','A','T',' ');
            when T_AL4  => s := ('A','L','4',' ');   -- read at addr 4
            when T_AL8  => s := ('A','L','8',' ');   -- read at addr 8
            when T_IND  => s := ('I','N','D',' ');   -- both<<16 | one
            when T_MSK  => s := ('M','S','K',' ');   -- per-beat data_mask
            when T_PAT  => s := ('P','A','T',' ');   -- 0 = addr-in-addr, 1 = ~
            when T_ER0  => s := ('E','R','0',' ');
            when T_ER1  => s := ('E','R','1',' ');
            when T_TFL  => s := ('T','F','L',' ');   -- fill cycles
            when T_TVR  => s := ('T','V','R',' ');   -- verify cycles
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
            if gate_ctr = GATE_CYCLES - 1 and freq_ready = '0' then
                -- measure ONCE, then freeze: makes the 32-bit values static
                -- before the other domain ever looks at them
                gate_ctr   <= (others => '0');
                mfreq      <= mcount;
                pfreq      <= pcount;
                mcount     <= (others => '0');
                pcount     <= (others => '0');
                freq_ready <= '1';
            elsif freq_ready = '1' then
                null;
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
            state <= S_WAIT_CALIB;
            req_tog <= '0'; rec_pending <= '0'; cmd_en_q <= "00";
            bidx <= (others => '0'); pat <= '0';
            sig0 <= (others => '0'); sig1 <= (others => '0');
        elsif rising_edge(ps_clk) then
            cmd_en_q <= "00";
            ack_s1 <= ack_tog; ack_s2 <= ack_s1; ack_s3 <= ack_s2;
            frdy_s1 <= freq_ready; frdy_s2 <= frdy_s1;
            calib_r <= calib_done;
            if bidx = N_BURSTS - 1 then bidx_last <= '1'; else bidx_last <= '0'; end if;
            cyc_lo <= cyc_lo + 1;

            if rec_pending = '1' then
                if ack_s3 /= ack_s2 then rec_pending <= '0'; end if;
            else
                case state is

                when S_WAIT_CALIB =>
                    if calib_r = '1' and frdy_s2 = '1' then
                        state <= S_SYNC;
                    end if;

                when S_SYNC =>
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
                    bidx <= (others => '0'); wcnt <= 0;
                    state <= S_A_WR;

                -- ============================ T3: burst alignment
                -- Write ONE known burst at address 0 (halfwords 0..15), then
                -- read at address 4 and at address 8, both INSIDE that burst.
                -- If a burst starts at `addr`, the first beat read at 4 is
                -- halfwords 4,5 = 00050004. If bursts snap to the aligned
                -- boundary it is halfwords 0,1 = 00010000 instead -- and then
                -- burst size is latency-bearing, which decides whether 64-byte
                -- bursts could ever be worth considering (PSRAM_IP_SETUP 4a).
                when S_A_WR =>
                    cmd_q <= "11"; addr_q <= (others => '0');
                    if wcnt = 0 then cmd_en_q <= "11"; end if;
                    wr_q <= std_logic_vector(to_unsigned(2*wcnt + 1, 16)) &
                            std_logic_vector(to_unsigned(2*wcnt, 16));
                    if wcnt = 7 then wcnt <= 0; gap_ctr <= 0; state <= S_A_GAP;
                    else wcnt <= wcnt + 1; end if;

                when S_A_GAP =>
                    if gap_ctr = CMD_PERIOD then gap_ctr <= 0; state <= S_A_RD4;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_A_RD4 =>
                    cmd_q <= "00"; cmd_en_q <= "01";
                    addr_q <= std_logic_vector(to_unsigned(4, 21));
                    cap_idx <= 0; lat_ctr <= 0; state <= S_A_CAP4;

                when S_A_CAP4 =>
                    if ps_valid(0) = '0' and cap_idx = 0 then
                        lat_ctr <= lat_ctr + 1;
                    end if;
                    if ps_valid(0) = '1' then
                        if cap_idx = 0 then
                            align0 <= ps_rd0; lat_val <= lat_ctr;
                        end if;
                        if cap_idx = 7 then
                            cap_idx <= 0; gap_ctr <= 0; state <= S_A_GAP8;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                when S_A_GAP8 =>
                    if gap_ctr = CMD_PERIOD then gap_ctr <= 0; state <= S_A_RD8;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_A_RD8 =>
                    cmd_q <= "00"; cmd_en_q <= "01";
                    addr_q <= std_logic_vector(to_unsigned(8, 21));
                    cap_idx <= 0; state <= S_A_CAP8;

                when S_A_CAP8 =>
                    if ps_valid(0) = '1' then
                        if cap_idx = 0 then align8 <= ps_rd0; end if;
                        if cap_idx = 7 then
                            cap_idx <= 0; gap_ctr <= 0; ind_both <= 0;
                            state <= S_I_BOTH;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                -- ============================ T4: channel independence
                -- Command BOTH channels in the same cycle and time to the last
                -- beat; then command channel 0 alone and time that. If the two
                -- are equal the channels really are independent, which is the
                -- premise of the phase-4 burst interleave (section 2.3).
                when S_I_BOTH =>
                    cmd_q <= "00"; cmd_en_q <= "11";
                    addr_q <= (others => '0');
                    cap_idx <= 0; lat_ctr <= 0; state <= S_I_CAPB;

                when S_I_CAPB =>
                    lat_ctr <= lat_ctr + 1;
                    if ps_valid(0) = '1' then
                        if cap_idx = 7 then
                            ind_both <= lat_ctr; cap_idx <= 0;
                            gap_ctr <= 0; state <= S_I_GAP;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                when S_I_GAP =>
                    if gap_ctr = CMD_PERIOD then gap_ctr <= 0; state <= S_I_ONE;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_I_ONE =>
                    cmd_q <= "00"; cmd_en_q <= "01";
                    addr_q <= (others => '0');
                    cap_idx <= 0; lat_ctr <= 0; state <= S_I_CAPO;

                when S_I_CAPO =>
                    lat_ctr <= lat_ctr + 1;
                    if ps_valid(0) = '1' then
                        if cap_idx = 7 then
                            ind_one <= lat_ctr; cap_idx <= 0; wcnt <= 0;
                            state <= S_M_WR1;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                -- ==================== T6: PER-BEAT data_mask ====================
                -- THE ONE THING PHASE 1 ASSUMED RATHER THAN MEASURED, and both
                -- psram_controller and the write-combining policy depend on it.
                -- A Kronos word store drives 8 beats and masks 7 of them; if the
                -- mask is not honoured PER BEAT, every store corrupts 28
                -- neighbouring bytes.
                --
                -- Write pattern A over a whole burst unmasked, then rewrite the
                -- SAME burst with pattern B and the mask OPEN on beat 3 only.
                -- Three outcomes, all distinguishable in the read-back:
                --   beat3 = B, others = A   -> per-beat masking WORKS
                --   every beat = B          -> mask ignored entirely
                --   every beat = A          -> mask blocks everything
                when S_M_WR1 =>
                    cmd_q <= "11";
                    addr_q <= std_logic_vector(to_unsigned(16#40#, 21));
                    if wcnt = 0 then cmd_en_q <= "11"; end if;
                    ps_mask_q <= "0000";                    -- all beats written
                    wr_q <= X"AAAA" & X"000" & std_logic_vector(to_unsigned(wcnt,4));
                    if wcnt = 7 then wcnt <= 0; gap_ctr <= 0; state <= S_M_G1;
                    else wcnt <= wcnt + 1; end if;

                when S_M_G1 =>
                    if gap_ctr = CMD_PERIOD then gap_ctr <= 0; state <= S_M_WR2;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_M_WR2 =>
                    cmd_q <= "11";
                    addr_q <= std_logic_vector(to_unsigned(16#40#, 21));
                    if wcnt = 0 then cmd_en_q <= "11"; end if;
                    if wcnt = 3 then ps_mask_q <= "0000";   -- this beat only
                    else             ps_mask_q <= "1111"; end if;
                    wr_q <= X"BBBB" & X"000" & std_logic_vector(to_unsigned(wcnt,4));
                    if wcnt = 7 then wcnt <= 0; gap_ctr <= 0; state <= S_M_G2;
                    else wcnt <= wcnt + 1; end if;

                when S_M_G2 =>
                    if gap_ctr = CMD_PERIOD then gap_ctr <= 0; state <= S_M_RD;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_M_RD =>
                    cmd_q <= "00"; cmd_en_q <= "01";
                    addr_q <= std_logic_vector(to_unsigned(16#40#, 21));
                    ps_mask_q <= "0000";
                    cap_idx <= 0; state <= S_M_CAP;

                when S_M_CAP =>
                    if ps_valid(0) = '1' then
                        burst_buf(cap_idx) <= ps_rd0;
                        if cap_idx = 7 then
                            cap_idx <= 0; idx <= 0; state <= S_M_EMIT;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                when S_M_EMIT =>
                    -- beats 2, 3, 4: the masked-open beat and its neighbours
                    tag <= T_MSK; val <= burst_buf(idx + 2);
                    req_tog <= not req_tog; rec_pending <= '1';
                    if idx = 2 then
                        idx <= 0;
                        bidx <= (others => '0'); wcnt <= 0; pat <= '0';
                            t_beg <= cyc_lo;
                            sig0 <= (others => '0'); sig1 <= (others => '0');
                            t_beg <= cyc_lo;
                            state <= S_F_WR;
                    else idx <= idx + 1; end if;

                -- ============================ T5: full-array integrity
                -- Address-in-address over ALL 2**21 addresses of BOTH channels,
                -- then the complement, so stuck-at faults that the first
                -- pattern happens to match are still caught. This is also the
                -- capacity/aliasing test: if the upper half aliased onto the
                -- lower, the read-back would carry the wrong base address and
                -- count as an error.
                when S_F_WR =>
                    cmd_q <= "11"; addr_q <= base_of(bidx);
                    if wcnt = 0 then cmd_en_q <= "11"; end if;
                    wr_q <= expect(bidx, wcnt, pat);
                    if wcnt = 7 then wcnt <= 0; gap_ctr <= 0; state <= S_F_GAP;
                    else wcnt <= wcnt + 1; end if;

                when S_F_GAP =>
                    if gap_ctr = CMD_PERIOD then
                        gap_ctr <= 0;
                        if bidx_last = '1' then
                            t_fill <= cyc_lo;
                            bidx <= (others => '0');
                            state <= S_V_RD;
                        else
                            bidx <= bidx + 1; state <= S_F_WR;
                        end if;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_V_RD =>
                    cmd_q <= "00"; cmd_en_q <= "11";     -- read both channels
                    addr_q <= base_of(bidx);
                    cap_idx <= 0; state <= S_V_CAP;

                -- Capture is the ONLY thing racing the beats, so it does
                -- nothing but store. Comparing here as well -- two 32-bit
                -- compares against a computed expected value, feeding two
                -- counters, every cycle -- put ps_clk at 67.5 MHz against an
                -- 82.93 MHz requirement. Split into a dumb capture and a
                -- leisurely compare and both paths are short.
                when S_V_CAP =>
                    if ps_valid(0) = '1' then
                        sig0 <= (sig0(30 downto 0) & sig0(31))
                                xor ps_rd0 xor expect(bidx, cap_idx, pat);
                        sig1 <= (sig1(30 downto 0) & sig1(31))
                                xor ps_rd1 xor expect(bidx, cap_idx, pat);
                        -- no sticky mismatch flag: a 32-bit compare feeding a
                        -- flip-flop enable was the last -0.64 ns path, and the
                        -- signature already answers pass/fail on its own.
                        if cap_idx = 7 then
                            cap_idx <= 0; gap_ctr <= 0; state <= S_V_GAP;
                        else cap_idx <= cap_idx + 1; end if;
                    end if;

                when S_V_GAP =>
                    if gap_ctr = 3 then
                        gap_ctr <= 0;
                        if bidx_last = '1' then
                            t_ver <= cyc_lo;
                            bidx  <= (others => '0');
                            emit_i <= 0;
                            state <= S_T5_EMIT;
                        else
                            bidx <= bidx + 1; state <= S_V_RD;
                        end if;
                    else gap_ctr <= gap_ctr + 1; end if;

                when S_T5_EMIT =>
                    case emit_i is
                        when 0 => tag <= T_LAT;
                                  val <= std_logic_vector(to_unsigned(lat_val, 32));
                        when 1 => tag <= T_AL4; val <= align0;
                        when 2 => tag <= T_AL8; val <= align8;
                        when 3 => tag <= T_IND;
                                  val <= std_logic_vector(to_unsigned(ind_both, 16)) &
                                         std_logic_vector(to_unsigned(ind_one, 16));
                        when 4 => tag <= T_PAT;
                                  val <= X"0000000" & "000" & pat;
                        when 5 => tag <= T_ER0; val <= sig0;   -- must be 0
                        when 6 => tag <= T_ER1; val <= sig1;   -- must be 0
                        -- raw snapshots; the host subtracts. Doing the
                        -- subtraction here put t_fill -> val on the critical
                        -- path, which is absurd for a number nobody reads for
                        -- another 200 microseconds.
                        when 7 => tag <= T_TFL; val <= std_logic_vector(t_fill);
                        when others => tag <= T_TVR; val <= std_logic_vector(t_ver);
                    end case;
                    req_tog <= not req_tog; rec_pending <= '1';
                    if emit_i = 8 then
                        emit_i <= 0;
                        if pat = '0' then
                            pat <= '1';
                            bidx <= (others => '0'); wcnt <= 0;
                            sig0 <= (others => '0'); sig1 <= (others => '0');
                            t_beg <= cyc_lo;
                            state <= S_F_WR;
                        else
                            state <= S_DONE;
                        end if;
                    else emit_i <= emit_i + 1; end if;

                when S_DONE =>
                    tag <= T_DONE; val <= X"0000000" & "000" & calib_r;
                    req_tog <= not req_tog; rec_pending <= '1';
                    state <= S_IDLE;

                when S_IDLE =>
                    rerun_ctr <= rerun_ctr + 1;
                    if rerun_ctr = 0 then
                        pat <= '0'; state <= S_SYNC;
                    end if;

                end case;
            end if;
        end if;
    end process;


    ps_cmd <= cmd_q;  ps_cmd_en <= cmd_en_q;
    ps_addr0 <= addr_q; ps_addr1 <= addr_q;
    ps_wr0 <= wr_q;     ps_wr1 <= wr_q;
    ps_mask0 <= ps_mask_q;               -- active low; T6 varies it PER BEAT
    ps_mask1 <= ps_mask_q;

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
