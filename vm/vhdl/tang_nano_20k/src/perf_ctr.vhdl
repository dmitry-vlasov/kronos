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
-- ============================================================================

entity perf_ctr is
    port (
        clk, reset : in  std_logic;
        stb, we    : in  std_logic;
        adr        : in  std_logic_vector(2 downto 0);
        dat_i      : in  std_logic_vector(31 downto 0);
        dat_o      : out std_logic_vector(31 downto 0);
        ev_rd, ev_wr, ev_busy, ev_rowmiss, ev_idle, ev_access : in std_logic;
        -- bank 1 (defaults keep the old instantiations and the testbench legal)
        ev_instr, ev_dstall, ev_istall, ev_mispred : in std_logic := '0';
        ev_draw, ev_stall, ev_draws                : in std_logic := '0'
    );
end perf_ctr;

architecture rtl of perf_ctr is
    -- slots 0 and 8 never count: CTL reads its own word in either bank, and an
    -- undefined address (the CPU's before reset, in simulation) indexes 0
    -- instead of falling outside
    type ctr_t is array (0 to 15) of unsigned(31 downto 0);
    signal ctr : ctr_t := (others => (others => '0'));
    signal run, bank : std_logic := '0';
begin
    process (clk)
        variable ev : std_logic_vector(0 to 15);
    begin
        if rising_edge(clk) then
            ev := '0' & '1' & ev_rd & ev_wr & ev_busy & ev_rowmiss & ev_idle & ev_access
                & '0' & ev_instr & ev_dstall & ev_istall & ev_mispred & ev_draw
                & ev_stall & ev_draws;
            if reset = '1' then
                run  <= '0';
                bank <= '0';
                ctr <= (others => (others => '0'));
            elsif stb = '1' and we = '1' and adr = "000" then
                run  <= dat_i(0);
                bank <= dat_i(2);
                if dat_i(1) = '1' then
                    ctr <= (others => (others => '0'));
                end if;
            elsif run = '1' then
                for k in 0 to 15 loop
                    if ev(k) = '1' then
                        ctr(k) <= ctr(k) + 1;
                    end if;
                end loop;
            end if;
        end if;
    end process;

    dat_o <= (31 downto 3 => '0') & bank & '0' & run when adr = "000" else
             std_logic_vector(ctr(to_integer(unsigned(bank & adr))));
end rtl;
