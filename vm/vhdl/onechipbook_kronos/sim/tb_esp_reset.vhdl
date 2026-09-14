library ieee;
use ieee.std_logic_1164.all;

-- esp_reset: the software ESP-01S reset, checked for the four things that
-- matter on the wire: released (high through the module's pull-up) at rest
-- and through the FPGA's own reset, LOW within a clock of the register
-- write, low for exactly HOLD_CLKS clocks, and released again -- with `busy`
-- tracking the pulse so the OS can watch it end. A second write during the
-- pulse must extend it, not cut it short.
--
--   ghdl -a $STD ../src/esp_reset.vhdl tb_esp_reset.vhdl
--   ghdl -e $STD tb_esp_reset && ghdl -r $STD tb_esp_reset

entity tb_esp_reset is
end tb_esp_reset;

architecture sim of tb_esp_reset is
    constant HOLD : integer := 200;
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal fire  : std_logic := '0';
    signal busy  : std_logic;
    signal line  : std_logic;                    -- the RST wire, with its pull-up
    signal done  : boolean := false;
begin
    clk  <= not clk after 10 ns when not done else '0';
    line <= 'H';                                 -- the module's own pull-up

    dut : entity work.esp_reset
        generic map (HOLD_CLKS => HOLD)
        port map (clk => clk, reset => reset, fire => fire, busy => busy, rst_n => line);

    stim : process
        procedure step is begin wait until rising_edge(clk); end procedure;
        variable n : integer;
    begin
        -- ---- 1. during and after the FPGA reset the wire must be RELEASED
        for i in 1 to 5 loop step; end loop;
        assert to_X01(line) = '1' and busy = '0'
            report "FAIL: RST driven during the FPGA's own reset -- configuring "
                 & "the FPGA would reboot a connected module" severity failure;
        reset <= '0';
        for i in 1 to 5 loop step; end loop;
        assert to_X01(line) = '1' and busy = '0'
            report "FAIL: RST not released at rest" severity failure;
        report "OK: released at rest";

        -- ---- 2. one write -> low within a clock, busy set
        fire <= '1'; step; fire <= '0'; step;
        assert line = '0' and busy = '1'
            report "FAIL: RST did not go low after the write" severity failure;

        -- ---- 3. low for HOLD clocks, then released
        n := 0;
        while line = '0' loop
            step; n := n + 1;
            assert n < HOLD + 10 report "FAIL: RST stuck low" severity failure;
        end loop;
        report "pulse lasted " & integer'image(n) & " clocks (HOLD=" & integer'image(HOLD) & ")";
        assert n >= HOLD and n <= HOLD + 2
            report "FAIL: pulse length is not HOLD_CLKS" severity failure;
        step;
        assert to_X01(line) = '1' and busy = '0'
            report "FAIL: busy did not clear with the release" severity failure;
        report "OK: one write = one " & integer'image(n) & "-clock low pulse";

        -- ---- 4. a second write mid-pulse EXTENDS the pulse
        fire <= '1'; step; fire <= '0';
        for i in 1 to HOLD / 2 loop step; end loop;
        assert line = '0' report "FAIL: pulse ended early" severity failure;
        fire <= '1'; step; fire <= '0';         -- restart half way through
        n := 0;
        while line = '0' loop
            step; n := n + 1;
            assert n < HOLD + 10 report "FAIL: RST stuck low after restart" severity failure;
        end loop;
        assert n >= HOLD
            report "FAIL: a write during the pulse shortened it" severity failure;
        report "OK: a second write extended the pulse (" & integer'image(n) & " clocks after it)";

        report "*** PASS: esp_reset -- released at rest, one write = one 20 ms-class "
             & "open-drain low pulse, busy tracks it, restart extends ***";
        done <= true;
        wait;
    end process;
end sim;
