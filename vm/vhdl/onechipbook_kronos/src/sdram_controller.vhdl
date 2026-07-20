library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- SDR SDRAM controller for the OneChipBook (256 Mbit, 16-bit, 13-bit row /
-- 9-bit col / 2 banks -- e.g. W9825G6 / IS42S16160 class).
--
-- Presents a simple Wishbone-style slave to the Kronos bus. The Kronos word is
-- 32-bit and the SDRAM is 16-bit, so each word access is a burst-of-2 (BL=2).
-- CAS latency 2.
--
-- ===========================================================================
-- OPEN-ROW POLICY (2026-07-20)
-- ===========================================================================
--
-- This controller used to issue READ/WRITE with AUTO-PRECHARGE (A10=1), which
-- closes the row after every single word. Every access therefore paid the full
-- ACTIVE -> tRCD -> CAS -> precharge round trip, measured at ~12.3 cycles.
--
-- But the OneChipBook's access stream is far more local than that policy
-- assumes. The controller splits the half-word address as col=(8:0),
-- row=(21:9), so with our word address a row holds 256 WORDS. The on-hardware
-- perf counters measured, during a real `dry` run, that **51-61% of SDRAM
-- transactions go to the row just closed**. Auto-precharge was throwing that
-- away and re-opening the same row immediately.
--
-- So the row is now left OPEN after an access, and closed only when it must be:
--
--   * ROW HIT   same row+bank as the one already open -> skip ACTIVE and tRCD
--               entirely, issue READ/WRITE straight away.
--   * ROW MISS  different row or bank -> explicit PRECHARGE, wait tRP, ACTIVE.
--               This costs one extra state versus auto-precharge, but it is
--               paid on the MINORITY of accesses now.
--   * REFRESH   AUTO REFRESH requires every bank idle, so a refresh with a row
--               open must PRECHARGE ALL first. Forgetting this is the classic
--               open-row bug and it is the one that corrupts silently.
--
-- Reads no longer wait tRP before acking (nothing was precharged). Writes still
-- wait tWR after the last datum, so that a LATER precharge -- which may come
-- immediately, on the next row miss -- is always legal.
--
-- WHY THE SIM MODEL HAD TO BE FIXED FIRST. sim/sdram_model.vhdl treated
-- PRECHARGE as a no-op and ignored A10, so it behaved as though the row were
-- always open. It would have accepted this change no matter how wrong -- and
-- accepted a version that never precharged before refresh, which a real device
-- will not tolerate. The model now tracks per-bank state and asserts the
-- protocol, and sim/run_sdram_checks.sh proves those assertions actually fire
-- by feeding it deliberately broken controllers. Run it after touching this
-- file; a green tb_sdram alone means very little.
--
-- The controller and the SDRAM run on the same clock; at the top level an altpll
-- drives the SDRAM's own clock pin (pin 38 = PLL1_OUTp) phase-shifted so the
-- device captures commands/data correctly. Read latency is variable -- the CPU
-- waits on `ack`, so no fixed-latency assumptions (unlike the M4K path).
--
-- Timing generics are in clock cycles; defaults are safe for <=27 MHz where one
-- cycle (>=37 ns) already covers most SDR timings. The testbench shrinks T_INIT
-- and T_REFI so simulation is quick.

entity sdram_controller is
    generic (
        ADDR_BITS : integer := 19;      -- Kronos word-address width
        T_INIT    : integer := 5000;    -- power-up NOP cycles (>=100 us); sim shrinks
        T_REFI    : integer := 150;     -- auto-refresh interval in cycles (~7.8 us)
        CAS_LAT   : integer := 2;
        T_RCD     : integer := 2;        -- ACTIVE -> READ/WRITE
        T_RP      : integer := 2;        -- PRECHARGE period
        T_RFC     : integer := 4;        -- AUTO_REFRESH period
        T_MRD     : integer := 2;        -- LOAD_MODE period
        T_WR      : integer := 2         -- write recovery before precharge
    );
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;
        -- Wishbone-style slave (32-bit word)
        wb_adr   : in  std_logic_vector(ADDR_BITS-1 downto 0);
        wb_dat_i : in  std_logic_vector(31 downto 0);
        wb_dat_o : out std_logic_vector(31 downto 0);
        wb_we    : in  std_logic;
        wb_stb   : in  std_logic;
        wb_cyc   : in  std_logic;
        wb_ack   : out std_logic;
        ready    : out std_logic;        -- '1' once init done
        read_lat : in  std_logic_vector(3 downto 0) := "0100";  -- READ cmd -> first captured
                                         -- half-word, in cycles (CAS_LAT + register skew).
                                         -- Runtime-adjustable to tune SDRAM read capture on HW.
        -- SDRAM device
        sd_a     : out std_logic_vector(12 downto 0);
        sd_ba    : out std_logic_vector(1 downto 0);
        sd_dq    : inout std_logic_vector(15 downto 0);
        sd_cke   : out std_logic;
        sd_cs_n  : out std_logic;
        sd_ras_n : out std_logic;
        sd_cas_n : out std_logic;
        sd_we_n  : out std_logic;
        sd_dqml  : out std_logic;
        sd_dqmh  : out std_logic
    );
end sdram_controller;

architecture rtl of sdram_controller is

    -- command = (cs_n, ras_n, cas_n, we_n)
    constant CMD_NOP    : std_logic_vector(3 downto 0) := "0111";
    constant CMD_ACTIVE : std_logic_vector(3 downto 0) := "0011";
    constant CMD_READ   : std_logic_vector(3 downto 0) := "0101";
    constant CMD_WRITE  : std_logic_vector(3 downto 0) := "0100";
    constant CMD_PRE    : std_logic_vector(3 downto 0) := "0010";
    constant CMD_REF    : std_logic_vector(3 downto 0) := "0001";
    constant CMD_MRS    : std_logic_vector(3 downto 0) := "0000";
    constant CMD_DESL   : std_logic_vector(3 downto 0) := "1111";

    -- mode register: BL=2 (A2:0=001), sequential (A3=0), CAS=2 (A6:4=010)
    constant MODE_REG : std_logic_vector(12 downto 0) := "0000000100001";

    type state_t is (S_RESET, S_INIT_WAIT, S_INIT_PRE, S_INIT_REF, S_INIT_MRS,
                     S_IDLE, S_PRE, S_REFRESH, S_ACTIVE, S_READ_DATA, S_WRITE_DATA, S_RECOVER, S_ACK, S_GAP);
    signal state : state_t := S_RESET;

    signal cmd      : std_logic_vector(3 downto 0) := CMD_NOP;
    signal delay    : integer range 0 to T_INIT := 0;
    signal ref_cnt  : integer range 0 to T_REFI := 0;
    signal ref_due  : std_logic := '0';
    signal init_ref : integer range 0 to 8 := 0;

    -- latched request
    signal req_we   : std_logic := '0';
    signal req_dat  : std_logic_vector(31 downto 0) := (others => '0');
    -- Latched at ACCEPT time in S_IDLE. The old code re-derived row/col/bnk
    -- from wb_adr in every state, which was safe only because the master holds
    -- the address until ack. Open-row needs a stable request row to compare
    -- against the open one, and latching removes the dependency entirely.
    signal req_row  : std_logic_vector(12 downto 0) := (others => '0');
    signal req_col  : std_logic_vector(8 downto 0)  := (others => '0');
    signal req_bnk  : std_logic_vector(1 downto 0)  := (others => '0');

    -- ---------------------------------------------------------- open row
    signal row_open : std_logic := '0';                          -- a row is active
    signal cur_row  : std_logic_vector(12 downto 0) := (others => '0');
    signal cur_bnk  : std_logic_vector(1 downto 0)  := (others => '0');
    -- the PRECHARGE in flight is clearing the way for a REFRESH, not an ACTIVE
    signal pre_ref  : std_logic := '0';
    signal hw_addr  : unsigned(23 downto 0);          -- half-word address = word*2 (full 24-bit)
    signal cap_cnt  : integer range 0 to 15 := 0;

    signal dq_out   : std_logic_vector(15 downto 0) := (others => '0');
    signal dq_oe    : std_logic := '0';
    signal dqm      : std_logic_vector(1 downto 0) := "11";
    signal rd_lo    : std_logic_vector(15 downto 0) := (others => '0');

begin
    -- SDRAM command / bidir data
    sd_cs_n  <= cmd(3);
    sd_ras_n <= cmd(2);
    sd_cas_n <= cmd(1);
    sd_we_n  <= cmd(0);
    sd_cke   <= '1';
    sd_dqml  <= dqm(0);
    sd_dqmh  <= dqm(1);
    sd_dq    <= dq_out when dq_oe = '1' else (others => 'Z');

    hw_addr <= resize(unsigned(wb_adr) & '0', 24); -- word*2 (low half-word address)

    process (clk)
        variable col : std_logic_vector(8 downto 0);
        variable row : std_logic_vector(12 downto 0);
        variable bnk : std_logic_vector(1 downto 0);
    begin
        if rising_edge(clk) then
            -- address fields of the current request's half-word base
            col := std_logic_vector(hw_addr(8 downto 0));
            row := std_logic_vector(hw_addr(21 downto 9));
            bnk := std_logic_vector(hw_addr(23 downto 22));

            cmd    <= CMD_NOP;
            wb_ack <= '0';

            -- refresh interval counter (runs once initialised)
            if state = S_RESET or state = S_INIT_WAIT then
                ref_cnt <= 0; ref_due <= '0';
            elsif ref_cnt >= T_REFI then
                ref_due <= '1';
            else
                ref_cnt <= ref_cnt + 1;
            end if;

            if reset = '1' then
                state <= S_RESET; ready <= '0'; dq_oe <= '0'; dqm <= "11";
                delay <= 0; init_ref <= 0; ref_cnt <= 0; ref_due <= '0';
                -- the init sequence precharges all banks, so no row is open
                row_open <= '0'; pre_ref <= '0';
            else
                case state is

                    -- ---- initialisation ----------------------------------
                    when S_RESET =>
                        ready <= '0'; dq_oe <= '0'; dqm <= "11";
                        delay <= T_INIT; state <= S_INIT_WAIT;

                    when S_INIT_WAIT =>
                        if delay = 0 then
                            cmd <= CMD_PRE; sd_a <= (10 => '1', others => '0');  -- precharge all
                            delay <= T_RP; state <= S_INIT_PRE;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_PRE =>
                        if delay = 0 then
                            cmd <= CMD_REF; delay <= T_RFC; init_ref <= 1; state <= S_INIT_REF;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_REF =>
                        if delay = 0 then
                            if init_ref >= 8 then
                                cmd <= CMD_MRS; sd_a <= MODE_REG; sd_ba <= "00";
                                delay <= T_MRD; state <= S_INIT_MRS;
                            else
                                cmd <= CMD_REF; delay <= T_RFC; init_ref <= init_ref + 1;
                            end if;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_INIT_MRS =>
                        if delay = 0 then ready <= '1'; state <= S_IDLE;
                        else delay <= delay - 1; end if;

                    -- ---- normal operation --------------------------------
                    when S_IDLE =>
                        ready <= '1'; dq_oe <= '0'; dqm <= "11";
                        if ref_due = '1' then
                            -- AUTO REFRESH needs every bank idle. If a row is
                            -- still open we must close it first; skipping this
                            -- is the open-row bug that corrupts silently, and
                            -- sdram_model now asserts on it.
                            if row_open = '1' then
                                cmd <= CMD_PRE; sd_a <= (10 => '1', others => '0');  -- all banks
                                delay <= T_RP - 1; pre_ref <= '1'; row_open <= '0';
                                state <= S_PRE;
                            else
                                cmd <= CMD_REF; delay <= T_RFC; ref_due <= '0'; ref_cnt <= 0;
                                state <= S_REFRESH;
                            end if;
                        elsif wb_cyc = '1' and wb_stb = '1' then
                            req_we <= wb_we; req_dat <= wb_dat_i;
                            req_row <= row; req_col <= col; req_bnk <= bnk;
                            if row_open = '1' and row = cur_row and bnk = cur_bnk then
                                -- ROW HIT. The row is already active, so skip
                                -- both the ACTIVE command and the tRCD wait and
                                -- issue the column access directly. This is the
                                -- entire point of the policy: measured 51-61%
                                -- of transactions land here.
                                delay <= 0; state <= S_ACTIVE;
                            elsif row_open = '1' then
                                -- ROW MISS with a row open: close it first.
                                cmd <= CMD_PRE; sd_a <= (10 => '1', others => '0');
                                -- T_RP-1, not T_RP: the command is issued from
                                -- THIS state, so S_PRE counting down to 0 already
                                -- contributes one cycle of separation before the
                                -- ACTIVE goes out. Without the -1 the row miss
                                -- costs a cycle MORE than the old auto-precharge
                                -- controller did, which showed up as diff-row
                                -- 16.0 vs 15.0 cycles in tb_sdram_perf.
                                --
                                -- Deliberately NOT applied to the pre-existing
                                -- T_RCD wait: that path runs on the board today
                                -- and this change has no business retiming it.
                                -- sdram_model asserts tRP, so if this is ever
                                -- too tight the bench says so rather than the
                                -- hardware.
                                delay <= T_RP - 1; pre_ref <= '0'; row_open <= '0';
                                state <= S_PRE;
                            else
                                cmd <= CMD_ACTIVE; sd_a <= row; sd_ba <= bnk;
                                delay <= T_RCD; state <= S_ACTIVE;
                                row_open <= '1'; cur_row <= row; cur_bnk <= bnk;
                            end if;
                        end if;

                    -- Precharge complete. Either the refresh that wanted the
                    -- banks idle, or the ACTIVE for the row that missed.
                    when S_PRE =>
                        if delay = 0 then
                            if pre_ref = '1' then
                                cmd <= CMD_REF; delay <= T_RFC; ref_due <= '0'; ref_cnt <= 0;
                                state <= S_REFRESH;
                            else
                                cmd <= CMD_ACTIVE; sd_a <= req_row; sd_ba <= req_bnk;
                                delay <= T_RCD; state <= S_ACTIVE;
                                row_open <= '1'; cur_row <= req_row; cur_bnk <= req_bnk;
                            end if;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_REFRESH =>
                        if delay = 0 then state <= S_IDLE;
                        else delay <= delay - 1; end if;

                    when S_ACTIVE =>
                        if delay = 0 then
                            -- Issue READ/WRITE with A10=0: NO auto-precharge,
                            -- the row stays open for the next access. Entered
                            -- with delay=0 on a row hit, so this is the very
                            -- next cycle after S_IDLE in that case.
                            sd_a <= "00" & '0' & '0' & req_col; sd_ba <= req_bnk;
                            if req_we = '1' then
                                cmd <= CMD_WRITE;
                                dq_out <= req_dat(15 downto 0); dq_oe <= '1'; dqm <= "00";
                                state <= S_WRITE_DATA;
                            else
                                cmd <= CMD_READ; dqm <= "00"; dq_oe <= '0';
                                cap_cnt <= to_integer(unsigned(read_lat)); state <= S_READ_DATA;
                            end if;
                        else
                            delay <= delay - 1;
                        end if;

                    when S_WRITE_DATA =>
                        -- second half-word on the cycle after the WRITE command
                        dq_out <= req_dat(31 downto 16); dq_oe <= '1'; dqm <= "00";
                        -- tWR only, NOT tWR+tRP: nothing is being precharged
                        -- here any more. The wait still has to happen, because
                        -- the next row miss may precharge immediately and tWR
                        -- must have elapsed by then.
                        delay <= T_WR; state <= S_RECOVER;

                    when S_READ_DATA =>
                        -- wait READ_LAT, then capture 2 half-words on consecutive cycles
                        if cap_cnt > 1 then
                            cap_cnt <= cap_cnt - 1;
                        elsif cap_cnt = 1 then
                            rd_lo <= sd_dq; cap_cnt <= 0;
                        else
                            wb_dat_o <= sd_dq & rd_lo;      -- high & low (held until read)
                            -- No precharge on a read any more, so no tRP wait
                            -- before acking. This is where most of the open-row
                            -- saving actually shows up.
                            delay <= 0; state <= S_RECOVER;
                        end if;

                    when S_RECOVER =>
                        -- precharge / write-recovery time before acking
                        dq_oe <= '0'; dqm <= "11";
                        if delay = 0 then state <= S_ACK;
                        else delay <= delay - 1; end if;

                    when S_ACK =>
                        -- Ack for EXACTLY ONE cycle, then a mandatory ack-low
                        -- gap (S_GAP) before returning to IDLE. The data cache
                        -- issues back-to-back Wishbone cycles with stb HELD (a
                        -- dirty instruction-fetch miss FLUSHes the old line then
                        -- READs the refill without ever dropping stb). The old
                        -- "hold ack until stb drops" made the refill READ
                        -- complete against the FLUSH write's stale ack/data ->
                        -- the code word read back as 0 and the OS boot derailed
                        -- in memory_top. The S_GAP cycle gives the master time
                        -- to either drop stb (single request done) or present
                        -- the next request's address, so IDLE never re-runs a
                        -- still-asserted request.
                        wb_ack <= '1';
                        state  <= S_GAP;

                    when S_GAP =>
                        state <= S_IDLE;

                    when others =>
                        state <= S_RESET;
                end case;
            end if;
        end if;
    end process;
end rtl;
