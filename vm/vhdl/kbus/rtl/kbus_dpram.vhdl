-- kbus_dpram -- a packet buffer: simple dual-port RAM, one clock per port, written
-- so that Quartus infers M4Ks and Gowin infers BSRAM. RD_LAT = 2 adds the output
-- register that Gowin's block RAM has in its pipelined mode.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_dpram is
    generic (
        AW     : positive := 8;
        RD_LAT : natural range 1 to 2 := 1);
    port (
        wclk  : in  std_logic;
        we    : in  std_logic;
        waddr : in  unsigned(AW - 1 downto 0);
        wdata : in  std_logic_vector(31 downto 0);
        rclk  : in  std_logic;
        raddr : in  unsigned(AW - 1 downto 0);
        rdata : out std_logic_vector(31 downto 0));
end kbus_dpram;

architecture rtl of kbus_dpram is
    constant DEPTH : positive := 2 ** AW;
    type mem_t is array (0 to DEPTH - 1) of std_logic_vector(31 downto 0);
    signal mem : mem_t;
    signal q1, q2 : std_logic_vector(31 downto 0) := (others => '0');
begin
    process (wclk)
    begin
        if rising_edge(wclk) then
            if we = '1' then
                mem(to_integer(waddr)) <= wdata;
            end if;
        end if;
    end process;

    process (rclk)
    begin
        if rising_edge(rclk) then
            q1 <= mem(to_integer(raddr));
            q2 <= q1;
        end if;
    end process;

    rdata <= q1 when RD_LAT = 1 else q2;
end rtl;
