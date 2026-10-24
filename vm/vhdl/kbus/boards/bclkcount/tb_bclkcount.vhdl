-- tb_bclkcount -- a clean 1.0739 MHz BCLK must read CLEAN with equal counts; the
-- same BCLK with a 6 ns glitch after every rising edge must read DOUBLE.
library ieee;
use ieee.std_logic_1164.all;

entity tb_bclkcount is
    generic (GLITCH : boolean := false);
end tb_bclkcount;

architecture sim of tb_bclkcount is
    signal clk, bclk, tx : std_logic := '0';
    signal finished : boolean := false;
    signal line : string(1 to 44) := (others => ' ');
    signal n : integer := 0;
begin
    clk <= not clk after 18518 ps when not finished else '0';
    process
    begin
        while not finished loop
            bclk <= '1';
            if GLITCH then
                wait for 4 ns; bclk <= '0'; wait for 6 ns; bclk <= '1'; wait for 455.6 ns;
            else
                wait for 465.6 ns;
            end if;
            bclk <= '0'; wait for 465.6 ns;
        end loop;
        wait;
    end process;
    dut : entity work.bclkcount_20k
        generic map (WIN => 2700000)                                -- 1/10 second windows
        port map (clk => clk, bclk => bclk, uart_tx => tx);
    rx : process
        constant B : time := 1 sec / 115200;
        variable v : integer;
        variable buf : string(1 to 44);
        variable k : integer := 0;
    begin
        wait until falling_edge(tx);
        wait for B / 2;
        v := 0;
        for i in 0 to 7 loop
            wait for B;
            if tx = '1' then v := v + 2 ** i; end if;
        end loop;
        wait for B / 2;
        if v = 10 then line <= buf; n <= n + 1; k := 0;
        elsif v /= 13 and k < 44 then k := k + 1; buf(k) := character'val(v); end if;
    end process;
    main : process
    begin
        wait for 520 ms;
        report "line: " & line severity note;
        if GLITCH then
            assert line(35 to 40) = "DOUBLE" report "*** FAIL: glitches not detected" severity failure;
        else
            assert line(35 to 39) = "CLEAN" report "*** FAIL: a clean clock not judged clean" severity failure;
        end if;
        report "*** PASS" severity note;
        finished <= true; wait;
    end process;
end sim;
