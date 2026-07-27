library ieee;
use ieee.std_logic_1164.all;
use work.uCmdBits.all;

-- Isolation probe: Microcode ROM only. If GowinSynthesis infers it into BSRAM
-- this reports ~0 LUTs and a handful of BSRAM blocks. If it does not, the ROM
-- (2048 x 40 = 81,920 bits) lands in LUTs and dominates the whole design.
entity probe_microcode is
    port (
        clock : in  std_logic;
        en    : in  std_logic;
        addr  : in  std_logic_vector(10 downto 0);
        data  : out std_logic_vector(ucmd_bits));
end probe_microcode;

architecture probe of probe_microcode is
begin
    rom : entity work.Microcode
        port map (clock => clock, en => en, addr => addr, data => data);
end architecture probe;
