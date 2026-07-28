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
-- WRITE-COMBINING (phase 2)
--
-- The first version served READ hits only, so every store became its own
-- masked burst. The boot trace says that throws away most of the locality
-- available: 852,180 real accesses, 54% of them writes, and absorbing the
-- writes takes the design from 2.26x the OneChipBook to 4.60x at 32 B or
-- 5.84x at 64 B (doc/DESIGN.md section 2.0a).
--
-- So each buffer entry now carries per-word VALID and DIRTY bits:
--   write hit   update the word, mark it valid+dirty, ack. No bus traffic.
--   write miss  allocate WITHOUT a fill read -- the eventual flush masks off
--               the words that were never written -- mark one word, ack.
--   read hit    only if that WORD is valid; a partial entry must still fetch.
--   flush       one masked burst carrying every dirty word of the entry.
--
-- Per-word valid is what keeps this honest: a write-allocated entry holds
-- garbage in the words nobody wrote, and serving those to a read would be
-- silent corruption of exactly the kind this project has been bitten by twice.
--
-- ---------------------------------------------------------------------------
-- ASSUMPTION NOW MEASURED (was: unverified)
--
-- PER-BEAT data_mask WORKS -- measured on the board 2026-07-27 by soak test T6.
-- Writing pattern A over a burst, then rewriting it with pattern B and the mask
-- open on beat 3 only, read back AAAA0002 / BBBB0003 / AAAA0004: exactly one
-- beat changed. The whole flush design rests on this, so it is worth stating
-- that it is now a measurement and no longer an assumption.
-- ============================================================================

entity psram_controller is
    generic (
        ADDR_BITS   : integer := 21;   -- Kronos WORD address (8 MB)
        -- 2 is not arbitrary: on the boot trace 1 entry gives 6.8% hit / 487 ns,
        -- 2 gives 87.3% / 129 ns, and 3+ add nothing. The read and write streams
        -- interleave, so each needs an entry.
        BUF_ENTRIES : integer := 2;
        WORDS_BURST : integer := 8;    -- 8 = 32 B burst, 16 = 64 B
        READ_LAT    : integer := 17;   -- measured
        MIN_PERIOD  : integer := 24    -- 18 measured; margin for PVT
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

    -- NO generic here: the real IP bakes its burst length in at generation and
    -- Gowin rejects a generic the entity does not have. The simulation model
    -- learns it from sim/psram_cfg.vhdl instead.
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

    function log2ceil(n : integer) return integer is
        variable r, v : integer;
    begin
        r := 0; v := 1;
        while v < n loop v := v * 2; r := r + 1; end loop;
        return r;
    end function;

    constant WORDS_PER_BURST : integer := WORDS_BURST;

    constant OFS_BITS : integer := 3 + (WORDS_BURST/16);   -- 3 for 8, 4 for 16
    subtype tag_t is std_logic_vector(ADDR_BITS-1 downto OFS_BITS);
    type    tags_t  is array (0 to BUF_ENTRIES-1) of tag_t;

    -- Burst-buffer DATA lives in one BSRAM block, not in registers. As
    -- registers -- buf_line + q_line + fill, each indexed by entry AND word --
    -- it cost ~2,448 logic units and put the phase-3 fit at 106% of the
    -- device. See src/BlockRamDC.vhdl.
    -- DERIVED, not hardcoded: it must cover BUF_ENTRIES x 16 words (16 being
    -- the largest supported burst). It was a literal 5, correct only for 2
    -- entries -- raising BUF_ENTRIES without it would have silently aliased
    -- entry 2 onto entry 0.
    constant BRAM_AW : integer := 4 + log2ceil(BUF_ENTRIES);
    signal br_aa, br_ab : std_logic_vector(BRAM_AW-1 downto 0) := (others => '0');
    signal br_wea, br_web : std_logic := '0';
    signal br_dia, br_doa : std_logic_vector(31 downto 0);
    signal br_dib, br_dob : std_logic_vector(31 downto 0);

    signal buf_tag   : tags_t;
    type    wmask_t is array (0 to BUF_ENTRIES-1)
            of std_logic_vector(WORDS_PER_BURST-1 downto 0);
    signal buf_used  : std_logic_vector(BUF_ENTRIES-1 downto 0) := (others => '0');
    signal buf_val   : wmask_t := (others => (others => '0'));  -- per WORD
    signal buf_drt   : wmask_t := (others => (others => '0'));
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
    signal q_op      : std_logic := '0';   -- '0' read burst, '1' masked flush
    signal q_ent     : integer range 0 to BUF_ENTRIES-1 := 0;
    signal q_dmask   : std_logic_vector(WORDS_PER_BURST-1 downto 0)
                       := (others => '0');


    type cpu_state_t is (C_IDLE, C_RDHIT, C_REQ, C_WAIT, C_FILL, C_ALLOC);
    signal cur_e   : integer range 0 to BUF_ENTRIES-1 := 0;
    signal cur_w   : integer range 0 to WORDS_PER_BURST-1 := 0;
    signal cur_we  : std_logic := '0';
    signal cur_t   : tag_t;
    signal cur_d   : std_logic_vector(31 downto 0) := (others => '0');
    signal need_fill : boolean := false;
    signal cstate    : cpu_state_t := C_IDLE;
    -- A Wishbone master holds stb until it SEES ack, so stb is still high for
    -- one cycle after we assert it. Without this guard the slave treats that
    -- cycle as a fresh request and runs every transaction twice.
    signal acked     : std_logic := '0';

    type ps_state_t is (P_IDLE, P_PRE, P_PRE2, P_CMD, P_WBEAT, P_RWAIT, P_RCAP, P_GAP);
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

    function hit_index(t : tag_t; tags : tags_t; used : std_logic_vector)
        return integer is
    begin
        for i in 0 to BUF_ENTRIES-1 loop
            if used(i) = '1' and tags(i) = t then return i; end if;
        end loop;
        return -1;
    end function;

    -- BSRAM address of (entry, word)
    function slot(e : integer; w : integer) return std_logic_vector is
    begin
        -- BRAM_AW, not a literal 5: the width has to follow BUF_ENTRIES, and
        -- a hardcoded 5 is exactly what broke the build when the buffer went
        -- from 2 entries to 4.
        return std_logic_vector(to_unsigned(e * WORDS_PER_BURST + w, BRAM_AW));
    end function;

    function any_dirty(m : std_logic_vector) return boolean is
    begin
        return m /= (m'range => '0');
    end function;

begin

    rst_n_i <= not reset;

    -- BSRAM port A is driven COMBINATIONALLY. br_aa as a registered signal
    -- meant the RAM sampled the PREVIOUS cycle's address, so every hit and
    -- every fill returned a neighbouring word -- the two failures this
    -- refactor produced first time out. Presenting the address in the same
    -- cycle the CPU decides keeps a hit at 3 cycles instead of 4.
    porta_comb : process (cstate, wb_adr, wb_dat_i, wb_we, wb_stb, wb_cyc,
                          buf_tag, buf_used, cur_e, cur_w, cur_d, calib_cpu, acked)
        variable t   : tag_t;
        variable w   : integer;
        variable idx : integer;
    begin
        t   := wb_adr(ADDR_BITS-1 downto OFS_BITS);
        w   := to_integer(unsigned(wb_adr(OFS_BITS-1 downto 0)));
        idx := hit_index(t, buf_tag, buf_used);
        br_aa  <= slot(cur_e, cur_w);
        br_dia <= cur_d;
        br_wea <= '0';
        case cstate is
        when C_IDLE =>
            if wb_cyc = '1' and wb_stb = '1' and calib_cpu(2) = '1'
               and acked = '0' and idx >= 0 then
                br_aa  <= slot(idx, w);
                br_dia <= wb_dat_i;
                br_wea <= wb_we;                 -- write hit stores immediately
            end if;
        when C_ALLOC =>
            br_wea <= '1';                       -- write miss: the one word
        when others =>
            null;
        end case;
    end process;

    lines : entity work.BlockRamDC
        generic map (ADDR_W => BRAM_AW, DATA_W => 32)
        port map (clka => clk,    ena => '1', wea => br_wea,
                  aa => br_aa, dia => br_dia, doa => br_doa,
                  clkb => ps_clk, enb => '1', web => br_web,
                  ab => br_ab, dib => br_dib, dob => br_dob);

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
        variable t    : tag_t;
        variable idx  : integer;
        variable w    : integer;
        variable vic  : integer;
    begin
        if rising_edge(clk) then
            calib_cpu <= calib_cpu(1 downto 0) & (calib0 and calib1);
            don_s     <= don_s(1 downto 0) & don_tog;
            wb_ack    <= '0';
            acked     <= '0';

            if reset = '1' then
                cstate   <= C_IDLE;
                buf_used <= (others => '0');
                buf_val  <= (others => (others => '0'));
                buf_drt  <= (others => (others => '0'));
                victim   <= 0;
                n_req    <= (others => '0');
                n_hit    <= (others => '0');
            else
                t := wb_adr(ADDR_BITS-1 downto OFS_BITS);
                w := to_integer(unsigned(wb_adr(OFS_BITS-1 downto 0)));

                case cstate is
                when C_IDLE =>
                    if wb_cyc = '1' and wb_stb = '1' and calib_cpu(2) = '1'
                       and acked = '0' then
                        n_req <= n_req + 1;
                        idx := hit_index(t, buf_tag, buf_used);

                        if idx >= 0 and wb_we = '1' then
                            -- WRITE HIT: absorbed, no bus traffic at all
                            n_hit <= n_hit + 1;
                            buf_val(idx)(w) <= '1';
                            buf_drt(idx)(w) <= '1';
                            wb_ack <= '1'; acked <= '1';

                        elsif idx >= 0 and buf_val(idx)(w) = '1' then
                            -- READ HIT: only if THIS WORD is valid. A
                            -- write-allocated entry holds garbage in the words
                            -- nobody wrote, and serving those would be silent
                            -- corruption. Costs one extra cycle now that the
                            -- data is in BSRAM -- 3 cycles instead of 2, which
                            -- is nothing beside a 592 ns miss.
                            n_hit  <= n_hit + 1;
                            cstate <= C_RDHIT;

                        else
                            -- Miss. Pick the entry to use and flush it first if
                            -- it holds stores that have not reached memory.
                            if idx >= 0 then vic := idx; else vic := victim; end if;
                            cur_e  <= vic;
                            cur_w  <= w;
                            cur_we <= wb_we;
                            cur_t  <= t;
                            cur_d  <= wb_dat_i;
                            if buf_used(vic) = '1' and any_dirty(buf_drt(vic)) then
                                q_op     <= '1';
                                q_addr   <= buf_tag(vic) & (OFS_BITS-1 downto 0 => '0');
                                q_ent    <= vic;
                                q_dmask  <= buf_drt(vic);
                                need_fill <= (wb_we = '0');
                                cstate   <= C_REQ;
                            elsif wb_we = '1' then
                                -- write miss, nothing to flush: allocate with
                                -- no fill read; the flush will mask the rest
                                q_ent <= vic;
                                buf_tag(vic)  <= t;
                                buf_used(vic) <= '1';
                                buf_val(vic)  <= (others => '0');
                                buf_drt(vic)  <= (others => '0');
                                cstate <= C_ALLOC;
                            else
                                q_op   <= '0';
                                q_addr <= t & (OFS_BITS-1 downto 0 => '0');
                                q_ent  <= vic;
                                need_fill <= false;
                                cstate <= C_REQ;
                            end if;
                        end if;
                    end if;

                when C_RDHIT =>
                    -- BSRAM read latency
                    wb_dat_o <= br_doa;
                    wb_ack   <= '1'; acked <= '1';
                    cstate   <= C_IDLE;

                when C_REQ =>
                    req_tog <= not req_tog;
                    cstate  <= C_WAIT;

                when C_WAIT =>
                    if don_s(2) /= don_s(1) then
                        if q_op = '1' then
                            -- flush finished: the entry is clean now
                            buf_drt(cur_e) <= (others => '0');
                            if need_fill then
                                q_op   <= '0';
                                q_addr <= cur_t & (OFS_BITS-1 downto 0 => '0');
                                q_ent  <= cur_e;
                                need_fill <= false;
                                cstate <= C_REQ;
                            elsif cur_we = '1' then
                                buf_tag(cur_e)  <= cur_t;
                                buf_used(cur_e) <= '1';
                                buf_val(cur_e)  <= (others => '0');
                                cstate <= C_ALLOC;
                            else
                                cstate <= C_FILL;
                            end if;
                        else
                            cstate <= C_FILL;
                        end if;
                    end if;

                when C_FILL =>
                    -- the fast side already wrote the burst into BSRAM
                    buf_tag(cur_e)  <= cur_t;
                    buf_used(cur_e) <= '1';
                    buf_val(cur_e)  <= (others => '1');
                    buf_drt(cur_e)  <= (others => '0');
                    if cur_e = BUF_ENTRIES-1 then victim <= 0;
                    else victim <= cur_e + 1; end if;
                    cstate <= C_RDHIT;      -- one cycle, then ack with the word

                when C_ALLOC =>
                    -- write miss completed without any read: the whole point of
                    -- write-combining
                    buf_val(cur_e)(cur_w)  <= '1';
                    buf_drt(cur_e)(cur_w)  <= '1';
                    if cur_e = BUF_ENTRIES-1 then victim <= 0;
                    else victim <= cur_e + 1; end if;
                    wb_ack <= '1'; acked <= '1';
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
            br_web     <= '0';
            if req_s(2) /= req_s(1) then
                req_pend <= '1';
            end if;

            case pstate is
            when P_IDLE =>
                if req_pend = '1' then
                    req_pend <= '0';
                    ch      <= q_addr(ADDR_BITS-1);
                    ps_addr <= q_addr(ADDR_BITS-2 downto OFS_BITS)
                               & (OFS_BITS downto 0 => '0');
                    beat    <= 0;
                    if q_op = '1' then
                        br_ab  <= slot(q_ent, 0);   -- pre-read flush word 0
                        pstate <= P_PRE;
                    else
                        pstate <= P_CMD;
                    end if;
                end if;

            when P_PRE =>
                -- br_ab is registered, so the RAM only samples slot 0 on THIS
                -- edge; its data appears next cycle. One more stage, which is
                -- free -- it happens before the command goes out.
                br_ab  <= slot(q_ent, 1);
                pstate <= P_PRE2;

            when P_PRE2 =>
                -- word 0 must already be on ps_wr when cmd_en goes out: the IP
                -- samples the first beat on the SAME cycle as the command
                -- (phase 1, measured).
                ps_cmd_en <= (1 => ch, 0 => not ch);
                ps_cmd    <= (others => '1');
                ps_wr     <= br_dob;
                if q_dmask(0) = '1' then ps_mask <= "0000";
                else                     ps_mask <= "1111"; end if;
                br_ab  <= slot(q_ent, 2);
                beat   <= 1;
                pstate <= P_WBEAT;

            when P_CMD =>
                -- cmd_en and write beat 0 go out together -- measured, and
                -- being one cycle late shifts the entire burst.
                ps_cmd_en <= (1 => ch, 0 => not ch);
                ps_cmd    <= (others => '0');
                ps_mask   <= "1111";
                pstate    <= P_RWAIT;
                beat      <= 1;

            when P_WBEAT =>
                -- One masked burst carrying every dirty word of the entry.
                -- Per-beat masking is measured (soak test T6), not assumed.
                -- br_dob is the word whose address went out last cycle, so the
                -- read runs one ahead of the beat being driven.
                ps_wr <= br_dob;
                if q_dmask(beat) = '1' then ps_mask <= "0000";
                else                        ps_mask <= "1111"; end if;
                if beat + 2 <= WORDS_PER_BURST-1 then
                    br_ab <= slot(q_ent, beat + 2);
                end if;
                if beat = WORDS_PER_BURST-1 then
                    don_tog <= not don_tog;      -- see P_RCAP
                    gapc <= 0; pstate <= P_GAP;
                else
                    beat <= beat + 1;
                end if;

            when P_RWAIT =>
                if (ch = '0' and rv0 = '1') or (ch = '1' and rv1 = '1') then
                    br_ab  <= slot(q_ent, 0);
                    if ch = '0' then br_dib <= rd0; else br_dib <= rd1; end if;
                    br_web <= '1';
                    beat   <= 1;
                    pstate  <= P_RCAP;
                end if;

            when P_RCAP =>
                if (ch = '0' and rv0 = '1') or (ch = '1' and rv1 = '1') then
                    br_ab  <= slot(q_ent, beat);
                    if ch = '0' then br_dib <= rd0; else br_dib <= rd1; end if;
                    br_web <= '1';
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
