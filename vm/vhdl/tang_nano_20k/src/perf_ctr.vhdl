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
-- ============================================================================

entity perf_ctr is
    port (
        clk, reset : in  std_logic;
        stb, we    : in  std_logic;
        adr        : in  std_logic_vector(2 downto 0);
        dat_i      : in  std_logic_vector(31 downto 0);
        dat_o      : out std_logic_vector(31 downto 0);
        ev_rd, ev_wr, ev_busy, ev_rowmiss, ev_idle, ev_access : in std_logic
    );
end perf_ctr;

architecture rtl of perf_ctr is
    -- slot 0 never counts: CTL reads its own word, and an undefined address
    -- (the CPU's before reset, in simulation) indexes 0 instead of falling outside
    type ctr_t is array (0 to 7) of unsigned(31 downto 0);
    signal ctr : ctr_t := (others => (others => '0'));
    signal run : std_logic := '0';
begin
    process (clk)
        variable ev : std_logic_vector(0 to 7);
    begin
        if rising_edge(clk) then
            ev := '0' & '1' & ev_rd & ev_wr & ev_busy & ev_rowmiss & ev_idle & ev_access;
            if reset = '1' then
                run <= '0';
                ctr <= (others => (others => '0'));
            elsif stb = '1' and we = '1' and adr = "000" then
                run <= dat_i(0);
                if dat_i(1) = '1' then
                    ctr <= (others => (others => '0'));
                end if;
            elsif run = '1' then
                for k in 0 to 7 loop
                    if ev(k) = '1' then
                        ctr(k) <= ctr(k) + 1;
                    end if;
                end loop;
            end if;
        end if;
    end process;

    dat_o <= (31 downto 1 => '0') & run when adr = "000" else
             std_logic_vector(ctr(to_integer(unsigned(adr))));
end rtl;
