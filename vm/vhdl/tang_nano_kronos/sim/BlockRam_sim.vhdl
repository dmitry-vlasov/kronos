library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Behavioral model of BlockRam for simulation
-- Simple dual-port RAM

entity BlockRam is
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';  -- Reset input (active high), default to '0' for backward compatibility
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

architecture Behavioral of BlockRam is
    type ram_type is array (0 to 511) of std_logic_vector(31 downto 0);
    signal ram : ram_type := (others => (others => '0'));
begin
    process (clock)
    begin
        if rising_edge(clock) then
            -- Port 0 (NO-CHANGE write mode: matches GowinBlockRam / Gowin DPB "00")
            if reset = '1' then
                do0 <= (others => '0');  -- Reset output register
            elsif en0 = '1' then
                if we0 = '1' then
                    ram(conv_integer(unsigned(a0))) <= di0;
                else
                    do0 <= ram(conv_integer(unsigned(a0)));
                end if;
            end if;

            -- Port 1
            if reset = '1' then
                do1 <= (others => '0');  -- Reset output register
            elsif en1 = '1' then
                if we1 = '1' then
                    ram(conv_integer(unsigned(a1))) <= di1;
                else
                    do1 <= ram(conv_integer(unsigned(a1)));
                end if;
            end if;
        end if;
    end process;
end Behavioral;
