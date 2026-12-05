library ieee;
use ieee.std_logic_1164.all;

-- esp_reset: the software ESP-01S reset, checked for what matters on the wire:
-- every line released (high through the module's pull-up) at rest and through
-- the FPGA's own reset; a write pulls ONLY the masked lines low within a
-- clock, for exactly HOLD_CLKS clocks, then releases them, `busy` tracking
-- the pulse; a second write mid-pulse extends it; a HOLD write stays low past
-- HOLD_CLKS until a write with an empty mask releases it.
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
    signal mask  : std_logic_vector(4 downto 0) := (others => '0');
    signal hld   : std_logic := '0';
    signal busy  : std_logic;
    signal mask_q : std_logic_vector(4 downto 0);
    signal line  : std_logic_vector(4 downto 0);   -- the five wires, pulled up
    signal done  : boolean := false;
begin
    clk  <= not clk after 10 ns when not done else '0';
    line <= (others => 'H');                       -- the module's own pull-up

    dut : entity work.esp_reset
        generic map (HOLD_CLKS => HOLD, NPINS => 5)
        port map (clk => clk, reset => reset, fire => fire, mask_in => mask,
                  hold_in => hld, busy => busy, mask_q => mask_q, rst_n => line);

    stim : process
        procedure step is begin wait until rising_edge(clk); end procedure;
        procedure wr(m : std_logic_vector(4 downto 0); h : std_logic) is
        begin
            mask <= m; hld <= h; fire <= '1'; step; fire <= '0'; step;
        end procedure;
        impure function released return boolean is
        begin
            return to_X01(line) = "11111";
        end function;
        variable n : integer;
    begin
        -- ---- 1. during and after the FPGA reset every wire must be RELEASED
        for i in 1 to 5 loop step; end loop;
        assert released and busy = '0'
            report "FAIL: a line driven during the FPGA's own reset -- configuring "
                 & "the FPGA would reboot a connected module" severity failure;
        reset <= '0';
        for i in 1 to 5 loop step; end loop;
        assert released and busy = '0' report "FAIL: not released at rest" severity failure;
        report "OK: all five released at rest";

        -- ---- 2. one write, mask = bit 0 -> only line 0 low, busy set
        wr("00001", '0');
        assert line(0) = '0' and to_X01(line(4 downto 1)) = "1111" and busy = '1'
               and mask_q = "00001"
            report "FAIL: mask 00001 did not drive exactly line 0" severity failure;

        -- ---- 3. low for HOLD clocks, then released
        n := 0;
        while line(0) = '0' loop
            step; n := n + 1;
            assert n < HOLD + 10 report "FAIL: RST stuck low" severity failure;
        end loop;
        report "pulse lasted " & integer'image(n) & " clocks (HOLD=" & integer'image(HOLD) & ")";
        assert n >= HOLD and n <= HOLD + 2 report "FAIL: pulse length is not HOLD_CLKS" severity failure;
        step;
        assert released and busy = '0' report "FAIL: busy did not clear with the release" severity failure;
        report "OK: one write = one " & integer'image(n) & "-clock low pulse on the masked line";

        -- ---- 4. a second write mid-pulse EXTENDS the pulse
        wr("00001", '0');
        for i in 1 to HOLD / 2 loop step; end loop;
        assert line(0) = '0' report "FAIL: pulse ended early" severity failure;
        wr("00001", '0');
        n := 0;
        while line(0) = '0' loop
            step; n := n + 1;
            assert n < HOLD + 10 report "FAIL: stuck low after restart" severity failure;
        end loop;
        assert n >= HOLD - 2 report "FAIL: a write during the pulse shortened it" severity failure;
        report "OK: a second write extended the pulse";

        -- ---- 5. a mask of several lines drives exactly those
        wr("10110", '0');
        assert to_X01(line) = "01001" and mask_q = "10110"
            report "FAIL: mask 10110 drove the wrong lines" severity failure;
        wait until busy = '0' for 10 us;
        assert released report "FAIL: multi-line pulse did not release" severity failure;
        report "OK: mask 10110 drove lines 4, 2, 1 only";

        -- ---- 6. HOLD stays low past HOLD_CLKS until an empty-mask write
        wr("11111", '1');
        for i in 1 to HOLD * 3 loop step; end loop;
        assert to_X01(line) = "00000" and busy = '1'
            report "FAIL: hold released by itself" severity failure;
        wr("00000", '0');
        assert released and busy = '0'
            report "FAIL: an empty-mask write did not release the hold" severity failure;
        report "OK: hold lasts until released";

        report "*** PASS: esp_reset -- released at rest, masked 20 ms-class open-drain "
             & "pulses, restart extends, hold until release ***";
        done <= true;
        wait;
    end process;
end sim;
