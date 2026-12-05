-- tb_kbus_alive -- a card must drive nothing while there is no BCLK. One card
-- (kbus_bench_top, sending) on pulled-up wires and no master: for 3 ms every
-- line must read 'H' (pull-up only). Then the testbench starts a BCLK: the card
-- must come alive and request the bus (REQ1# driven low). Then the clock stops:
-- within 20 us every line must be released again.
library ieee;
use ieee.std_logic_1164.all;

entity tb_kbus_alive is
end tb_kbus_alive;

architecture sim of tb_kbus_alive is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal finished, run_bclk : boolean := false;
    signal bclk : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal fr, vl, rd : std_logic;
    signal rq, gn : std_logic_vector(2 downto 1);
    signal driven_while_dead : integer := 0;               -- events (watch)
    signal held_while_dead   : integer := 0;               -- levels (main)
    signal checking : boolean := false;
begin
    clk <= not clk after 18518 ps when not finished else '0';
    bd <= (others => 'H'); fr <= 'H'; vl <= 'H'; rd <= 'H'; rq <= (others => 'H'); gn <= (others => 'H');
    bclk <= 'H';
    tbclk : process                                   -- the "master's" BCLK, when it runs
    begin
        bclk <= 'Z';
        wait until run_bclk;
        while run_bclk loop
            bclk <= '1'; wait for 40 ns; bclk <= '0'; wait for 40 ns;
        end loop;
        bclk <= 'Z';
        wait;
    end process;

    card : entity work.kbus_bench_top
        generic map (NODE_ID => 1, MASTER => false, CLK_HZ => 27000000, GAP => 200,
                     DST_MASK => x"0001", REPORT_PERIOD => 27000000)
        port map (clk => clk, rst => rst, run => '1', uart_tx => open, led => open,
                  bclk => bclk, bd => bd, frame_n => fr, vld_n => vl, rdy_n => rd,
                  req_n => rq, gnt_n => gn,
                  o_tx_ok => open, o_tx_fail => open, o_rx_ok => open, o_rx_bad => open,
                  o_rx_mis => open, o_rx_dup => open, o_misuse => open, o_own => open, o_rdy_oe => open);

    watch : process (bd, fr, vl, rd, rq)
    begin
        if checking and (bd /= "HHHHHHHH" or fr /= 'H' or vl /= 'H' or rd /= 'H' or rq /= "HH") then
            driven_while_dead <= driven_while_dead + 1;
        end if;
    end process;

    main : process
    begin
        wait for 20 us; rst <= '0';
        checking <= true;
        for k in 1 to 300 loop                    -- the LEVELS, every 10 us: a line driven
            wait for 10 us;                       -- steadily from power-up is no event
            if bd /= "HHHHHHHH" or fr /= 'H' or vl /= 'H' or rd /= 'H' or rq /= "HH" then
                held_while_dead <= held_while_dead + 1;
            end if;
        end loop;
        checking <= false;
        assert driven_while_dead = 0 and held_while_dead = 0
            report "*** FAIL: the card drove a line with no BCLK" severity failure;
        report "-- no BCLK for 3 ms: nothing driven" severity note;
        run_bclk <= true;
        wait for 200 us;
        assert rq(1) = '0' report "*** FAIL: with BCLK running the card did not request the bus" severity failure;
        report "-- BCLK running: the card is alive and requests the bus" severity note;
        run_bclk <= false;
        wait for 20 us;
        assert bd = "HHHHHHHH" and fr = 'H' and vl = 'H' and rd = 'H' and rq = "HH"
            report "*** FAIL: 20 us after BCLK stopped the card still drives" severity failure;
        report "-- BCLK stopped: released within 20 us" severity note;
        report "*** PASS (alive gate)" severity note;
        finished <= true; wait;
    end process;
end sim;
