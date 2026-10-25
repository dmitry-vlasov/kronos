library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- True dual-port block RAM for Gowin GW1N BSRAM -- the Tang Nano 9K counterpart
-- of onechipbook_kronos/src/BlockRam.vhdl (Altera altsyncram).
--
-- INFERRED, NOT A HAND-INSTANTIATED PRIMITIVE. This is deliberate and it is the
-- single most expensive lesson the last Tang Nano port produced: the old
-- GowinBlockRam.vhdl hand-wired Gowin `DPB` primitives, was the one cache
-- component never validated in simulation (sim used the behavioural model
-- instead), and corrupted CPU read data on hardware in a way no sim could show.
-- The fix then was to reimplement it as inferred BSRAM, and the rule that came
-- out of it is: prefer inferred BSRAM over vendor primitives, and never let a
-- `*_sim` stub stand in for a primitive wrapper.
--
-- DataCacheFM writes on BOTH ports (cache_keys/cache_data), so this must infer
-- as true dual-port. If GowinSynthesis fails to infer it, the arrays collapse
-- into registers -- a ~16k-FF blow-up per instance that will not fit. THE FIT
-- REPORT IS THE CHECK: BSRAM count must be non-zero and the register count must
-- stay near the Altera build's. Do not assume; read the numbers.
--
-- Read latency is ONE cycle (address registered, output unregistered) to match
-- the Altera build and the behavioural model. Gowin BSRAM defaults to a
-- registered output (2 cycles) in pipeline mode; this coding style -- a single
-- registered read inside the port process -- selects the 1-cycle "normal" mode.
-- The previous port recorded Gowin pROM/BSRAM at 2 cycles and had to delay the
-- CPU ack for it, so CONFIRM the achieved latency in simulation before trusting
-- the cache timing.

entity BlockRam is
    generic (
        ADDR_W : integer := 9;          -- depth = 2**ADDR_W
        DATA_W : integer := 32
    );
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';   -- unused (kept for interface compatibility)
        en0    : in std_logic;
        en1    : in std_logic;
        we0    : in std_logic;
        we1    : in std_logic;
        a0     : in std_logic_vector(ADDR_W-1 downto 0);
        a1     : in std_logic_vector(ADDR_W-1 downto 0);
        di0    : in std_logic_vector(DATA_W-1 downto 0);
        di1    : in std_logic_vector(DATA_W-1 downto 0);
        do0    : out std_logic_vector(DATA_W-1 downto 0);
        do1    : out std_logic_vector(DATA_W-1 downto 0)
    );
end BlockRam;

architecture gowin of BlockRam is

    type ram_type is array (0 to 2**ADDR_W - 1) of std_logic_vector(DATA_W-1 downto 0);
    signal ram : ram_type;

    attribute syn_ramstyle : string;
    attribute syn_ramstyle of ram : signal is "block_ram";

    signal do0_ram, do1_ram   : std_logic_vector(DATA_W-1 downto 0);
    signal fwd_to_0, fwd_to_1 : std_logic := '0';
    signal di_for0, di_for1   : std_logic_vector(DATA_W-1 downto 0) := (others => '0');

begin

    -- ---- mixed-port read-during-write FORWARDING ----
    -- Carried over verbatim from the Altera build, and it is vendor-neutral
    -- because the defect is: on Cyclone M4K mixed-port RDW is DONT_CARE, and on
    -- Gowin BSRAM it is equally undefined. Same bug, both vendors -- it is what
    -- forced the cache bypass on this board AND on the OneChipBook. Detecting
    -- the collision and supplying the written data from fabric costs one
    -- comparator and one mux per direction and no extra BSRAM.
    --
    -- CRITICAL: gate each direction by the READING port's clock enable, or a
    -- stale flag fires against a held output and injects wrong data. The cache
    -- RAMs run with en0=en1='1', but tlb0/tlb1 gate their reads, so an ungated
    -- version corrupts TLB reads -- a fetch derail.
    fwd : process (clock)
    begin
        if rising_edge(clock) then
            if en1 = '1' then
                di_for1 <= di0;
                -- port 0 wins if both write: simultaneous writes to one address
                -- are a design error anyway, and fixed priority at least keeps
                -- the two outputs self-consistent
                if a0 = a1 and we0 = '1' and en0 = '1' then
                    fwd_to_1 <= '1';
                else
                    fwd_to_1 <= '0';
                end if;
            end if;
            if en0 = '1' then
                di_for0 <= di1;
                if a0 = a1 and we1 = '1' and we0 = '0' and en1 = '1' then
                    fwd_to_0 <= '1';
                else
                    fwd_to_0 <= '0';
                end if;
            end if;
        end if;
    end process;

    do0 <= di_for0 when fwd_to_0 = '1' else do0_ram;
    do1 <= di_for1 when fwd_to_1 = '1' else do1_ram;

    -- Two symmetric port processes over one shared signal array: the standard
    -- true-dual-port inference template.
    --
    -- SAME-PORT read-during-write: the output is HELD during a write
    -- (Gowin WRITE_MODE = 2'b00). This is a constrained choice, not a free one:
    --
    --   * Gowin's true dual-port DPB implements only 2'b00 (output held) and
    --     2'b01 (write-through). Coding read-first infers 2'b10 and
    --     place-and-route rejects it outright:
    --       ERROR (PA2122) : Not support (DPB) WRITE_MODE0 = 2'b10
    --     So the behavioural model in sim (read-first) can never be matched.
    --   * The OneChipBook runs NEW_DATA_NO_NBE_READ -- Cyclone forces it and
    --     Quartus rejects OLD_DATA for the family. So this board does NOT match
    --     the Altera hardware either.
    --
    -- Three different behaviours across sim / Cyclone / Gowin. What makes that
    -- survivable is DataCacheFM's MARK state: tags are written only in READ and
    -- MARK and read only in CACHE, so same-port read-during-write should never
    -- be exercised on a tag array. TREAT THAT AS AN ASSUMPTION TO VERIFY ON
    -- THIS BOARD, not a fact inherited for free -- and revisit 2'b00 vs 2'b01
    -- in phase 2 against what the cache actually requires.
    port_a : process (clock)
    begin
        if rising_edge(clock) then
            if en0 = '1' then
                if we0 = '1' then
                    ram(to_integer(unsigned(a0))) <= di0;
                else
                    do0_ram <= ram(to_integer(unsigned(a0)));
                end if;
            end if;
        end if;
    end process;

    port_b : process (clock)
    begin
        if rising_edge(clock) then
            if en1 = '1' then
                if we1 = '1' then
                    ram(to_integer(unsigned(a1))) <= di1;
                else
                    do1_ram <= ram(to_integer(unsigned(a1)));
                end if;
            end if;
        end if;
    end process;

end architecture gowin;
