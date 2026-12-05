-- kbus_bench_report -- the exerciser's counters as one line of text on a UART,
-- about once a second, so a bench link can be watched from a terminal and the
-- lines diffed between runs (the perf_report idea). 8N1, hex:
--
--     K1 T01A4 F0000 R019F B0000 M0000 D0000 E00000000 X0
--
--   K node   T sent and acknowledged   F gave up after the hardware's retries
--   R received good   B announced but not good   M CRC good, CONTENTS WRONG
--   D duplicates (a lost acknowledge)   E the node's ERRCNT register   X MISUSE
-- A healthy link shows T and R climbing and everything else at zero.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_bench_report is
    generic (
        NODE_ID : natural range 0 to 14 := 0;
        CLK_HZ  : positive := 27000000;
        BAUD    : positive := 115200;
        PERIOD  : positive := 27000000);                 -- clocks between lines
    port (
        clk : in std_logic;
        rst : in std_logic;
        tx_ok, tx_fail, rx_ok, rx_bad, rx_mis, rx_dup : in std_logic_vector(15 downto 0);
        errcnt : in std_logic_vector(31 downto 0);
        misuse : in std_logic;
        txd : out std_logic);
end kbus_bench_report;

architecture rtl of kbus_bench_report is
    constant TEMPLATE : string := "K# T#### F#### R#### B#### M#### D#### E######## X#" & CR & LF;
    constant DIV : positive := CLK_HZ / BAUD;
    signal snap : std_logic_vector(135 downto 0) := (others => '0');
    signal pos  : integer range 1 to TEMPLATE'length + 1 := TEMPLATE'length + 1;
    signal tick : integer range 0 to PERIOD - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');
    signal sending : std_logic := '0';

    function hexchar(n : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable v : integer := to_integer(unsigned(n));
    begin
        if v < 10 then
            return std_logic_vector(to_unsigned(48 + v, 8));
        else
            return std_logic_vector(to_unsigned(55 + v, 8));
        end if;
    end function;
begin
    txd <= sh(0);

    process (clk)
        variable ch : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                pos <= TEMPLATE'length + 1; tick <= 0; sending <= '0'; sh <= (others => '1');
            else
                if tick = PERIOD - 1 then
                    tick <= 0;
                    if pos = TEMPLATE'length + 1 then   -- one consistent snapshot per line
                        snap <= std_logic_vector(to_unsigned(NODE_ID, 4)) & tx_ok & tx_fail & rx_ok
                                & rx_bad & rx_mis & rx_dup & errcnt & "000" & misuse;
                        pos <= 1;
                    end if;
                else
                    tick <= tick + 1;
                end if;

                if sending = '1' then
                    if divc = DIV - 1 then
                        divc <= 0;
                        sh <= '1' & sh(9 downto 1);
                        if bitc = 9 then
                            sending <= '0';
                        else
                            bitc <= bitc + 1;
                        end if;
                    else
                        divc <= divc + 1;
                    end if;
                elsif pos /= TEMPLATE'length + 1 then
                    if TEMPLATE(pos) = '#' then
                        ch := hexchar(snap(135 downto 132));
                        snap <= snap(131 downto 0) & "0000";
                    else
                        ch := std_logic_vector(to_unsigned(character'pos(TEMPLATE(pos)), 8));
                    end if;
                    sh <= '1' & ch & '0';               -- stop, data (LSB first out), start
                    bitc <= 0; divc <= 0; sending <= '1';
                    pos <= pos + 1;
                end if;
            end if;
        end if;
    end process;
end rtl;
