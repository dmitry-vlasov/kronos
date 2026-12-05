-- tb_kbus_exer -- the bench link before there is a bench: two kbus_bench_top
-- (exactly what goes into the boards: node + exerciser + serial report, real
-- tri-state pins) and one CPU-driven node on the same wires.
--   node 0  bench top, MASTER, BCLK = clk / 4 (the slow-clock option)
--   node 1  bench top, card, its own 27 MHz clock, RAM latency 2
--   node 2  a CPU with the driver (kbus_regnode_sim), 20 MHz
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_tb_pkg.all;

entity tb_kbus_exer is
end tb_kbus_exer;

architecture sim of tb_kbus_exer is
    signal clk0, clk1 : std_logic := '0';
    signal rst : std_logic := '1';
    signal run : std_logic := '0';
    signal halt : std_logic := '0';
    signal finished : boolean := false;
    signal bclk : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal frame_w, vld_w, rdy_w : std_logic;
    signal req_n, gnt_n : std_logic_vector(2 downto 1);
    signal uart0 : std_logic;
    type cnt_arr is array (0 to 1) of std_logic_vector(15 downto 0);
    signal tx_ok, tx_fail, rx_ok, rx_bad, rx_mis, rx_dup : cnt_arr;
    signal misuse, own, rdyoe : std_logic_vector(0 to 2);
    -- the CPU node
    signal c_go : std_logic := '0';
    signal c_op, c_dst, c_chan, c_len, c_seq, c_max : integer := 0;
    signal c_done_cnt, c_result, c_attempts, c_hwatt : integer;
    signal n_rx_ok, n_rx_bad, n_rx_dup, n_word_bad, n_knocks, last_src, last_len, n_x, n_tviol : integer;
    signal mon_err : integer := 0;
    signal line_ok : integer := 0;
    signal areq : std_logic_vector(NODES - 1 downto 0) := (others => '1');
begin
    clk0 <= not clk0 after 19400 ps when not finished else '0';       -- 25.77 MHz
    clk1 <= not clk1 after 18520 ps when not finished else '0';       -- 27 MHz

    bd <= (others => 'H'); frame_w <= 'H'; vld_w <= 'H'; rdy_w <= 'H';
    req_n <= (others => 'H'); gnt_n <= (others => 'H');

    n0 : entity work.kbus_bench_top
        generic map (NODE_ID => 0, MASTER => true, BCLK_DIV => 2, CLK_HZ => 25770000,
                     BAUD => 2577000, GAP => 700, DST_MASK => x"0006", REPORT_PERIOD => 40000)
        port map (clk => clk0, rst => rst, run => run, uart_tx => uart0, led => open,
                  bclk => bclk, bd => bd, frame_n => frame_w, vld_n => vld_w, rdy_n => rdy_w,
                  req_n => req_n, gnt_n => gnt_n,
                  o_tx_ok => tx_ok(0), o_tx_fail => tx_fail(0), o_rx_ok => rx_ok(0),
                  o_rx_bad => rx_bad(0), o_rx_mis => rx_mis(0), o_rx_dup => rx_dup(0),
                  o_misuse => misuse(0), o_own => own(0), o_rdy_oe => rdyoe(0));

    n1 : entity work.kbus_bench_top
        generic map (NODE_ID => 1, MASTER => false, CLK_HZ => 27000000, BAUD => 2700000,
                     GAP => 900, DST_MASK => x"0005", RD_LAT => 2, REPORT_PERIOD => 40000)
        port map (clk => clk1, rst => rst, run => run, uart_tx => open, led => open,
                  bclk => bclk, bd => bd, frame_n => frame_w, vld_n => vld_w, rdy_n => rdy_w,
                  req_n => req_n, gnt_n => gnt_n,
                  o_tx_ok => tx_ok(1), o_tx_fail => tx_fail(1), o_rx_ok => rx_ok(1),
                  o_rx_bad => rx_bad(1), o_rx_mis => rx_mis(1), o_rx_dup => rx_dup(1),
                  o_misuse => misuse(1), o_own => own(1), o_rdy_oe => rdyoe(1));

    n2 : entity work.kbus_regnode_sim
        generic map (ID => 2, MASTER => false, RD_LAT => 1, CPU_PERIOD => 50 ns)
        port map (clk2x => '0', bclk_w => bclk, bclk_gen => open, rst => rst, halt => halt,
                  bd => bd, frame_w => frame_w, vld_w => vld_w, rdy_w => rdy_w,
                  req_w => req_n(2), gnt_w => gnt_n(2), areq_n => areq, agnt_n => open,
                  corrupt_bd => x"00", rd_gap => 0, wr_gap => 0, use_irq => '1',
                  c_go => c_go, c_op => c_op, c_dst => c_dst, c_chan => c_chan, c_len => c_len,
                  c_seq => c_seq, c_max => c_max,
                  c_done_cnt => c_done_cnt, c_result => c_result, c_attempts => c_attempts,
                  c_hwatt => c_hwatt,
                  n_rx_ok => n_rx_ok, n_rx_bad => n_rx_bad, n_rx_dup => n_rx_dup,
                  n_word_bad => n_word_bad, n_knocks => n_knocks,
                  last_src => last_src, last_len => last_len, id_reg => open,
                  n_x => n_x, n_tviol => n_tviol, o_own => own(2), o_rdy_oe => rdyoe(2));

    monitor : process (own, rdyoe)
        variable a, b : integer;
    begin
        a := 0; b := 0;
        for i in 0 to 2 loop
            if own(i) = '1'   then a := a + 1; end if;
            if rdyoe(i) = '1' then b := b + 1; end if;
        end loop;
        if a > 1 or b > 1 then
            mon_err <= mon_err + 1;
            report "MONITOR: two nodes drive the same wires" severity error;
        end if;
    end process;

    -- read the master's report line off its UART (10 clk0 cycles per bit)
    uart_rx : process
        variable ch : integer;
        variable n  : integer := 0;
        variable ok : boolean := true;
        constant BIT_T : time := 388 ns;
    begin
        wait until falling_edge(uart0);
        wait for BIT_T / 2;
        ch := 0;
        for i in 0 to 7 loop
            wait for BIT_T;
            if uart0 = '1' then ch := ch + 2 ** i; end if;
        end loop;
        wait for BIT_T;
        n := n + 1;
        if n = 1 and ch /= character'pos('K') then ok := false; end if;
        if n = 2 and ch /= character'pos('0') then ok := false; end if;
        if n = 4 and ch /= character'pos('T') then ok := false; end if;
        if ch = 10 then                                 -- LF ends the line
            if ok and n = 53 then line_ok <= line_ok + 1; end if;
            n := 0; ok := true;
        end if;
    end process;

    main : process
        variable seq : integer := 0;
        variable pend : integer;
        procedure check(c : boolean; msg : string) is
        begin
            assert c report "*** FAIL: " & msg severity failure;
        end procedure;
        procedure cmd(op, dst, chan, len : integer) is
        begin
            seq := (seq + 1) mod 16;
            pend := c_done_cnt;
            c_op <= op; c_dst <= dst; c_chan <= chan; c_len <= len; c_seq <= seq; c_max <= 30;
            c_go <= not c_go;
            wait until c_done_cnt /= pend for 40 ms;
            check(c_done_cnt /= pend, "the CPU node's command never completed");
            check(c_result = R_OK, "the CPU node's send failed: " & integer'image(c_result));
        end procedure;
        function u(v : std_logic_vector) return integer is
        begin
            return to_integer(unsigned(v));
        end function;
        variable m1 : integer;
    begin
        rst <= '1'; wait for 2 ms; rst <= '0'; wait for 1 ms;
        report "-- E1 two exercisers and a CPU node, everybody sending to everybody" severity note;
        run <= '1';
        for i in 1 to 12 loop
            cmd(0, i mod 2, 20 + i, 3 * i);             -- the CPU node sends to 0 and to 1 in turn
            wait for 300 us;
        end loop;
        wait for 3 ms;
        for i in 0 to 1 loop
            check(u(tx_ok(i)) > 15, "exerciser " & integer'image(i) & " sent too little: " & integer'image(u(tx_ok(i))));
            check(u(rx_ok(i)) > 15, "exerciser " & integer'image(i) & " received too little: " & integer'image(u(rx_ok(i))));
            check(u(rx_mis(i)) = 0 and u(rx_bad(i)) = 0 and misuse(i) = '0',
                  "exerciser " & integer'image(i) & " saw an error on a clean bus");
        end loop;
        check(n_rx_ok > 15 and n_word_bad = 0 and n_rx_bad = 0, "the CPU node: received "
              & integer'image(n_rx_ok) & ", wrong " & integer'image(n_word_bad));

        report "-- E2 a packet with a wrong word but a right CRC: the exerciser's checker must notice" severity note;
        m1 := u(rx_mis(1));
        cmd(8, 1, 40, 9);
        wait for 1 ms;
        check(u(rx_mis(1)) = m1 + 1, "exerciser 1 did not notice the falsified word");
        check(u(rx_mis(0)) = 0, "exerciser 0 should not have seen it");

        report "-- E3 the report line on the UART" severity note;
        check(line_ok >= 2, "no well-formed report line from node 0 (" & integer'image(line_ok) & ")");

        check(mon_err = 0, "two drivers on one wire");
        check(n_x = 0, "an undefined level was sampled at the CPU node");
        report "exercisers: sent " & integer'image(u(tx_ok(0))) & "/" & integer'image(u(tx_ok(1)))
               & ", received " & integer'image(u(rx_ok(0))) & "/" & integer'image(u(rx_ok(1)))
               & ", given up " & integer'image(u(tx_fail(0))) & "/" & integer'image(u(tx_fail(1)))
               & ", duplicates " & integer'image(u(rx_dup(0))) & "/" & integer'image(u(rx_dup(1)))
               & "; CPU node received " & integer'image(n_rx_ok) severity note;
        report "*** PASS (exerciser bench)" severity note;
        finished <= true; halt <= '1';
        wait;
    end process;
end sim;
