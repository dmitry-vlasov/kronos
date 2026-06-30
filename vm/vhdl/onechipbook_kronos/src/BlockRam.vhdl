library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Inferred true dual-port block RAM (512 x 32), read-first.
-- Replaces the Xilinx RAMB16_S36_S36 hard-instantiation in common/BlockRam.vhdl.
--
-- Written so BOTH Quartus (infers an Altera M4K, read-first dual-port) and GHDL
-- accept the SAME file -- a single description for synthesis and simulation. This
-- is the exact coding style that the Tang Nano bring-up ended up using as the
-- final, working block-RAM (inferred dual-port identical to BlockRam_sim);
-- prefer inferred RAM over hand-wired vendor primitives.
--
-- DataCacheFM instantiates four of these (cache keys, cache data, tlb0, tlb1)
-- without connecting `reset`, so the output-register reset is constant '0' and
-- is optimised away -- leaving a clean M4K. Read-first matches the original
-- WRITE_MODE_A/B = "READ_FIRST".

entity BlockRam is
    -- mode : read-first ; clock: rising ; write/clock enable: high
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';   -- optional output-register reset (default off)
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

architecture Behaviour of BlockRam is
    type ram_type is array (0 to 511) of std_logic_vector(31 downto 0);
    signal ram : ram_type := (others => (others => '0'));
begin
    process (clock)
    begin
        if rising_edge(clock) then
            -- Port 0 (read-first: read returns the OLD contents on a write)
            if reset = '1' then
                do0 <= (others => '0');
            elsif en0 = '1' then
                if we0 = '1' then
                    ram(conv_integer(unsigned(a0))) <= di0;
                end if;
                do0 <= ram(conv_integer(unsigned(a0)));
            end if;

            -- Port 1
            if reset = '1' then
                do1 <= (others => '0');
            elsif en1 = '1' then
                if we1 = '1' then
                    ram(conv_integer(unsigned(a1))) <= di1;
                end if;
                do1 <= ram(conv_integer(unsigned(a1)));
            end if;
        end if;
    end process;
end architecture Behaviour;
