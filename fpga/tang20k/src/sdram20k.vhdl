library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- SDR SDRAM controller for the Tang Nano 20K's IN-PACKAGE SDRAM
-- (GW2AR-18: 64 Mbit = 2M x 32, 4 banks x 2048 rows x 256 columns, 11 address
-- lines, CAS latency 2 -- the geometry Sipeed's own 20K examples use; Gowin
-- ships no datasheet and its SDRC IP is encrypted).
--
-- The Kronos word is 32 bits and so is this SDRAM, so one word = one column
-- and every access is a burst of ONE (BL=1). Compare the OneChipBook's
-- sdram_controller (16-bit device, BL=2): this one has no half-word assembly.
--
-- OPEN-ROW POLICY. Each bank keeps its last row open. A request to the open
-- row costs no ACTIVE; a different row costs PRECHARGE + ACTIVE; a closed bank
-- costs ACTIVE. The word address is split  row(11) | bank(2) | column(8),  so
-- straight-line code and sequential data walk 256 words in a bank, then move to
-- the next bank with the previous one still open. Every bank is closed (PRE
-- ALL) before each auto-refresh.
--
-- CLOCKING. The controller and the device run at the same frequency, but the
-- device's clock pin (O_sdram_clk in the top level) is the controller clock
-- shifted 180 degrees. So every command and write datum registered on our
-- rising edge k is sampled by the device HALF A CYCLE later (device edge
-- k+0.5), the middle of its valid window. A READ sampled at device edge k+0.5
-- with CAS latency CL puts its word on the pins from device edge
-- k+0.5+(CL-1) plus tAC until device edge k+0.5+CL plus tOH; with CL = 2 that
-- is [k+1.5+tAC, k+2.5+tOH], and our rising edge k+2 sits inside it with half
-- a cycle minus tAC of setup (~10 ns at 31 MHz) and half a cycle plus tOH of
-- hold. So CAP_CYCLES = CAS_LAT. (Edge k+3 is OUTSIDE the window -- the first
-- draft of this file had CL+1, and the strict model caught it.) The limit of
-- this scheme is tAC < half a period, i.e. roughly 80 MHz with the -6 grade's
-- 5.4 ns; beyond that the device clock needs a different phase. The sim model
-- (sim/sdram20k_model.vhdl) is clocked from the shifted clock and drives 'X'
-- outside the window, so a wrong CAP_CYCLES fails in simulation.
--
-- TIMING. Every device constraint is given in NANOSECONDS and converted with
-- CLK_HZ, so a change of CPU clock cannot leave a stale cycle count behind
-- (the same invariant the 9K top keeps for BAUD_DIV and TICK_DIV). Values are
-- the -6 grade of the EM638325 class with margin.
--
-- AUTO-PRECHARGE AND THE BANK HASH (2026-11-28, ROADMAP direction 6). Measured
-- on the board under DOOM (src/perf_ctr.vhdl): 74 % of the CPU's accesses found
-- their bank holding ANOTHER row, because a dirty victim and the line that
-- replaces it share the cache index -- word bits 10..0 -- so the same bank and
-- never the same row. So the CPU/disk port (wb) now closes its row with every
-- access (READ/WRITE with A10 = auto-precharge: a closed bank costs ACTIVE +
-- column, never PRECHARGE + ACTIVE + column), and the bank is word bits 9..8
-- XOR 11..10 XOR 13..12 (BANK_XOR) in EVERY port alike -- a bijection per row,
-- so no word moves as far as a user can tell -- which puts a victim and its
-- refill in different banks three times in four: the refill's ACTIVE need not
-- wait for the victim's auto-precharge. The line and write ports keep the
-- open-row policy (they stream within a row). A bank that is auto-precharging
-- is idle only after the precharge's start (READ + 1 clock, WRITE + 1 clock +
-- T_WRA_NS -- the write recovery many SDR parts specify for auto-precharge --
-- never before tRAS from its ACTIVE) plus tRP: ap_wait holds every ACTIVE and
-- REFRESH until then. The model (sim/sdram20k_model.vhdl) checks the same rules
-- in nanoseconds. AUTO_PRE = false and BANK_XOR = false give the old controller.
--
-- BUS SIDE: the Wishbone-style slave the OneChipBook and 9K controllers
-- present. ack is ONE cycle, and the edge that ends it takes no new request
-- (S_GAP): the data cache keeps stb HIGH across back-to-back requests
-- (a dirty flush followed by the refill), and on the edge right after ack the
-- master's new address is not visible yet. Re-taking the old request there is
-- the bug the OneChipBook controller's S_GAP comment records. Writes are full
-- words (the Kronos bus has no byte lanes), so DQM is held low after init --
-- except for the write port's byte enables (wr_msk, the blitter's edges and
-- transparent pixels), which raise DQM lanes together with one WRITE's data.
--
-- BURST READS (2026-12-02, direction 8: the SDRAM refill path). wb_blen asks
-- for blen+1 SEQUENTIAL words in one transaction: one row opening, then
-- back-to-back CAS-pipelined READs like the line port's, the LAST one
-- carrying the auto-precharge. The acks come back one per cycle, data with
-- each; after the last ack the S_GAP rule holds as before. The requester
-- must keep the request up through the final ack and must clamp blen so the
-- run stays inside one row (col + blen <= 255); the controller clamps too.
-- Writes ignore wb_blen. Measured want: the fetch side's refills -- a DOOM
-- trace says a 4-word group per I-miss cuts refill transactions 65 % and
-- controller cycles 48 % (vm/int/tools + doc/PIPELINE.md step 4/5).
-- ============================================================================

entity sdram20k is
    generic (
        CLK_HZ    : integer := 30857142;
        ADDR_BITS : integer := 21;          -- Kronos word address: 2M words
        CAS_LAT   : integer := 2;
        T_INIT_US : integer := 200;         -- power-up NOP time; sim shrinks it
        T_REFI_NS : integer := 7800;        -- 4096 refreshes / 32 ms: 2x margin
        T_RCD_NS  : integer := 18;          -- ACTIVE -> READ/WRITE
        T_RP_NS   : integer := 18;          -- PRECHARGE -> ACTIVE
        T_RAS_NS  : integer := 42;          -- ACTIVE -> PRECHARGE
        T_WR_NS   : integer := 15;          -- write datum -> PRECHARGE
        T_RFC_NS  : integer := 66;          -- REFRESH -> next command
        T_MRD_CYC : integer := 2;           -- LOAD MODE -> next command
        T_RC_NS   : integer := 60;          -- ACTIVE -> ACTIVE, one bank
        T_WRA_NS  : integer := 8;           -- auto-precharge write recovery: 1 clock + this
        AUTO_PRE  : boolean := true;        -- the wb port closes its row with each access
        BANK_XOR  : boolean := true;        -- bank = word bits 9..8 ^ 11..10 ^ 13..12
        -- TEST HOOK ONLY: added to the auto-precharge guard; the negative
        -- control sets -1 and the strict model must catch the early ACTIVE
        AP_ADJ    : integer := 0;
        -- TEST HOOK ONLY: added to the capture cycle. The negative control in
        -- sim/run_sdram_checks.sh sets it to +1/-1 and must see the strict
        -- model's 'X' come back as a data mismatch.
        CAP_ADJ   : integer := 0;
        -- TEST HOOK ONLY: a burst's beat 0 carries the auto-precharge, so the
        -- strict model must flag the later beats reading a precharging bank
        BR_EARLY  : boolean := false
    );
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;
        wb_adr   : in  std_logic_vector(ADDR_BITS-1 downto 0);
        wb_blen  : in  std_logic_vector(1 downto 0) := "00";  -- burst reads: words - 1
        wb_dat_i : in  std_logic_vector(31 downto 0);
        wb_dat_o : out std_logic_vector(31 downto 0);
        wb_we    : in  std_logic;
        wb_stb   : in  std_logic;
        wb_cyc   : in  std_logic;
        wb_ack   : out std_logic;
        ready    : out std_logic;
        -- statistics for a perf readout: one strobe per access, and whether
        -- it found its row open
        stat_req : out std_logic;
        stat_hit : out std_logic;
        -- THE LINE PORT (GPU.md 4, step 2d): a run of ln_len consecutive words
        -- from ln_adr, read with back-to-back READ commands once the row is
        -- open -- one word per clock, CAS-pipelined -- for the scanout's line
        -- buffer. Taken ahead of a waiting wb request (the raster cannot wait,
        -- the CPU can, up to ~4.5 us). ln_ack pulses when the run starts,
        -- ln_vld once per word in order, ln_done with the last word. At most
        -- 128 words per run so a refresh is never pushed past its slot. The
        -- request must stay high until ln_ack and drop before raising a new one.
        ln_req   : in  std_logic := '0';
        ln_adr   : in  std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
        ln_len   : in  std_logic_vector(7 downto 0) := (others => '0');   -- words - 1 (0..127)
        ln_ack   : out std_logic;
        ln_dat   : out std_logic_vector(31 downto 0);
        ln_vld   : out std_logic;
        ln_done  : out std_logic;
        -- THE WRITE PORT (GPU.md 7, step 2d second half): a run of up to 128
        -- consecutive words from wr_adr, one WRITE per clock while the producer
        -- holds wr_vld (a clock without it is a NOP in the open row; 256 of them
        -- in a row end the run early -- a refresh must not wait for a dead
        -- producer). wr_ack pulses when the run starts; wr_rdy says "this edge
        -- takes wr_dat" (valid and ready = one word written); wr_done pulses
        -- after the last WRITE of the run, early or not. Served after the line
        -- port, and by turns with a waiting CPU.
        wr_req   : in  std_logic := '0';
        wr_adr   : in  std_logic_vector(ADDR_BITS-1 downto 0) := (others => '0');
        wr_len   : in  std_logic_vector(7 downto 0) := (others => '0');   -- words - 1 (0..127)
        wr_dat   : in  std_logic_vector(31 downto 0) := (others => '0');
        wr_vld   : in  std_logic := '0';
        wr_msk   : in  std_logic_vector(3 downto 0) := "1111";   -- byte enables of wr_dat
        wr_ack   : out std_logic;
        wr_rdy   : out std_logic;
        wr_done  : out std_logic;
        -- device
        sd_cke   : out std_logic;
        sd_cs_n  : out std_logic;
        sd_ras_n : out std_logic;
        sd_cas_n : out std_logic;
        sd_we_n  : out std_logic;
        sd_dqm   : out std_logic_vector(3 downto 0);
        sd_a     : out std_logic_vector(10 downto 0);
        sd_ba    : out std_logic_vector(1 downto 0);
        sd_dq    : inout std_logic_vector(31 downto 0);
        -- DEBUG (2026-11-29, the 54 MHz hang): output only, open where unused
        dbg_st   : out std_logic_vector(7 downto 0)   -- ref_due, ack_r, 0, the state (5 bits)
    );
end sdram20k;

architecture rtl of sdram20k is

    -- nanoseconds -> whole cycles, rounded UP, never below 1
    function cyc(ns : integer) return integer is
        variable c : integer;
    begin
        c := (ns * (CLK_HZ / 1000) + 999999) / 1000000;
        if c < 1 then c := 1; end if;
        return c;
    end function;

    -- microseconds -> cycles, rounded up (not via cyc(): ns * kHz overflows
    -- 32 bits at 200 us; and not CLK_HZ / 1000000, which truncates 30.857 MHz
    -- to 30 and gave 194 us -- the strict model caught that one)
    constant C_INIT : integer := (T_INIT_US * (CLK_HZ / 1000) + 999) / 1000 + 1;
    constant C_REFI : integer := cyc(T_REFI_NS);
    constant C_RCD  : integer := cyc(T_RCD_NS);
    constant C_RP   : integer := cyc(T_RP_NS);
    constant C_RAS  : integer := cyc(T_RAS_NS);
    constant C_WR   : integer := cyc(T_WR_NS);
    constant C_RFC  : integer := cyc(T_RFC_NS);
    constant C_CAP  : integer := CAS_LAT + CAP_ADJ;  -- see CLOCKING above
    -- the clock period in whole ns, rounded up and down (each bound used where
    -- it is the safe one)
    constant TCK_UP : integer := (1000000000 + CLK_HZ - 1) / CLK_HZ;
    constant TCK_DN : integer := 1000000000 / CLK_HZ;
    function imax(a, b : integer) return integer is
    begin
        if a > b then return a; else return b; end if;
    end function;
    -- ACTIVE -> column for an auto-precharged access: tRCD, and late enough
    -- that the precharge cannot begin before tRAS -- no reliance on a device's
    -- "tRAS lockout". A READ's precharge starts one clock after it (C_COL); a
    -- WRITE's one clock + T_WRA after it (C_COLW): at 50 MHz the read needs 2
    -- clocks after ACTIVE and the write still 1 (2026-11-29: one C_COL for
    -- both cost every write a cycle -- 5.23 -> 6.23 cycles a transaction)
    constant C_COL  : integer := imax(C_RCD, cyc(imax(T_RAS_NS - TCK_DN, 1)));
    constant C_COLW : integer := imax(C_RCD, cyc(imax(T_RAS_NS - TCK_DN - T_WRA_NS, 1)));
    -- column (issued C_COL after its ACTIVE) -> the bank may be ACTIVATED
    -- again: precharge start + tRP, and tRC from the ACTIVE
    constant C_APR  : integer := imax(cyc(imax(TCK_UP, T_RAS_NS - C_COL * TCK_DN) + T_RP_NS),
                                      cyc(imax(T_RC_NS - C_COL * TCK_DN, 1)));
    constant C_APW  : integer := imax(cyc(imax(TCK_UP + T_WRA_NS, T_RAS_NS - C_COLW * TCK_DN) + T_RP_NS),
                                      cyc(imax(T_RC_NS - C_COLW * TCK_DN, 1)));
    -- the same for a column into a row some other port opened at an unknown
    -- time (tRAS and tRC counted in full from the column command)
    constant C_APR_H : integer := imax(cyc(imax(TCK_UP, T_RAS_NS) + T_RP_NS), cyc(T_RC_NS));
    constant C_APW_H : integer := imax(cyc(imax(TCK_UP + T_WRA_NS, T_RAS_NS) + T_RP_NS), cyc(T_RC_NS));
    constant C_MAX  : integer := C_INIT;             -- largest delay loaded

    -- command = (cs_n, ras_n, cas_n, we_n)
    constant CMD_NOP    : std_logic_vector(3 downto 0) := "0111";
    constant CMD_ACTIVE : std_logic_vector(3 downto 0) := "0011";
    constant CMD_READ   : std_logic_vector(3 downto 0) := "0101";
    constant CMD_WRITE  : std_logic_vector(3 downto 0) := "0100";
    constant CMD_PRE    : std_logic_vector(3 downto 0) := "0010";
    constant CMD_REF    : std_logic_vector(3 downto 0) := "0001";
    constant CMD_MRS    : std_logic_vector(3 downto 0) := "0000";

    -- mode register: BL=1 (A2:0=000), sequential, CAS (A6:4), A9=0
    constant MODE_REG : std_logic_vector(10 downto 0) :=
        "0000" & std_logic_vector(to_unsigned(CAS_LAT, 3)) & "0000";

    type state_t is (S_RESET, S_INIT_WAIT, S_INIT_PRE, S_INIT_REF, S_INIT_MRS,
                     S_IDLE, S_PRE, S_ACT, S_READ, S_GAP,
                     S_BRD,
                     S_REF_PRE, S_REF,
                     S_LN_ACT, S_LN_RUN, S_LN_END,
                     S_WR_ACT, S_WR_RUN);
    signal state : state_t := S_RESET;

    signal cmd     : std_logic_vector(3 downto 0) := CMD_NOP;
    signal a_r     : std_logic_vector(10 downto 0) := (others => '0');
    signal ba_r    : std_logic_vector(1 downto 0) := "00";
    signal delay   : integer range 0 to C_MAX := 0;
    signal init_ref: integer range 0 to 8 := 0;
    signal ref_cnt : integer range 0 to C_REFI := 0;
    signal ref_due : std_logic := '0';
    -- cycles until a PRECHARGE is legal on ANY bank (tRAS after the last
    -- ACTIVE, tWR after the last write). One global guard instead of one per
    -- bank: it only ever delays a precharge, and at these clocks by a cycle.
    signal pre_wait: integer range 0 to 15 := 0;
    -- the guard after a WRITE: tWR, but never shorter than the tRAS still
    -- running from an ACTIVE just before it
    signal after_write : integer range 0 to 15;

    -- per bank: clocks until an ACTIVE (or a REFRESH) is legal again after its
    -- auto-precharge -- legal on the edge where it reads 0
    type apw_t is array (0 to 3) of integer range 0 to 31;
    signal ap_wait : apw_t := (others => 0);

    -- the bank of a word: bits 9..8, hashed with 11..10 and 13..12 (BANK_XOR)
    function bank_of(w : std_logic_vector) return integer is
        variable v : std_logic_vector(w'length - 1 downto 0) := w;
        variable b : std_logic_vector(1 downto 0);
    begin
        b := v(9 downto 8);
        if BANK_XOR then
            b := b xor v(11 downto 10) xor v(13 downto 12);
        end if;
        return to_integer(unsigned(b));
    end function;

    type rows_t is array (0 to 3) of std_logic_vector(10 downto 0);
    signal open_row : rows_t := (others => (others => '0'));
    signal row_open : std_logic_vector(3 downto 0) := "0000";

    -- the request being served
    signal r_we    : std_logic := '0';
    signal r_dat   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_row   : std_logic_vector(10 downto 0) := (others => '0');
    signal r_bank  : integer range 0 to 3 := 0;
    signal r_col   : std_logic_vector(7 downto 0) := (others => '0');

    -- the wb burst read: beats left to issue, the issue/last marks and their
    -- CAS pipeline (the line port's rp/lp technique, separate registers)
    signal br_left : unsigned(1 downto 0) := "00";
    signal br_len  : unsigned(1 downto 0) := "00";   -- the request's clamped blen
    signal br_hit  : std_logic := '0';   -- the burst rode another port's row
    signal brq, brl : std_logic_vector(3 downto 0) := (others => '0');
    signal br_issue, br_lastw, br_cap, br_last : std_logic := '0';

    signal dq_out  : std_logic_vector(31 downto 0) := (others => '0');
    signal dq_oe   : std_logic := '0';
    signal dqm_r   : std_logic := '1';
    signal dqm_all, dqm_w : std_logic_vector(3 downto 0) := (others => '0');
    signal ack_r   : std_logic := '0';
    signal rdat    : std_logic_vector(31 downto 0) := (others => '0');
    signal st_req, st_hit : std_logic := '0';

    -- the line port: the word being asked for, words left, the CAS pipeline
    -- (a READ issued at edge k puts its word on our pins at edge k + C_CAP:
    -- rp carries the "a word is coming" mark, lp the "and it is the last one")
    signal ln_cur  : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal ln_left : unsigned(7 downto 0) := (others => '0');
    -- ln_issue is itself a register (set at the edge that issues the READ), so
    -- the word is on the pins C_CAP edges after that: capture on ln_issue when
    -- C_CAP = 1, on rp(C_CAP-2) otherwise
    signal rp, lp  : std_logic_vector(3 downto 0) := (others => '0');
    signal ln_issue, ln_lastw, cap_mark, last_mark : std_logic := '0';
    signal ln_ack_r, ln_vld_r, ln_done_r : std_logic := '0';
    signal ln_dat_r : std_logic_vector(31 downto 0) := (others => '0');

    -- the write port: the word being written, words left, the producer's
    -- silence, and whose turn it is (the port went last: a waiting CPU first)
    signal wr_cur  : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal wr_left : unsigned(7 downto 0) := (others => '0');
    signal wr_stall : integer range 0 to 255 := 0;
    signal wr_turn : std_logic := '0';
    signal wr_ack_r, wr_done_r : std_logic := '0';

begin
    sd_cke   <= '1';
    sd_cs_n  <= cmd(3);
    sd_ras_n <= cmd(2);
    sd_cas_n <= cmd(1);
    sd_we_n  <= cmd(0);
    sd_a     <= a_r;
    sd_ba    <= ba_r;
    dqm_all  <= (others => dqm_r);
    sd_dqm   <= dqm_all or dqm_w;
    sd_dq    <= dq_out when dq_oe = '1' else (others => 'Z');
    wb_ack   <= ack_r;
    dbg_st   <= ref_due & ack_r & '0' & std_logic_vector(to_unsigned(state_t'pos(state), 5));
    wb_dat_o <= rdat;
    stat_req <= st_req;
    stat_hit <= st_hit;
    ln_ack   <= ln_ack_r;
    ln_vld   <= ln_vld_r;
    ln_done  <= ln_done_r;
    ln_dat   <= ln_dat_r;
    wr_ack   <= wr_ack_r;
    wr_done  <= wr_done_r;
    wr_rdy   <= '1' when state = S_WR_RUN else '0';
    after_write <= C_WR + 1 when pre_wait <= C_WR + 1 else pre_wait;
    -- (the index is clamped: with C_CAP = 1 -- the capture-early negative
    -- control -- the else branch is never taken, but it must still elaborate;
    -- it did not from the line port's arrival until 2026-11-28, so that
    -- control "failed" on an elaboration error instead of on wrong data)
    cap_mark  <= ln_issue when C_CAP = 1 else rp(imax(C_CAP - 2, 0));
    last_mark <= ln_lastw when C_CAP = 1 else lp(imax(C_CAP - 2, 0));
    br_cap    <= br_issue when C_CAP = 1 else brq(imax(C_CAP - 2, 0));
    br_last   <= br_lastw when C_CAP = 1 else brl(imax(C_CAP - 2, 0));

    process (clk)
        variable row  : std_logic_vector(10 downto 0);
        variable bank : integer range 0 to 3;
        variable col  : std_logic_vector(7 downto 0);
        variable blen : unsigned(1 downto 0);

        -- issue the column command for the latched request. A read with
        -- br_len > 0 issues beat 0 here WITHOUT auto-precharge and lets
        -- S_BRD stream the rest; the LAST beat carries the A10.
        procedure column(we : std_logic) is
        begin
            ba_r <= std_logic_vector(to_unsigned(r_bank, 2));
            if we = '1' then
                if AUTO_PRE then
                    a_r <= "100" & r_col;
                    row_open(r_bank) <= '0';
                    ap_wait(r_bank) <= C_APW - 1 + AP_ADJ;
                else
                    a_r <= "000" & r_col;
                end if;
                cmd <= CMD_WRITE; dq_out <= r_dat; dq_oe <= '1';
                pre_wait <= after_write;
                ack_r <= '1'; state <= S_GAP;
            elsif br_len = 0 then
                if AUTO_PRE then
                    a_r <= "100" & r_col;
                    row_open(r_bank) <= '0';
                    ap_wait(r_bank) <= C_APR - 1 + AP_ADJ;
                else
                    a_r <= "000" & r_col;
                end if;
                cmd <= CMD_READ; delay <= C_CAP - 1; state <= S_READ;
            else
                if BR_EARLY then
                    a_r <= "100" & r_col;   -- the negative control's early A10
                else
                    a_r <= "000" & r_col;   -- beat 0: the row stays open
                end if;
                cmd <= CMD_READ;
                br_issue <= '1';
                r_col <= std_logic_vector(unsigned(r_col) + 1);
                br_left <= br_len;
                state <= S_BRD;
            end if;
        end procedure;
    begin
        if rising_edge(clk) then
            cmd    <= CMD_NOP;
            ack_r  <= '0';
            dq_oe  <= '0';
            dqm_w  <= (others => '0');
            st_req <= '0';
            if pre_wait > 0 then pre_wait <= pre_wait - 1; end if;
            for i in 0 to 3 loop
                if ap_wait(i) > 0 then ap_wait(i) <= ap_wait(i) - 1; end if;
            end loop;

            -- the line port's CAS pipeline runs whatever the state is
            ln_ack_r <= '0'; ln_vld_r <= '0'; ln_done_r <= '0';
            wr_ack_r <= '0'; wr_done_r <= '0';
            rp <= rp(2 downto 0) & ln_issue;
            lp <= lp(2 downto 0) & ln_lastw;
            ln_issue <= '0'; ln_lastw <= '0';
            if cap_mark = '1' then
                ln_dat_r <= sd_dq; ln_vld_r <= '1';
                if last_mark = '1' then ln_done_r <= '1'; end if;
            end if;
            -- the wb burst's CAS pipeline: one ack with data per beat
            brq <= brq(2 downto 0) & br_issue;
            brl <= brl(2 downto 0) & br_lastw;
            br_issue <= '0'; br_lastw <= '0';
            if br_cap = '1' then
                rdat <= sd_dq; ack_r <= '1';
            end if;

            if state = S_RESET or state = S_INIT_WAIT or state = S_INIT_PRE
               or state = S_INIT_REF or state = S_INIT_MRS then
                ref_cnt <= 0; ref_due <= '0';
            elsif ref_cnt >= C_REFI - 1 then
                ref_due <= '1';
            else
                ref_cnt <= ref_cnt + 1;
            end if;

            if reset = '1' then
                state <= S_RESET; ready <= '0'; dqm_r <= '1';
                row_open <= "0000"; pre_wait <= 0;
                ref_cnt <= 0; ref_due <= '0';
            else
                case state is

                    -- ---- initialisation (JEDEC order) -------------------
                    when S_RESET =>
                        ready <= '0'; dqm_r <= '1'; row_open <= "0000";
                        delay <= C_INIT; state <= S_INIT_WAIT;

                    when S_INIT_WAIT =>
                        if delay = 0 then
                            cmd <= CMD_PRE; a_r <= (10 => '1', others => '0');
                            delay <= C_RP; state <= S_INIT_PRE;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_PRE =>
                        if delay = 0 then
                            cmd <= CMD_REF; delay <= C_RFC; init_ref <= 1;
                            state <= S_INIT_REF;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_REF =>
                        if delay = 0 then
                            if init_ref >= 8 then
                                cmd <= CMD_MRS; a_r <= MODE_REG; ba_r <= "00";
                                delay <= T_MRD_CYC; state <= S_INIT_MRS;
                            else
                                cmd <= CMD_REF; delay <= C_RFC;
                                init_ref <= init_ref + 1;
                            end if;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_MRS =>
                        if delay = 0 then
                            dqm_r <= '0'; ready <= '1'; state <= S_IDLE;
                        else
                            delay <= delay - 1;
                        end if;

                    -- ---- service ----------------------------------------
                    when S_IDLE =>
                        row  := wb_adr(20 downto 10);
                        bank := bank_of(wb_adr);
                        col  := wb_adr(7 downto 0);
                        -- the burst length, clamped so the run stays in the
                        -- row (the requester already clamps; this is belt)
                        blen := unsigned(wb_blen);
                        if wb_we = '1' then
                            blen := "00";
                        elsif unsigned(col) > 255 - 3 then
                            if resize(blen, 9) > 255 - resize(unsigned(col), 9) then
                                blen := resize(255 - unsigned(col), 2);
                            end if;
                        end if;
                        if ref_due = '1' then
                            state <= S_REF_PRE;
                        elsif ln_req = '1' then
                            ln_cur <= unsigned(ln_adr); ln_left <= unsigned(ln_len);
                            ln_ack_r <= '1'; delay <= 0;
                            state <= S_LN_ACT;
                        elsif wr_req = '1' and (wr_turn = '0' or wb_cyc = '0' or wb_stb = '0') then
                            wr_cur <= unsigned(wr_adr); wr_left <= unsigned(wr_len);
                            wr_ack_r <= '1'; delay <= 0; wr_stall <= 0; wr_turn <= '1';
                            state <= S_WR_ACT;
                        elsif wb_cyc = '1' and wb_stb = '1'
                              and not (row_open(bank) = '0' and ap_wait(bank) /= 0) then
                            -- (a bank still auto-precharging holds the request in IDLE)
                            wr_turn <= '0';
                            r_we <= wb_we; r_dat <= wb_dat_i;
                            r_row <= row; r_bank <= bank; r_col <= col;
                            st_req <= '1';
                            br_len <= blen; br_hit <= '0';
                            if row_open(bank) = '1' and open_row(bank) = row then
                                -- row hit (a row the line or write port left open):
                                -- the column command goes out NOW
                                st_hit <= '1';
                                ba_r <= std_logic_vector(to_unsigned(bank, 2));
                                if wb_we = '1' then
                                    if AUTO_PRE then
                                        a_r <= "100" & col;
                                        row_open(bank) <= '0';
                                        ap_wait(bank) <= C_APW_H - 1 + AP_ADJ;
                                    else
                                        a_r <= "000" & col;
                                    end if;
                                    cmd <= CMD_WRITE; dq_out <= wb_dat_i;
                                    dq_oe <= '1'; pre_wait <= after_write;
                                    ack_r <= '1'; state <= S_GAP;
                                elsif blen = 0 then
                                    if AUTO_PRE then
                                        a_r <= "100" & col;
                                        row_open(bank) <= '0';
                                        ap_wait(bank) <= C_APR_H - 1 + AP_ADJ;
                                    else
                                        a_r <= "000" & col;
                                    end if;
                                    cmd <= CMD_READ; delay <= C_CAP - 1;
                                    state <= S_READ;
                                else
                                    -- a burst into a row another port opened:
                                    -- beat 0 keeps it open, S_BRD streams the
                                    -- rest, the last beat precharges (_H guard)
                                    a_r <= "000" & col;
                                    cmd <= CMD_READ;
                                    br_issue <= '1'; br_hit <= '1';
                                    r_col <= std_logic_vector(unsigned(col) + 1);
                                    br_left <= blen;
                                    state <= S_BRD;
                                end if;
                            elsif row_open(bank) = '1' then
                                st_hit <= '0';
                                state <= S_PRE;      -- row miss: close it first
                            else
                                st_hit <= '0';
                                cmd <= CMD_ACTIVE; a_r <= row; ba_r <= std_logic_vector(to_unsigned(bank, 2));
                                row_open(bank) <= '1'; open_row(bank) <= row;
                                pre_wait <= C_RAS;
                                if not AUTO_PRE then delay <= C_RCD - 1;
                                elsif wb_we = '1' then delay <= C_COLW - 1;
                                else delay <= C_COL - 1; end if;
                                state <= S_ACT;
                            end if;
                        end if;

                    when S_PRE =>
                        if pre_wait = 0 then
                            cmd <= CMD_PRE; a_r <= (others => '0');
                            ba_r <= std_logic_vector(to_unsigned(r_bank, 2));
                            row_open(r_bank) <= '0';
                            delay <= C_RP - 1; state <= S_ACT;
                            -- S_ACT with the bank closed = wait tRP, then ACTIVE
                        end if;

                    when S_ACT =>
                        if delay > 0 then
                            delay <= delay - 1;
                        elsif row_open(r_bank) = '0' then
                            if ap_wait(r_bank) = 0 then
                                cmd <= CMD_ACTIVE; a_r <= r_row;
                                ba_r <= std_logic_vector(to_unsigned(r_bank, 2));
                                row_open(r_bank) <= '1'; open_row(r_bank) <= r_row;
                                pre_wait <= C_RAS;
                                if not AUTO_PRE then delay <= C_RCD - 1;
                                elsif r_we = '1' then delay <= C_COLW - 1;
                                else delay <= C_COL - 1; end if;
                            end if;
                        else
                            column(r_we);
                        end if;

                    when S_READ =>
                        if delay = 0 then
                            rdat <= sd_dq; ack_r <= '1'; state <= S_GAP;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_GAP =>
                        -- ack is high during this cycle, so the master's next
                        -- request is not visible at this edge: take nothing
                        -- (see the header)
                        state <= S_IDLE;

                    -- the wb burst: stream the remaining beats back to back;
                    -- the LAST beat carries the auto-precharge, and its ap
                    -- guard uses the _H bound when the row was another
                    -- port's (its ACTIVE time unknown)
                    when S_BRD =>
                        if br_left > 0 then
                            cmd <= CMD_READ;
                            ba_r <= std_logic_vector(to_unsigned(r_bank, 2));
                            if br_left = 1 and AUTO_PRE then
                                a_r <= "100" & r_col;
                                row_open(r_bank) <= '0';
                                if br_hit = '1' then
                                    ap_wait(r_bank) <= C_APR_H - 1 + AP_ADJ;
                                else
                                    ap_wait(r_bank) <= C_APR - 1 + AP_ADJ;
                                end if;
                            else
                                a_r <= "000" & r_col;
                            end if;
                            br_issue <= '1';
                            if br_left = 1 then br_lastw <= '1'; end if;
                            r_col <= std_logic_vector(unsigned(r_col) + 1);
                            br_left <= br_left - 1;
                        end if;
                        if br_last = '1' then
                            state <= S_GAP;
                        end if;

                    -- ---- the line port ---------------------------------
                    -- open the row of the word at ln_cur (precharge first if
                    -- the bank holds another row), then stream
                    when S_LN_ACT =>
                        row  := std_logic_vector(ln_cur(20 downto 10));
                        bank := bank_of(std_logic_vector(ln_cur));
                        if delay > 0 then
                            delay <= delay - 1;
                        elsif row_open(bank) = '1' and open_row(bank) = row then
                            state <= S_LN_RUN;
                        elsif row_open(bank) = '1' then
                            if pre_wait = 0 then
                                cmd <= CMD_PRE; a_r <= (others => '0');
                                ba_r <= std_logic_vector(to_unsigned(bank, 2));
                                row_open(bank) <= '0'; delay <= C_RP - 1;
                            end if;
                        elsif ap_wait(bank) = 0 then
                            cmd <= CMD_ACTIVE; a_r <= row;
                            ba_r <= std_logic_vector(to_unsigned(bank, 2));
                            row_open(bank) <= '1'; open_row(bank) <= row;
                            pre_wait <= C_RAS; delay <= C_RCD - 1;
                        end if;

                    -- one READ per clock while the words stay in the open row;
                    -- a bank/row change goes back through S_LN_ACT while the
                    -- words already asked for keep arriving through rp
                    when S_LN_RUN =>
                        cmd  <= CMD_READ;
                        a_r  <= "000" & std_logic_vector(ln_cur(7 downto 0));
                        ba_r <= std_logic_vector(to_unsigned(bank_of(std_logic_vector(ln_cur)), 2));
                        ln_issue <= '1';
                        ln_cur <= ln_cur + 1;
                        ln_left <= ln_left - 1;
                        if ln_left = 0 then
                            ln_lastw <= '1'; state <= S_LN_END;
                        elsif ln_cur(7 downto 0) = x"FF" then
                            -- the next word is in the next bank (row(11)|bank(2)|col(8))
                            state <= S_LN_ACT;
                        end if;

                    when S_LN_END =>
                        if ln_done_r = '1' then state <= S_GAP; end if;

                    -- ---- the write port ---------------------------------
                    -- open the row of the word at wr_cur (as S_LN_ACT), then
                    -- one WRITE per clock with the producer's word
                    when S_WR_ACT =>
                        row  := std_logic_vector(wr_cur(20 downto 10));
                        bank := bank_of(std_logic_vector(wr_cur));
                        if delay > 0 then
                            delay <= delay - 1;
                        elsif row_open(bank) = '1' and open_row(bank) = row then
                            state <= S_WR_RUN;
                        elsif row_open(bank) = '1' then
                            if pre_wait = 0 then
                                cmd <= CMD_PRE; a_r <= (others => '0');
                                ba_r <= std_logic_vector(to_unsigned(bank, 2));
                                row_open(bank) <= '0'; delay <= C_RP - 1;
                            end if;
                        elsif ap_wait(bank) = 0 then
                            cmd <= CMD_ACTIVE; a_r <= row;
                            ba_r <= std_logic_vector(to_unsigned(bank, 2));
                            row_open(bank) <= '1'; open_row(bank) <= row;
                            pre_wait <= C_RAS; delay <= C_RCD - 1;
                        end if;

                    when S_WR_RUN =>
                        if wr_vld = '1' then
                            cmd  <= CMD_WRITE;
                            a_r  <= "000" & std_logic_vector(wr_cur(7 downto 0));
                            ba_r <= std_logic_vector(to_unsigned(bank_of(std_logic_vector(wr_cur)), 2));
                            dq_out <= wr_dat; dq_oe <= '1'; dqm_w <= not wr_msk;
                            pre_wait <= after_write;
                            wr_stall <= 0;
                            wr_cur <= wr_cur + 1;
                            wr_left <= wr_left - 1;
                            if wr_left = 0 then
                                wr_done_r <= '1'; state <= S_GAP;
                            elsif wr_cur(7 downto 0) = x"FF" then
                                state <= S_WR_ACT;      -- the next word is in the next bank
                            end if;
                        elsif wr_stall = 255 then
                            wr_done_r <= '1'; state <= S_GAP;   -- a silent producer: give up the run
                        else
                            wr_stall <= wr_stall + 1;
                        end if;

                    -- ---- auto-refresh: close every bank, then REFRESH ---
                    when S_REF_PRE =>
                        if pre_wait = 0 and ap_wait(0) = 0 and ap_wait(1) = 0
                           and ap_wait(2) = 0 and ap_wait(3) = 0 then
                            if row_open /= "0000" then
                                cmd <= CMD_PRE; a_r <= (10 => '1', others => '0');
                                row_open <= "0000"; delay <= C_RP - 1;
                            elsif delay > 0 then
                                delay <= delay - 1;
                            else
                                cmd <= CMD_REF; delay <= C_RFC - 1;
                                ref_due <= '0'; ref_cnt <= 0;
                                state <= S_REF;
                            end if;
                        end if;

                    when S_REF =>
                        if delay = 0 then state <= S_IDLE;
                        else delay <= delay - 1; end if;

                    when others =>
                        state <= S_RESET;
                end case;
            end if;
        end if;
    end process;
end rtl;
