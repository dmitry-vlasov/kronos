library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Behavioural true dual-port BlockRam for GHDL simulation only. The synthesis
-- build uses the explicit altsyncram in ../src/BlockRam.vhdl (GHDL can't
-- elaborate altsyncram). Read-first, 1-cycle registered read -- matches the
-- semantics the altsyncram is configured for.

entity BlockRam is
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';
        en0    : in std_logic;
        en1    : in std_logic;
        we0    : in std_logic;
        we1    : in std_logic;
        a0     : in std_logic_vector(8 downto 0);
        a1     : in std_logic_vector(8 downto 0);
        di0    : in std_logic_vector(31 downto 0);
        di1    : in std_logic_vector(31 downto 0);
        do0    : out std_logic_vector(31 downto 0);
        do1    : out std_logic_vector(31 downto 0)
    );
end BlockRam;

architecture behavioural of BlockRam is
    type ram_type is array (0 to 511) of std_logic_vector(31 downto 0);
    signal ram : ram_type := (others => (others => '0'));
begin
    process (clock)
    begin
        if rising_edge(clock) then
            if en0 = '1' then
                if we0 = '1' then ram(conv_integer(unsigned(a0))) <= di0; end if;
                do0 <= ram(conv_integer(unsigned(a0)));      -- read-first (old data)
            end if;
            if en1 = '1' then
                if we1 = '1' then ram(conv_integer(unsigned(a1))) <= di1; end if;
                do1 <= ram(conv_integer(unsigned(a1)));
            end if;
        end if;
    end process;
end architecture behavioural;
