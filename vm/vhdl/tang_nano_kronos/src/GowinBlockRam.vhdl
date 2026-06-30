library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Dual-port Block RAM for the Kronos caches/TLB on Tang Nano 9K.
-- Replaces Xilinx RAMB16_S36_S36.
--
-- Implemented as an INFERRED dual-port BSRAM (not a hand-instantiated DPB
-- primitive). The previous version instantiated two 16-bit Gowin DPB blocks by
-- hand with BLK_SEL; that path is never exercised by the GHDL testbenches (they
-- use BlockRam_sim) and turned out to corrupt cache reads on real silicon while
-- the main RAM -- a simple inferred BSRAM -- worked fine. This architecture is
-- byte-for-byte the behaviour of sim/BlockRam_sim.vhdl, so the design the cache
-- was verified against in simulation is exactly what gets synthesised, and it
-- uses the same inference the (working) internal_ram relies on.
--   mode : read-first, clock rise, write/clock-enable high, output reg reset.

entity BlockRam is
    port (
	clock  : in std_logic;
	reset  : in std_logic := '0';  -- active high; clears the output registers
	en0    : in std_logic;
	en1    : in std_logic;
	we0    : in std_logic;
	we1    : in std_logic;
	a0     : in std_logic_vector(8 downto 0);
	a1     : in std_logic_vector(8 downto 0);
	di0    : in std_logic_vector(31 downto 0);
	di1    : in std_logic_vector(31 downto 0);
	do0    : out std_logic_vector(31 downto 0);
	do1    : out std_logic_vector(31 downto 0));
end BlockRam;

architecture Behaviour of BlockRam is
    type ram_type is array (0 to 511) of std_logic_vector(31 downto 0);
    signal ram : ram_type := (others => (others => '0'));
begin
    -- NO-CHANGE write mode: the read output is updated only on non-write cycles.
    -- (Reading unconditionally during a write infers WRITE_MODE=2'b10, which the
    -- Gowin DPB does not support -- it allows only 2'b00/2'b01. The cache never
    -- uses the read data on a write cycle, so no-change is correct here and
    -- matches the original DPB's WRITE_MODE="00".)
    process (clock)
    begin
        if rising_edge(clock) then
            -- Port 0
            if reset = '1' then
                do0 <= (others => '0');
            elsif en0 = '1' then
                if we0 = '1' then
                    ram(conv_integer(unsigned(a0))) <= di0;
                else
                    do0 <= ram(conv_integer(unsigned(a0)));
                end if;
            end if;

            -- Port 1
            if reset = '1' then
                do1 <= (others => '0');
            elsif en1 = '1' then
                if we1 = '1' then
                    ram(conv_integer(unsigned(a1))) <= di1;
                else
                    do1 <= ram(conv_integer(unsigned(a1)));
                end if;
            end if;
        end if;
    end process;
end Behaviour;
