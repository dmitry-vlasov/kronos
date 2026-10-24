-- kbus_sync -- carries a few slow control bits into another clock domain through
-- two flip-flops each; a plain wire when both sides share a clock (ASYNC = false).
-- Only single bits that change rarely (toggles, levels) may go through here.
library ieee;
use ieee.std_logic_1164.all;

entity kbus_sync is
    generic (
        W     : positive := 1;
        ASYNC : boolean  := true);
    port (
        clk : in  std_logic;
        d   : in  std_logic_vector(W - 1 downto 0);
        q   : out std_logic_vector(W - 1 downto 0));
end kbus_sync;

architecture rtl of kbus_sync is
    signal s1, s2 : std_logic_vector(W - 1 downto 0) := (others => '0');
begin
    process (clk)
    begin
        if rising_edge(clk) then
            s1 <= d;
            s2 <= s1;
        end if;
    end process;
    q <= s2 when ASYNC else d;
end rtl;
