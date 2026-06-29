library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_arith.all;

-- Gowin Distributed RAM wrapper for Tang Nano 9K
-- Replaces Xilinx RAM16X1D primitive
-- Uses behavioral implementation (Gowin will infer distributed RAM)

entity DistrRam is
    port (
        D    : in std_logic;
        WE   : in std_logic;
        WCLK : in std_logic;
        A    : in std_logic_vector(3 downto 0);
        DPRA : in std_logic_vector(3 downto 0);
        DPO  : out std_logic);
end DistrRam;

architecture Behaviour of DistrRam is
    type ram_type is array (0 to 15) of std_logic;
    signal ram : ram_type := (others => '0');

    attribute syn_ramstyle : string;
    attribute syn_ramstyle of ram : signal is "distributed";

begin
    -- Write port (synchronous)
    process (WCLK)
    begin
        if rising_edge(WCLK) then
            if WE = '1' then
                ram(conv_integer(unsigned(A))) <= D;
            end if;
        end if;
    end process;

    -- Read port (asynchronous for distributed RAM)
    DPO <= ram(conv_integer(unsigned(DPRA)));

end architecture Behaviour;
