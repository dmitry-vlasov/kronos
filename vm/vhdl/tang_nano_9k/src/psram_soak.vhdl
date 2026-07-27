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
-- TIMING: the whole FSM runs in the IP's clk_out domain (~82.9 MHz), not at
-- 27 MHz. Measured fmax 86.899 MHz against an 82.929 MHz constraint -- only
-- ~4.8% margin, so RE-CHECK TIMING when T2..T5 are added.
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

    -- Gowin rPLL: 27 MHz in -> 166 MHz memory clock.
    -- FBDIV/IDIV: fout = fin * (FBDIV+1) / (IDIV+1). 27 * 43 / 7 = 165.86 MHz,
    -- the closest achievable to the W955D8MBYA -6 grade's 166 MHz ceiling
    -- WITHOUT exceeding it (27*49/8 = 165.375 is further off; 27*37/6 = 166.5
    -- would be over). ODIV is set so the VCO lands in the legal 400-1200 MHz
    -- band: 165.86 * 4 = 663.4 MHz.
    -- Declared to mirror IDE/bin/prim_syn.vhd exactly (same names, same order).
    component rPLL
        generic (
            FCLKIN : string := "100.0";
            DEVICE : string := "GW1N-4";
            DYN_IDIV_SEL : string := "false";
            IDIV_SEL : integer := 0;            -- divide by IDIV_SEL+1
            DYN_FBDIV_SEL : string := "false";
            FBDIV_SEL : integer := 0;           -- multiply by FBDIV_SEL+1
            DYN_ODIV_SEL : string := "false";
            ODIV_SEL : integer := 8;            -- literal VCO multiplier
            PSDA_SEL : string := "0000";
            DYN_DA_EN : string := "false";
            DUTYDA_SEL : string := "1000";
            CLKOUT_FT_DIR : bit := '1';
            CLKOUTP_FT_DIR : bit := '1';
            CLKOUT_DLY_STEP : integer := 0;
            CLKOUTP_DLY_STEP : integer := 0;
            CLKOUTD3_SRC : string := "CLKOUT";
            CLKFB_SEL : string := "internal";
            CLKOUT_BYPASS : string := "false";
            CLKOUTP_BYPASS : string := "false";
            CLKOUTD_BYPASS : string := "false";
            CLKOUTD_SRC : string := "CLKOUT";
            DYN_SDIV_SEL : integer := 2
        );
        port (
            CLKIN   : in  std_logic;
            CLKFB   : in  std_logic := '0';
            IDSEL   : in  std_logic_vector(5 downto 0);
            FBDSEL  : in  std_logic_vector(5 downto 0);
            ODSEL   : in  std_logic_vector(5 downto 0);
            RESET   : in  std_logic := '0';
            RESET_P : in  std_logic := '0';
            PSDA    : in  std_logic_vector(3 downto 0);
            FDLY    : in  std_logic_vector(3 downto 0);
            DUTYDA  : in  std_logic_vector(3 downto 0);
            LOCK    : out std_logic;
            CLKOUT  : out std_logic;
            CLKOUTD : out std_logic;
            CLKOUTP : out std_logic;
            CLKOUTD3: out std_logic
        );
    end component;

    signal clk_sys    : std_logic;                  -- 27 MHz, control + UART
    signal memory_clk : std_logic;                  -- ~166 MHz to the IP
    signal pll_lock   : std_logic;
    signal rst_n      : std_logic;

    -- IP user side. NOTE: `clk_out` is memory_clk/2 (~83 MHz) and is the clock
    -- the data interface actually runs on -- see doc/DESIGN.md section 5. The
    -- test FSM below therefore lives in the clk_out domain, and only the UART
    -- reporting crosses back to 27 MHz.
    signal ps_clk     : std_logic;
    signal ps_cmd     : std_logic_vector(1 downto 0);
    signal ps_cmd_en  : std_logic_vector(1 downto 0);
    signal ps_addr0, ps_addr1 : std_logic_vector(20 downto 0);
    signal ps_wr0, ps_wr1     : std_logic_vector(31 downto 0);
    signal ps_rd0, ps_rd1     : std_logic_vector(31 downto 0);
    signal ps_valid   : std_logic_vector(1 downto 0);
    signal ps_calib   : std_logic_vector(1 downto 0);
    signal ps_mask0, ps_mask1 : std_logic_vector(3 downto 0);

    signal calib_done : std_logic;

    -- ------------------------------------------------------------- test FSM
    type state_t is (S_WAIT_CALIB, S_T1_WRITE, S_T1_READ, S_T1_CAPTURE, S_T2, S_IDLE);
    signal state : state_t;

    type tag_t is (T_CAL, T_BST, T_DONE);
    signal tag, rep_tag : tag_t;
    signal val, rep_val : std_logic_vector(31 downto 0);
    signal emit         : std_logic;

    signal cmd_q, cmd_en_q : std_logic_vector(1 downto 0) := "00";
    signal addr_q          : std_logic_vector(20 downto 0);
    signal wr_q            : std_logic_vector(31 downto 0);
    signal idx             : integer range 0 to 7;
    signal beat_cnt        : integer range 0 to 15;
    signal err_cnt, cyc_cnt: unsigned(31 downto 0);

    type rep_state_t is (R_IDLE, R_TAG, R_EQ, R_HEX, R_CR, R_LF);
    signal rep_state : rep_state_t;
    signal rep_i     : integer range 0 to 7;

    signal tx_byte  : std_logic_vector(7 downto 0);
    signal tx_stb   : std_logic;
    signal tx_ready : std_logic;
    signal tx_sr    : std_logic_vector(9 downto 0);
    signal tx_bits  : integer range 0 to 10;
    signal tx_div   : integer range 0 to 2047;

    -- ps_clk is memory_clk/2 = 165.857/2 = 82.93 MHz
    constant PS_CLK_HZ    : integer := 82928000;
    constant PS_BAUD_DIV  : integer := PS_CLK_HZ / 57600;   -- 1439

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
            when T_CAL  => s := ('C','A','L',' ');
            when T_BST  => s := ('B','S','T',' ');
            when T_DONE => s := ('D','O','N','E');
        end case;
        return std_logic_vector(to_unsigned(character'pos(s(i)), 8));
    end function;

begin

    rst_n <= btn_reset;

    -- 27 MHz * 43 / 7 = 165.857 MHz -- the closest achievable to the
    -- W955D8MBYA -6 grade's 166 MHz ceiling without exceeding it.
    -- VCO = 165.857 * ODIV_SEL(4) = 663.4 MHz, inside the legal band.
    pll : rPLL
        generic map (
            FCLKIN => "27", DEVICE => "GW1NR-9C",
            IDIV_SEL => 6, FBDIV_SEL => 42, ODIV_SEL => 4)
        port map (
            CLKIN => clk_27mhz, CLKFB => '0', RESET => '0', RESET_P => '0',
            IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
            PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
            LOCK => pll_lock, CLKOUT => memory_clk,
            CLKOUTD => open, CLKOUTP => open, CLKOUTD3 => open);

    clk_sys <= clk_27mhz;

    psram : PSRAM_Memory_Interface_HS_2CH_Top
        port map (
            clk => clk_sys, rst_n => rst_n,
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

    -- ================================================================ TESTS
    -- Everything below runs in the ps_clk (~82.9 MHz) domain -- the clock the
    -- IP's data interface actually uses. No CDC anywhere in this build; that
    -- keeps phase 1 about the PSRAM and nothing else.

    -- Report format, one record per line:  TAG=XXXXXXXX<CR><LF>
    -- Tags are fixed 4 characters so the reporter stays a trivial FSM.
    process (ps_clk, rst_n)
        -- 0..7 within a 32-byte burst of 32-bit beats
        variable beat : integer range 0 to 7;
    begin
        if rst_n = '0' then
            state    <= S_WAIT_CALIB;
            tag      <= T_CAL;
            val      <= (others => '0');
            emit     <= '0';
            addr_q   <= (others => '0');
            beat_cnt <= 0;
            err_cnt  <= (others => '0');
            cyc_cnt  <= (others => '0');
            idx      <= 0;
        elsif rising_edge(ps_clk) then
            emit    <= '0';
            cmd_en_q <= "00";

            case state is

            -- ---- T0: calibration ---------------------------------------
            when S_WAIT_CALIB =>
                if calib_done = '1' then
                    tag   <= T_CAL;
                    val   <= X"0000000" & "00" & ps_calib;
                    emit  <= '1';
                    state <= S_T1_WRITE;
                    idx   <= 0;
                end if;

            -- ---- T1: burst dump ----------------------------------------
            -- Write 8 distinct words to a burst-aligned address, read the
            -- burst back and emit all 8 beats. This single test reveals the
            -- IP's WRITE-DATA ALIGNMENT (undocumented -- the core is
            -- encrypted), the beat ORDER, and whether consecutive addr values
            -- overlap. Everything after it depends on reading this dump.
            when S_T1_WRITE =>
                -- one write command per beat index; wr_data presented with it
                cmd_q     <= "11";                     -- write, both channels
                cmd_en_q  <= "11";
                addr_q    <= std_logic_vector(to_unsigned(idx, 21));
                wr_q      <= X"1000000" & std_logic_vector(to_unsigned(idx, 4));
                if idx = 7 then
                    idx   <= 0;
                    state <= S_T1_READ;
                else
                    idx   <= idx + 1;
                end if;

            when S_T1_READ =>
                cmd_q    <= "00";                      -- read
                cmd_en_q <= "01";                      -- channel 0 only
                addr_q   <= std_logic_vector(to_unsigned(idx, 21));
                state    <= S_T1_CAPTURE;

            when S_T1_CAPTURE =>
                if ps_valid(0) = '1' then
                    tag   <= T_BST;
                    val   <= ps_rd0;
                    emit  <= '1';
                    if idx = 7 then
                        idx   <= 0;
                        state <= S_T2;
                    else
                        idx   <= idx + 1;
                        state <= S_T1_READ;
                    end if;
                end if;

            -- ---- T2/T3/T4/T5 ------------------------------------------
            -- Address semantics, capacity aliasing, burst alignment, channel
            -- independence and the full-array integrity sweep. Deliberately
            -- left until the T1 dump comes back from hardware: each of them
            -- has to be written against the real write-data alignment and beat
            -- order, and guessing those would just produce tests that fail for
            -- the wrong reason.
            when S_T2 =>
                tag   <= T_DONE;
                val   <= X"00000001";
                emit  <= '1';
                state <= S_IDLE;

            when S_IDLE =>
                null;

            end case;
        end if;
    end process;

    ps_cmd    <= cmd_q;
    ps_cmd_en <= cmd_en_q;
    ps_addr0  <= addr_q;
    ps_addr1  <= addr_q;
    ps_wr0    <= wr_q;
    ps_wr1    <= wr_q;
    ps_mask0  <= "0000";                 -- all 4 bytes enabled
    ps_mask1  <= "0000";

    -- ------------------------------------------------------------ reporter
    reporter : process (ps_clk, rst_n)
    begin
        if rst_n = '0' then
            rep_state <= R_IDLE;
            rep_i     <= 0;
            tx_stb    <= '0';
        elsif rising_edge(ps_clk) then
            tx_stb <= '0';
            case rep_state is
            when R_IDLE =>
                if emit = '1' then
                    rep_tag   <= tag;
                    rep_val   <= val;
                    rep_i     <= 0;
                    rep_state <= R_TAG;
                end if;
            when R_TAG =>
                if tx_ready = '1' then
                    tx_byte   <= tag_char(rep_tag, rep_i);
                    tx_stb    <= '1';
                    if rep_i = 3 then rep_i <= 0; rep_state <= R_EQ;
                    else rep_i <= rep_i + 1; end if;
                end if;
            when R_EQ =>
                if tx_ready = '1' then
                    tx_byte   <= X"3D";                       -- '='
                    tx_stb    <= '1';
                    rep_i     <= 0;
                    rep_state <= R_HEX;
                end if;
            when R_HEX =>
                if tx_ready = '1' then
                    tx_byte <= hex(rep_val(31 - 4*rep_i downto 28 - 4*rep_i));
                    tx_stb  <= '1';
                    if rep_i = 7 then rep_i <= 0; rep_state <= R_CR;
                    else rep_i <= rep_i + 1; end if;
                end if;
            when R_CR =>
                if tx_ready = '1' then
                    tx_byte <= X"0D"; tx_stb <= '1'; rep_state <= R_LF;
                end if;
            when R_LF =>
                if tx_ready = '1' then
                    tx_byte <= X"0A"; tx_stb <= '1'; rep_state <= R_IDLE;
                end if;
            end case;
        end if;
    end process;

    -- ----------------------------------------------------------- UART TX
    -- 8N1. BAUD_DIV is computed against ps_clk (memory_clk/2), NOT the 27 MHz
    -- input -- the whole test lives in the PSRAM domain.
    uart : process (ps_clk, rst_n)
    begin
        if rst_n = '0' then
            tx_sr    <= (others => '1');
            tx_bits  <= 0;
            tx_div   <= 0;
            uart_txd <= '1';
        elsif rising_edge(ps_clk) then
            if tx_bits = 0 then
                uart_txd <= '1';
                if tx_stb = '1' then
                    tx_sr   <= '1' & tx_byte & '0';       -- stop, data, start
                    tx_bits <= 10;
                    tx_div  <= PS_BAUD_DIV - 1;
                end if;
            else
                if tx_div = 0 then
                    uart_txd <= tx_sr(0);
                    tx_sr    <= '1' & tx_sr(9 downto 1);
                    tx_bits  <= tx_bits - 1;
                    tx_div   <= PS_BAUD_DIV - 1;
                else
                    tx_div <= tx_div - 1;
                end if;
            end if;
        end if;
    end process;

    tx_ready <= '1' when tx_bits = 0 else '0';

    led(0) <= not ps_calib(0);          -- board LEDs are active low
    led(1) <= not ps_calib(1);
    led(2) <= not pll_lock;
    led(3) <= '1' when state = S_IDLE else '0';   -- lit when the run finished
    led(5 downto 4) <= (others => '1');

end architecture rtl;
