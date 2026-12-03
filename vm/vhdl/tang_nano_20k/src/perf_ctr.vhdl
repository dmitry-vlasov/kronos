library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- perf_ctr -- the memory path's performance counters (2026-11-28, ROADMAP
-- direction 6). Eight words at I/O 050h-057h (0xFFFFF050 for a C int pointer):
--
--   050h CTL      write: bit 0 = run, bit 1 = clear every counter (both may be
--                 set in one write: clear and run). Read: bit 0 = running.
--   051h CYCLES   clocks while running
--   052h RD       CPU reads the SDRAM answered (cache read misses, instruction
--                 refills, uncached reads)
--   053h WR       CPU writes the SDRAM took (dirty write-backs, write-throughs)
--   054h BUSY     clocks with a CPU request at the SDRAM -- from its strobe to
--                 its ack, waits for a disk DMA word or a refresh included
--   055h ROWMISS  SDRAM accesses (CPU or disk) that had to open their row
--   056h IDLE     clocks the CPU sat in its idle loop (waiting for an interrupt)
--   057h ACCESS   SDRAM accesses through the CPU/disk port (CPU + disk DMA)
--
-- The events are one-clock strobes from the top level; the counters wrap at
-- 2^32 (93 s at 46 MHz for CYCLES -- read them more often than that, or take
-- the differences modulo 2^32).
--
-- BANK 1 (2026-12-01, ROADMAP direction 8 phase 0): the CPU-path counters.
-- CTL bit 2 picks which bank a read of words 1-7 returns; EVERY counter in
-- both banks counts whenever run = 1, whatever the read bank, so a benchmark
-- needs no new flags: clear+run, run it, stop, read bank 0, then bank 1.
--
--   CTL write bit 2 = read bank; CTL read: bit 0 = running, bit 2 = bank.
--   bank1 051h INSTR    M-instructions retired (cmd_end on an unstalled clock)
--   bank1 052h DSTALL   clocks stalled with the data cache not ready
--   bank1 053h ISTALL   clocks stalled with the instruction cache not ready
--                       (and the data cache ready: the split is exclusive)
--   bank1 054h MISPRED  way-mispredicted loads (one count each)
--   bank1 055h DRAW     clocks inside the SYS 10h-17h drawer microcode
--   bank1 056h STALL    all stalled clocks (DSTALL + ISTALL + I/O waits)
--   bank1 057h DRAWS    drawer clocks that were also stalled (DRAW's memory share)
--
-- BANKS 2 AND 3 (2026-12-03, direction 8 cycle cuts): THE STALL SPLIT. Bank 1's
-- DSTALL/ISTALL names were wrong: dbg_cpu's ready_d is DECODE's ready (low only
-- on a fall_back), ready_s is DataStorage's (the D-cache AND the fetch unit) --
-- so "DSTALL" counts fall_backs and "ISTALL" D-misses plus fetch waits. These
-- banks take the two readinesses from DataStorage separately (dbg_rdy) and
-- split the fetch waits by the class of the instruction EXECUTING (the last
-- unstalled dispatch, from the dispatch µaddress 7xxh):
--   CTL write bits 3..2 = read bank (0..3); CTL read: bit 0 running, 3..2 bank.
--   bank2 051h DWAIT    stalled clocks with the D-cache not ready
--   bank2 052h FWAIT    stalled clocks, D-cache ready, the fetch unit not ready
--   bank2 053h FW_LJ    FWAIT after a long jump   (18 19 1C 1D)
--   bank2 054h FW_SJ    FWAIT after a short jump  (1A 1B 1E 1F)
--   bank2 055h FW_CL    FWAIT after a call        (CC-CF D0-DF F7)
--   bank2 056h FW_RT    FWAIT after RTN           (CA)
--   bank2 057h FW_SY    FWAIT after SYS           (FC)
--   bank3 051h FW_EV    fetch waits (rising edges of FWAIT)
--   bank3 052h FW_MEM   FWAIT clocks with the fetch port in an SDRAM read
--   bank3 053h N_LJ     long jumps dispatched
--   bank3 054h N_SJ     short jumps dispatched
--   bank3 055h N_CL     calls dispatched
--   bank3 056h N_RT     RTN dispatched
--   bank3 057h N_SY     SYS dispatched
-- ============================================================================

entity perf_ctr is
    generic (
        -- 4 = banks 2/3 readable (the top's PERF_SPLIT); 2 = CTL bit 3 ignored,
        -- exactly the two-bank block of before (no extra logic on the I/O read path)
        BANKS : integer := 4);
    port (
        clk, reset : in  std_logic;
        stb, we    : in  std_logic;
        adr        : in  std_logic_vector(2 downto 0);
        dat_i      : in  std_logic_vector(31 downto 0);
        dat_o      : out std_logic_vector(31 downto 0);
        ev_rd, ev_wr, ev_busy, ev_rowmiss, ev_idle, ev_access : in std_logic;
        -- bank 1 (defaults keep the old instantiations and the testbench legal)
        ev_instr, ev_dstall, ev_istall, ev_mispred : in std_logic := '0';
        ev_draw, ev_stall, ev_draws                : in std_logic := '0';
        -- banks 2 and 3 (the stall split)
        ev_dwait, ev_fwait, ev_fw_lj, ev_fw_sj, ev_fw_cl, ev_fw_rt, ev_fw_sy : in std_logic := '0';
        ev_fw_ev, ev_fw_mem, ev_n_lj, ev_n_sj, ev_n_cl, ev_n_rt, ev_n_sy     : in std_logic := '0'
    );
end perf_ctr;

architecture rtl of perf_ctr is
    -- slots 0, 8, 16 and 24 never count: CTL reads its own word in either bank, and an
    -- undefined address (the CPU's before reset, in simulation) indexes 0
    -- instead of falling outside
    type ctr_t is array (0 to 8 * BANKS - 1) of unsigned(31 downto 0);
    signal ctr : ctr_t := (others => (others => '0'));
    signal run : std_logic := '0';
    signal bank : std_logic_vector(1 downto 0) := "00";
begin
    process (clk)
        variable ev  : std_logic_vector(0 to 31);
    begin
        if rising_edge(clk) then
            ev := '0' & '1' & ev_rd & ev_wr & ev_busy & ev_rowmiss & ev_idle & ev_access
                & '0' & ev_instr & ev_dstall & ev_istall & ev_mispred & ev_draw
                & ev_stall & ev_draws
                & '0' & ev_dwait & ev_fwait & ev_fw_lj & ev_fw_sj & ev_fw_cl & ev_fw_rt & ev_fw_sy
                & '0' & ev_fw_ev & ev_fw_mem & ev_n_lj & ev_n_sj & ev_n_cl & ev_n_rt & ev_n_sy;
            if reset = '1' then
                run  <= '0';
                bank <= "00";
                ctr <= (others => (others => '0'));
            elsif stb = '1' and we = '1' and adr = "000" then
                run  <= dat_i(0);
                bank <= dat_i(3 downto 2);
                if BANKS = 2 then bank(1) <= '0'; end if;
                if dat_i(1) = '1' then
                    ctr <= (others => (others => '0'));
                end if;
            elsif run = '1' then
                for k in 0 to 8 * BANKS - 1 loop
                    if ev(k) = '1' then
                        ctr(k) <= ctr(k) + 1;
                    end if;
                end loop;
            end if;
        end if;
    end process;

    g4 : if BANKS = 4 generate
        dat_o <= (31 downto 4 => '0') & bank & '0' & run when adr = "000" else
                 std_logic_vector(ctr(to_integer(unsigned(bank & adr))));
    end generate;
    g2 : if BANKS /= 4 generate   -- the two-bank block of before, bit for bit
        dat_o <= (31 downto 3 => '0') & bank(0) & '0' & run when adr = "000" else
                 std_logic_vector(ctr(to_integer(unsigned(bank(0) & adr))));
    end generate;
end rtl;
