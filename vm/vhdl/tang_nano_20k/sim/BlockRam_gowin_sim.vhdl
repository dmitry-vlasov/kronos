library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- ===========================================================================
-- BlockRam modelled as GOWIN BSRAM behaves -- the model this port has been
-- missing, and the one place simulation and silicon are known to disagree.
--
-- Every Tang Nano 9K simulation so far has used onechipbook_kronos/sim/
-- BlockRam_sim.vhdl, which is faithful to CYCLONE M4K:
--
--     same-port read-during-write   -> NEW data (write-first, Cyclone FORCES
--                                      NEW_DATA_NO_NBE_READ)
--     mixed-port read-during-write  -> 'X'
--
-- But the Tang Nano synthesises src/BlockRam.vhdl, whose port processes read
-- only in the `else` branch of the write test. That codes Gowin's DPB
-- WRITE_MODE 2'b00 -- the output is HELD during a write. Its own header says
-- so, and flags the consequence as an assumption to verify rather than a fact:
-- "Three different behaviours across sim / Cyclone / Gowin ... TREAT THAT AS AN
-- ASSUMPTION TO VERIFY ON THIS BOARD."
--
-- It was never verified. So the two configurations differ in exactly the way
-- that produces the observed symptom -- a design that is clean in every
-- simulation and silent on the board -- and the difference has never been
-- simulated in either direction.
--
-- This model closes that gap: same-port read-during-write HOLDS the output.
-- The mixed-port hazard and the fabric forwarding repair are identical to the
-- Cyclone model, because src/BlockRam.vhdl repairs the mixed-port case exactly
-- as the Altera build does; only the same-port mode differs.
--
-- Substituting this for BlockRam_sim answers one question with no hardware:
--
--   the machine still runs -> the cache does not depend on same-port RDW, and
--                             the hardware failure is elsewhere
--   the machine breaks     -> the failure is REPRODUCED IN SIMULATION, and the
--                             fix is to make src/BlockRam.vhdl write-through
--                             (Gowin WRITE_MODE 2'b01), which is what Cyclone
--                             forces and what the cache was written against
-- ===========================================================================

entity BlockRam is
    generic (
        ADDR_W : integer := 9;          -- depth = 2**ADDR_W
        DATA_W : integer := 32
    );
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';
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

architecture gowin_behavioural of BlockRam is
    type ram_type is array (0 to 2**ADDR_W - 1) of std_logic_vector(DATA_W-1 downto 0);
    signal ram : ram_type := (others => (others => '0'));

    signal do0_ram, do1_ram : std_logic_vector(DATA_W-1 downto 0) := (others => '0');

    signal fwd_to_0, fwd_to_1 : std_logic := '0';
    signal di_for0, di_for1   : std_logic_vector(DATA_W-1 downto 0) := (others => '0');
begin

    raw : process (clock)
        variable same : boolean;
    begin
        if rising_edge(clock) then
            same := (a0 = a1);

            if en0 = '1' and we0 = '1' then
                ram(conv_integer(unsigned(a0))) <= di0;
            end if;
            if en1 = '1' and we1 = '1' then
                ram(conv_integer(unsigned(a1))) <= di1;
            end if;

            -- Port 0. THE ONE DIFFERENCE FROM THE CYCLONE MODEL: on a write the
            -- output is not updated at all, so it keeps showing whatever the
            -- last read returned -- Gowin WRITE_MODE 2'b00.
            if en0 = '1' then
                if we0 = '1' then
                    null;                                 -- same-port: HELD
                elsif same and en1 = '1' and we1 = '1' then
                    do0_ram <= (others => 'X');           -- mixed-port: UNDEFINED
                else
                    do0_ram <= ram(conv_integer(unsigned(a0)));
                end if;
            end if;

            if en1 = '1' then
                if we1 = '1' then
                    null;                                 -- same-port: HELD
                elsif same and en0 = '1' and we0 = '1' then
                    do1_ram <= (others => 'X');           -- mixed-port: UNDEFINED
                else
                    do1_ram <= ram(conv_integer(unsigned(a1)));
                end if;
            end if;
        end if;
    end process;

    -- Fabric repair for the mixed-port hazard, mirroring src/BlockRam.vhdl
    -- exactly -- unchanged from the Cyclone model, because that repair is
    -- vendor-neutral fabric logic and is present in both builds.
    fwd : process (clock)
    begin
        if rising_edge(clock) then
            if en1 = '1' then
                di_for1 <= di0;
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

end architecture gowin_behavioural;
