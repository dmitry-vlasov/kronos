library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Behavioral model of DistrRam for simulation
-- Simple distributed RAM (single-bit wide)

entity DistrRam is
    port (
        D    : in std_logic;
        WE   : in std_logic;
        WCLK : in std_logic;
        A    : in std_logic_vector(3 downto 0);
        DPRA : in std_logic_vector(3 downto 0);
        DPO  : out std_logic
    );
end DistrRam;

architecture Behavioral of DistrRam is
    type ram_type is array (0 to 15) of std_logic;
    signal ram : ram_type := (others => '0');
begin
    process (WCLK)
    begin
        if rising_edge(WCLK) then
            if WE = '1' then
                ram(conv_integer(unsigned(A))) <= D;
            end if;
        end if;
    end process;

    -- Dual port output (asynchronous read)
    DPO <= ram(conv_integer(unsigned(DPRA)));
end Behavioral;
