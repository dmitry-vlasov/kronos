library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- probe_uart_tx -- one byte at a time, 8N1. stb while busy = '0' loads a byte;
-- busy stays high until the stop bit has been sent. Shared by both probes.
entity probe_uart_tx is
    generic (
        CLK_HZ : positive := 21477270;
        BAUD   : positive := 57600);
    port (
        clk  : in  std_logic;
        data : in  std_logic_vector(7 downto 0);
        stb  : in  std_logic;
        busy : out std_logic;
        txd  : out std_logic);
end probe_uart_tx;

architecture rtl of probe_uart_tx is
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc   : integer range 0 to DIV - 1 := 0;
    signal bitc   : integer range 0 to 9 := 0;
    signal sh     : std_logic_vector(9 downto 0) := (others => '1');
    signal active : std_logic := '0';
begin
    txd  <= sh(0);
    busy <= active;
    process (clk)
    begin
        if rising_edge(clk) then
            if active = '1' then
                if divc = DIV - 1 then
                    divc <= 0;
                    sh <= '1' & sh(9 downto 1);
                    if bitc = 9 then active <= '0'; else bitc <= bitc + 1; end if;
                else
                    divc <= divc + 1;
                end if;
            elsif stb = '1' then
                sh <= '1' & data & '0';
                bitc <= 0; divc <= 0; active <= '1';
            end if;
        end if;
    end process;
end rtl;
