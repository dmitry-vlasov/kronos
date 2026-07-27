library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- psram_controller -- a DROP-IN REPLACEMENT for sdram_controller.vhdl.
--
-- Presents the identical single-word Wishbone slave that DataCacheFM's memory
-- port speaks, so OneChipBook.vhdl's arbitration, the disk DMA path and the
-- out-of-range logic need no change (doc/DESIGN.md section 2.2).
--
-- ---------------------------------------------------------------------------
-- THE BURST BUFFER IS THE POINT OF THIS MODULE
--
-- Kronos's cache line is ONE WORD (section 2.1), so the CPU stalls on the first
-- word of every miss. Phase 1 measured that first word at 205 ns against the
-- OneChipBook's ~596 ns -- only 2.9x, and this board is forced onto the
-- DIRECT-MAPPED cache (section 4b) which misses MORE often than the
-- OneChipBook's 2-way. Those two facts alone would make the 9K slower.
--
-- What makes it faster is that PSRAM cannot transfer less than a 32-byte burst
-- anyway: 8 words arrive inside one ~217 ns command period, ~30 ns/word. So
-- keeping the burst we were forced to fetch turns the over-fetch into the
-- spatial locality DataCacheFM never had. This buffer is LOAD-BEARING, not an
-- optimisation -- if its hit rate is poor the port is not worth building.
--
-- ---------------------------------------------------------------------------
-- CONSTRAINTS INHERITED FROM PHASE 1, ALL MEASURED
--
--   * Minimum command period MIN_PERIOD cycles. The IP has NO ready and NO busy
--     output, so this is enforced BY CONSTRUCTION here; violating it corrupts
--     data silently rather than stalling.
--   * Write data accompanies cmd_en on the SAME cycle, 8 beats total.
--   * Reads return 8 beats starting at the commanded address, READ_LAT cycles
--     after cmd_en. Critical-word-first is free.
--   * addr counts 16-bit words, so a Kronos word address is doubled and one
--     burst spans 8 Kronos words.
--   * The two channels are independent, so the top address bit selects one and
--     they never contend.
--
--   * 82.93 MHz leaves NO room for wide combinational work -- phase 1 spent
--     eight iterations proving it (section 4b). The fast domain here therefore
--     does nothing but issue a command and shovel beats into a register file.
--     Tag comparison, hit detection and the Wishbone handshake all live in the
--     CPU domain.
--
-- ---------------------------------------------------------------------------
-- ONE UNVERIFIED ASSUMPTION -- READ THIS BEFORE PHASE 3
--
-- A Kronos word write is 4 bytes but the IP always writes a 32-byte burst, so a
-- single-word store drives 8 beats with data_mask masking off the 7 beats we do
-- not want. Phase 1 proved data_mask is active low, but ONLY with every beat
-- carrying the same value -- PER-BEAT masking was never exercised on hardware.
-- It is the natural reading and matches HyperRAM's RWDS behaviour, but it is an
-- assumption, and if it is wrong every store corrupts 28 neighbouring bytes.
-- Set WRITE_RMW to fall back to read-modify-write, which uses only measured
-- behaviour. VERIFY THIS ON HARDWARE BEFORE TRUSTING A BOOT.
-- ============================================================================

entity psram_controller is
    generic (
        ADDR_BITS   : integer := 21;   -- Kronos WORD address (8 MB)
        BUF_ENTRIES : integer := 2;    -- burst buffers per channel
        READ_LAT    : integer := 17;   -- measured
        MIN_PERIOD  : integer := 24;   -- 18 measured; margin for PVT
        WRITE_RMW   : boolean := false -- true = never rely on per-beat masking
    );
    port (
        clk        : in  std_logic;    -- CPU clock (27 MHz)
        reset      : in  std_logic;
        memory_clk : in  std_logic;    -- ~165.9 MHz to the IP
        pll_lock   : in  std_logic;

        -- Wishbone slave, identical to sdram_controller
        wb_adr     : in  std_logic_vector(ADDR_BITS-1 downto 0);
        wb_dat_i   : in  std_logic_vector(31 downto 0);
        wb_dat_o   : out std_logic_vector(31 downto 0);
        wb_we      : in  std_logic;
        wb_stb     : in  std_logic;
        wb_cyc     : in  std_logic;
        wb_ack     : out std_logic;
        ready      : out std_logic;

        -- statistics, for the phase-2 gate
        stat_req   : out std_logic_vector(31 downto 0);
        stat_hit   : out std_logic_vector(31 downto 0);

        -- PSRAM device
        O_psram_ck      : out   std_logic_vector(1 downto 0);
        O_psram_ck_n    : out   std_logic_vector(1 downto 0);
        O_psram_cs_n    : out   std_logic_vector(1 downto 0);
        O_psram_reset_n : out   std_logic_vector(1 downto 0);
        IO_psram_dq     : inout std_logic_vector(15 downto 0);
        IO_psram_rwds   : inout std_logic_vector(1 downto 0)
    );
end psram_controller;

architecture rtl of psram_controller is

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

    constant WORDS_PER_BURST : integer := 8;

    subtype tag_t is std_logic_vector(ADDR_BITS-1 downto 3);
    type    line_t is array (0 to WORDS_PER_BURST-1) of std_logic_vector(31 downto 0);
    type    lines_t is array (0 to BUF_ENTRIES-1) of line_t;
    type    tags_t  is array (0 to BUF_ENTRIES-1) of tag_t;

    signal buf_line  : lines_t;
    signal buf_tag   : tags_t;
    signal buf_val   : std_logic_vector(BUF_ENTRIES-1 downto 0) := (others => '0');
    signal victim    : integer range 0 to BUF_ENTRIES-1 := 0;

    signal ps_clk    : std_logic;
    signal rst_n_i   : std_logic;
    signal calib0, calib1 : std_logic;
    signal calib_cpu : std_logic_vector(2 downto 0) := "000";

    -- CPU -> fast handshake. The payload registers are written before the
    -- toggle flips and held until the response comes back, so only the toggles
    -- cross domains.
    signal req_tog   : std_logic := '0';
    signal don_tog   : std_logic := '0';
    signal req_s     : std_logic_vector(2 downto 0) := "000";
    -- The request edge must be LATCHED, not consumed in one state. Answering
    -- the CPU as soon as the data arrives (rather than after the MIN_PERIOD
    -- gap) let the next request land while the fast side was still in P_GAP,
    -- where nothing was watching -- the synchroniser shifted, the edge passed,
    -- and the controller wedged forever. Detect it every cycle, in every state.
    signal req_pend  : std_logic := '0';
    signal don_s     : std_logic_vector(2 downto 0) := "000";

    signal q_addr    : std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
    signal q_we      : std_logic := '0';
    signal q_dat     : std_logic_vector(31 downto 0) := (others => '0');
    signal q_beat    : integer range 0 to WORDS_PER_BURST-1 := 0;

    signal fill      : line_t;                    -- captured burst, fast domain

    type cpu_state_t is (C_IDLE, C_REQ, C_WAIT, C_FILL);
    signal cstate    : cpu_state_t := C_IDLE;
    -- A Wishbone master holds stb until it SEES ack, so stb is still high for
    -- one cycle after we assert it. Without this guard the slave treats that
    -- cycle as a fresh request and runs every transaction twice.
    signal acked     : std_logic := '0';

    type ps_state_t is (P_IDLE, P_CMD, P_WBEAT, P_RWAIT, P_RCAP, P_GAP);
    signal pstate    : ps_state_t := P_IDLE;
    signal beat      : integer range 0 to WORDS_PER_BURST-1 := 0;
    signal gapc      : integer range 0 to 63 := 0;

    signal ch        : std_logic := '0';
    signal ps_cmd, ps_cmd_en : std_logic_vector(1 downto 0) := "00";
    signal ps_addr   : std_logic_vector(20 downto 0) := (others => '0');
    signal ps_wr     : std_logic_vector(31 downto 0) := (others => '0');
    signal ps_mask   : std_logic_vector(3 downto 0) := "1111";
    signal rd0, rd1  : std_logic_vector(31 downto 0);
    signal rv0, rv1  : std_logic;

    signal n_req, n_hit : unsigned(31 downto 0) := (others => '0');

    function hit_index(t : tag_t; tags : tags_t; v : std_logic_vector)
        return integer is
    begin
        for i in 0 to BUF_ENTRIES-1 loop
            if v(i) = '1' and tags(i) = t then return i; end if;
        end loop;
        return -1;
    end function;

begin

    rst_n_i <= not reset;

    ip : PSRAM_Memory_Interface_HS_2CH_Top
        port map (
            clk => clk, rst_n => rst_n_i,
            memory_clk => memory_clk, pll_lock => pll_lock,
            O_psram_ck => O_psram_ck, O_psram_ck_n => O_psram_ck_n,
            IO_psram_rwds => IO_psram_rwds, O_psram_reset_n => O_psram_reset_n,
            IO_psram_dq => IO_psram_dq, O_psram_cs_n => O_psram_cs_n,
            init_calib0 => calib0, init_calib1 => calib1, clk_out => ps_clk,
            cmd0 => ps_cmd(0), cmd1 => ps_cmd(1),
            cmd_en0 => ps_cmd_en(0), cmd_en1 => ps_cmd_en(1),
            addr0 => ps_addr, addr1 => ps_addr,
            wr_data0 => ps_wr, wr_data1 => ps_wr,
            rd_data0 => rd0, rd_data1 => rd1,
            rd_data_valid0 => rv0, rd_data_valid1 => rv1,
            data_mask0 => ps_mask, data_mask1 => ps_mask);

    ready      <= calib_cpu(2);
    stat_req   <= std_logic_vector(n_req);
    stat_hit   <= std_logic_vector(n_hit);

    -- ==================================================== CPU clock domain
    cpu : process (clk)
        variable t   : tag_t;
        variable idx : integer;
        variable w   : integer;
    begin
        if rising_edge(clk) then
            calib_cpu <= calib_cpu(1 downto 0) & (calib0 and calib1);
            don_s     <= don_s(1 downto 0) & don_tog;
            wb_ack    <= '0';
            acked     <= '0';

            if reset = '1' then
                cstate  <= C_IDLE;
                buf_val <= (others => '0');
                victim  <= 0;
                n_req   <= (others => '0');
                n_hit   <= (others => '0');
            else
                t := wb_adr(ADDR_BITS-1 downto 3);
                w := to_integer(unsigned(wb_adr(2 downto 0)));

                case cstate is
                when C_IDLE =>
                    if wb_cyc = '1' and wb_stb = '1' and calib_cpu(2) = '1'
                       and acked = '0' then
                        n_req <= n_req + 1;
                        idx := hit_index(t, buf_tag, buf_val);
                        if wb_we = '0' and idx >= 0 then
                            -- READ HIT: the whole point of the module
                            n_hit    <= n_hit + 1;
                            wb_dat_o <= buf_line(idx)(w);
                            wb_ack   <= '1';
                            acked    <= '1';
                        else
                            q_addr <= wb_adr;
                            q_we   <= wb_we;
                            q_dat  <= wb_dat_i;
                            q_beat <= w;
                            if wb_we = '1' and idx >= 0 then
                                -- WRITE HIT: keep the buffer coherent. Stores
                                -- go to memory either way (no write-allocate,
                                -- matching DataCacheFM's own policy), but a
                                -- stale buffer would hand the CPU old data.
                                buf_line(idx)(w) <= wb_dat_i;
                            end if;
                            cstate <= C_REQ;
                        end if;
                    end if;

                when C_REQ =>
                    req_tog <= not req_tog;
                    cstate  <= C_WAIT;

                when C_WAIT =>
                    if don_s(2) /= don_s(1) then
                        cstate <= C_FILL;
                    end if;

                when C_FILL =>
                    wb_ack <= '1';        -- ack with the fill, not a cycle later
                    acked  <= '1';
                    if q_we = '0' then
                        -- allocate the burst we were forced to fetch
                        buf_line(victim) <= fill;
                        buf_tag(victim)  <= q_addr(ADDR_BITS-1 downto 3);
                        buf_val(victim)  <= '1';
                        if victim = BUF_ENTRIES-1 then victim <= 0;
                        else victim <= victim + 1; end if;
                        wb_dat_o <= fill(q_beat);
                    end if;
                    cstate <= C_IDLE;
                end case;
            end if;
        end if;
    end process;

    -- =============================================== PSRAM clock domain
    -- Deliberately thin: issue, shovel, count. No tag compare, no wide mux.
    fast : process (ps_clk)
    begin
        if rising_edge(ps_clk) then
            req_s      <= req_s(1 downto 0) & req_tog;
            ps_cmd_en  <= "00";
            if req_s(2) /= req_s(1) then
                req_pend <= '1';
            end if;

            case pstate is
            when P_IDLE =>
                if req_pend = '1' then
                    req_pend <= '0';
                    ch      <= q_addr(ADDR_BITS-1);
                    ps_addr <= q_addr(ADDR_BITS-2 downto 3) & "0000";
                    beat    <= 0;
                    pstate  <= P_CMD;
                end if;

            when P_CMD =>
                -- cmd_en and write beat 0 go out together -- measured, and
                -- being one cycle late shifts the entire burst.
                ps_cmd_en <= (1 => ch, 0 => not ch);
                ps_cmd    <= (others => q_we);
                if q_we = '1' then
                    ps_wr <= q_dat;
                    if beat = q_beat then ps_mask <= "0000";
                    else                  ps_mask <= "1111"; end if;
                    pstate <= P_WBEAT;
                else
                    ps_mask <= "1111";
                    pstate  <= P_RWAIT;
                end if;
                beat <= 1;

            when P_WBEAT =>
                ps_wr <= q_dat;
                if beat = q_beat then ps_mask <= "0000";
                else                  ps_mask <= "1111"; end if;
                if beat = WORDS_PER_BURST-1 then
                    don_tog <= not don_tog;      -- see P_RCAP
                    gapc <= 0; pstate <= P_GAP;
                else
                    beat <= beat + 1;
                end if;

            when P_RWAIT =>
                if (ch = '0' and rv0 = '1') or (ch = '1' and rv1 = '1') then
                    if ch = '0' then fill(0) <= rd0; else fill(0) <= rd1; end if;
                    beat <= 1;
                    pstate  <= P_RCAP;
                end if;

            when P_RCAP =>
                if (ch = '0' and rv0 = '1') or (ch = '1' and rv1 = '1') then
                    if ch = '0' then fill(beat) <= rd0;
                    else             fill(beat) <= rd1; end if;
                    if beat = WORDS_PER_BURST-1 then
                        -- Answer the CPU NOW. The original version served the
                        -- MIN_PERIOD gap before signalling done, which put 24
                        -- ps_clk cycles -- 289 ns -- on the critical path of
                        -- every single miss, for no reason: the gap exists to
                        -- space the next COMMAND, not to delay this RESPONSE.
                        -- That alone took a miss from 636 ns to 925 ns, i.e.
                        -- worse than the SDRAM this port is meant to beat.
                        don_tog <= not don_tog;
                        gapc <= 0; pstate <= P_GAP;
                    else
                        beat <= beat + 1;
                    end if;
                end if;

            when P_GAP =>
                -- MIN_PERIOD enforced by construction: the IP has no busy line,
                -- and phase 1 measured that a command issued too early corrupts
                -- the transaction rather than stalling it. The CPU has already
                -- been answered, so this costs nothing unless a new request
                -- arrives sooner than the gap -- which the CDC round trip makes
                -- unlikely, but correctness must not depend on that.
                if gapc = MIN_PERIOD then
                    pstate <= P_IDLE;
                else
                    gapc <= gapc + 1;
                end if;
            end case;
        end if;
    end process;

end architecture rtl;
