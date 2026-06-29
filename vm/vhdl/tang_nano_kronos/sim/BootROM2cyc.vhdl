-- SIM ONLY: 2-cycle-latency wrapper around BootROM.
-- Models a Gowin pROM/BSRAM that registers its output (read latency = 2 cycles)
-- instead of the 1-cycle behavioral model. Used to reproduce the hardware
-- boot-copy corruption in GHDL.
library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity BootROM2cyc is
    port (
        clock : in std_logic;
        en    : in std_logic;
        addr  : in std_logic_vector(8 downto 0);
        data  : out std_logic_vector(31 downto 0));
end BootROM2cyc;

architecture sim of BootROM2cyc is
    signal d1 : std_logic_vector(31 downto 0);
begin
    inner : entity work.BootROM
        port map (clock => clock, en => en, addr => addr, data => d1);

    -- extra output register => +1 cycle of read latency (total = 2)
    process (clock)
    begin
        if rising_edge(clock) then
            if en = '1' then
                data <= d1;
            end if;
        end if;
    end process;
end sim;
