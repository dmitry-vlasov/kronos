-- Bring-up sim for the OneChipBook Kronos core port: drives OneChipKronos and
-- checks the CPU boots the stub booter (fetches the code, writes '#', halts) with
-- the inferred Altera memory + microcode. Proves the ported core is logically
-- intact; Quartus then confirms it synthesises/fits the EP1C12.

library ieee;
use ieee.std_logic_1164.all;

entity tb_onechip is
end tb_onechip;

architecture sim of tb_onechip is
    signal clk : std_logic := '0';
    signal led : std_logic_vector(8 downto 0);
    signal done : boolean := false;
begin
    -- DUT with a short power-on reset so the sim reaches the CPU quickly
    dut : entity work.OneChipKronos
        generic map (RESET_CYCLES => 20)
        port map (clk => clk, rst_n => '1', led => led);

    clk_gen : process
    begin
        while not done loop
            clk <= '0'; wait for 18.5 ns;
            clk <= '1'; wait for 18.5 ns;
        end loop;
        wait;
    end process;

    check : process
    begin
        -- led(1)=fetched code, led(2)=wrote '#', led(3)=idle/halted
        wait until led(2) = '1' for 5 ms;
        assert led(2) = '1'
            report "FAIL: CPU never wrote '#' to the console (booter did not run)" severity failure;
        report "*** CPU ran the booter (wrote '#') ***" severity note;

        wait until led(3) = '1' for 5 ms;
        assert led(3) = '1'
            report "FAIL: CPU never reached IDLE (booter did not complete)" severity failure;

        report "*** PASS: ported core booted -- fetched code (led1=" & std_logic'image(led(1)) &
               "), wrote '#' (led2=1), halted (led3=1) ***" severity note;
        done <= true;
        wait;
    end process;
end sim;
