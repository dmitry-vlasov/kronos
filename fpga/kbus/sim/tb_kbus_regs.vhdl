-- tb_kbus_regs -- the bus as three CPUs see it: a self-checking testbench of the
-- register layer (kbus_regs / kbus_node) on top of the engine.
--
--   node 0  the host: CPU clock = twice BCLK, makes BCLK, holds the arbiter.
--           HOSTBUF 0 = no packet buffers (today's FPGA), 1 = receive buffer only,
--           2 = both buffers
--   node 1  a card: own 30.9 MHz CPU clock, both buffers, RAM latency 1
--   node 2  a card: own 20 MHz CPU clock, both buffers, RAM latency 2 (Gowin pipelined)
-- Every CPU runs the same driver (kbus_cpu_sim). Prints "*** PASS" or stops at the
-- first failed check.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_tb_pkg.all;

entity tb_kbus_regs is
    generic (
        SKEW_SET : integer := 0;
        HOSTBUF  : integer := 0;
        SOAK     : integer := 30);
end tb_kbus_regs;

architecture sim of tb_kbus_regs is
    constant TCLK : time := 77600 ps;

    type cfg_time is array (0 to 2, 0 to NODES - 1) of time;
    constant T_DOUT : cfg_time := ((0 ns, 0 ns, 0 ns), (8 ns, 3 ns, 5 ns), (20 ns, 10 ns, 15 ns));
    constant T_DIN  : cfg_time := ((0 ns, 0 ns, 0 ns), (2 ns, 4 ns, 6 ns), (5 ns, 8 ns, 12 ns));
    constant T_SKEW : cfg_time := ((0 ns, 0 ns, 0 ns), (0 ns, 7 ns, 12 ns), (0 ns, 12 ns, 10 ns));
    constant CPU_T  : time_arr := (38800 ps, 32400 ps, 50 ns);
    constant LAT    : int_arr  := (1, 1, 2);

    function pick(c : boolean; a, b : integer) return integer is
    begin
        if c then return a; else return b; end if;
    end function;
    constant H_TX : integer := pick(HOSTBUF = 2, 8, 0);
    constant H_RX : integer := pick(HOSTBUF >= 1, 8, 0);

    signal clk2x : std_logic := '0';
    signal rst   : std_logic := '1';
    signal bclk_gen : sl_arr;
    signal bclk_w : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal frame_w, vld_w, rdy_w : std_logic;
    signal req_w, gnt_w : sl_arr;
    signal areq, agnt : std_logic_vector(NODES - 1 downto 0);
    type slv_arr is array (0 to NODES - 1) of std_logic_vector(NODES - 1 downto 0);
    signal agnt_n : slv_arr;

    signal corrupt_bd : byte_arr := (others => (others => '0'));
    signal rd_gap, wr_gap : int_arr := (others => 0);
    signal use_irq : sl_arr := (others => '1');
    signal hold    : sl_arr := (others => '0');
    signal c_go : sl_arr := (others => '0');
    signal c_op, c_dst, c_chan, c_len, c_seq, c_max : int_arr := (others => 0);
    signal c_done_cnt, c_result, c_attempts, c_hwatt : int_arr;
    signal n_rx_ok, n_rx_bad, n_rx_dup, n_word_bad, n_knocks, last_src, last_len : int_arr;
    signal n_x, n_tviol : int_arr;
    type id_arr is array (0 to NODES - 1) of std_logic_vector(31 downto 0);
    signal id_reg : id_arr;
    signal o_own, o_rdy_oe : sl_arr;

    signal mon_err, n_frames : integer := 0;
    signal frame_x : std_logic;
    signal finished : boolean := false;
    signal halt : std_logic := '0';
    signal wedge : std_logic := '0';
begin
    clk2x <= not clk2x after TCLK / 4 when not finished else '0';
    bclk_w <= transport bclk_gen(0) after T_DOUT(SKEW_SET, 0);

    bd <= (others => 'H'); frame_w <= 'H'; vld_w <= 'H'; rdy_w <= 'H';
    frame_w <= '0' when wedge = '1' else 'Z';          -- a broken node holding FRAME# down

    gen_nodes : for i in 0 to NODES - 1 generate
        node : entity work.kbus_regnode_sim
            generic map (ID => i, MASTER => (i = 0),
                         TX_BUF_AW => pick(i = 0, H_TX, 8), RX_BUF_AW => pick(i = 0, H_RX, 8),
                         RD_LAT => LAT(i), CPU_PERIOD => CPU_T(i),
                         D_OUT => T_DOUT(SKEW_SET, i), D_IN => T_DIN(SKEW_SET, i),
                         CLK_SKEW => T_SKEW(SKEW_SET, i))
            port map (
                clk2x => clk2x, bclk_w => bclk_w, bclk_gen => bclk_gen(i), rst => rst, halt => halt,
                bd => bd, frame_w => frame_w, vld_w => vld_w, rdy_w => rdy_w,
                req_w => req_w(i), gnt_w => gnt_w(i), areq_n => areq, agnt_n => agnt_n(i),
                corrupt_bd => corrupt_bd(i),
                rd_gap => rd_gap(i), wr_gap => wr_gap(i), use_irq => use_irq(i), hold => hold(i),
                c_go => c_go(i), c_op => c_op(i), c_dst => c_dst(i), c_chan => c_chan(i),
                c_len => c_len(i), c_seq => c_seq(i), c_max => c_max(i),
                c_done_cnt => c_done_cnt(i), c_result => c_result(i),
                c_attempts => c_attempts(i), c_hwatt => c_hwatt(i),
                n_rx_ok => n_rx_ok(i), n_rx_bad => n_rx_bad(i), n_rx_dup => n_rx_dup(i),
                n_word_bad => n_word_bad(i), n_knocks => n_knocks(i),
                last_src => last_src(i), last_len => last_len(i), id_reg => id_reg(i),
                n_x => n_x(i), n_tviol => n_tviol(i),
                o_own => o_own(i), o_rdy_oe => o_rdy_oe(i));
        areq(i)  <= transport to_X01(req_w(i)) after T_DIN(SKEW_SET, 0);
        gnt_w(i) <= transport agnt(i)          after T_DOUT(SKEW_SET, 0);
    end generate;
    agnt <= agnt_n(0);                                  -- the arbiter is in node 0

    frame_x <= to_X01(frame_w);
    process (frame_x)
    begin
        if falling_edge(frame_x) then
            n_frames <= n_frames + 1;
        end if;
    end process;

    monitor : process (o_own, o_rdy_oe)
        variable owners, rdys : integer;
    begin
        owners := 0; rdys := 0;
        for i in 0 to NODES - 1 loop
            if o_own(i) = '1'    then owners := owners + 1; end if;
            if o_rdy_oe(i) = '1' then rdys   := rdys + 1;   end if;
        end loop;
        if owners > 1 or rdys > 1 then
            mon_err <= mon_err + 1;
            report "MONITOR: two nodes drive the same wires" severity error;
        end if;
    end process;

    main : process
        variable pend  : int_arr := (others => 0);
        variable seqno : int_arr := (others => 0);
        variable s_ok, s_bad, s_dup, s_knock : int_arr;
        variable f0, e0, seed, d, l, hw_total, a : integer := 0;

        procedure check(c : boolean; msg : string) is
        begin
            assert c report "*** FAIL: " & msg severity failure;
        end procedure;
        procedure banner(msg : string) is
        begin
            report "-- " & msg severity note;
        end procedure;
        procedure tick(n : integer) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk2x);
            end loop;
        end procedure;
        procedure snap is
        begin
            for i in 0 to NODES - 1 loop
                s_ok(i) := n_rx_ok(i); s_bad(i) := n_rx_bad(i);
                s_dup(i) := n_rx_dup(i); s_knock(i) := n_knocks(i);
            end loop;
            f0 := n_frames;
        end procedure;
        procedure cmd(n, op, dst, chan, len, maxatt : integer) is
        begin
            if op = 0 or op = 1 or op = 2 or op = 3 or op = 6 then
                seqno(n) := (seqno(n) + 1) mod 16;
            end if;
            pend(n) := c_done_cnt(n);
            c_op(n) <= op; c_dst(n) <= dst; c_chan(n) <= chan; c_len(n) <= len;
            c_seq(n) <= seqno(n); c_max(n) <= maxatt;
            c_go(n) <= not c_go(n);
            wait for 0 ns;
        end procedure;
        procedure wait_done(n : integer) is
        begin
            if c_done_cnt(n) = pend(n) then
                wait until c_done_cnt(n) /= pend(n) for 40 ms;
            end if;
            check(c_done_cnt(n) /= pend(n), "node " & integer'image(n) & ": command never completed");
        end procedure;
        procedure settle is                             -- let receivers finish reading
        begin
            tick(3000);
        end procedure;
        procedure expect(n, res : integer) is
        begin
            check(c_result(n) = res, "node " & integer'image(n) & ": result "
                  & integer'image(c_result(n)) & ", expected " & integer'image(res));
        end procedure;
        procedure send_ok(n, dst, chan, len : integer) is
        begin
            cmd(n, 0, dst, chan, len, 30); wait_done(n); expect(n, R_OK);
        end procedure;
        procedure rnd(lo, hi : integer; r : out integer) is
        begin
            seed := (seed * 75 + 74) mod 65537;
            r := lo + seed mod (hi - lo + 1);
        end procedure;
    begin
        seed := 4711;
        rst <= '1'; tick(20); rst <= '0'; tick(400);

        banner("R1 identity registers");
        check(id_reg(0)(3 downto 0) = x"0" and id_reg(0)(6) = '1' and id_reg(0)(7) = '0',
              "R1: host ID register");
        check((id_reg(0)(4) = '1') = (HOSTBUF = 2) and (id_reg(0)(5) = '1') = (HOSTBUF >= 1),
              "R1: host buffer bits");
        check(id_reg(1)(7 downto 0) = x"B1" and id_reg(2)(7 downto 0) = x"B2", "R1: card ID registers");

        banner("R2 every pair of nodes, through the registers");
        snap;
        send_ok(0, 1, 20, 1);  send_ok(1, 0, 21, 5);  send_ok(0, 2, 22, 0);
        send_ok(2, 0, 23, 33); send_ok(1, 2, 24, 255); send_ok(2, 1, 25, 7);
        settle;
        for i in 0 to NODES - 1 loop
            check(n_rx_ok(i) = s_ok(i) + 2, "R2: node " & integer'image(i) & " should have 2 packets, has "
                  & integer'image(n_rx_ok(i) - s_ok(i)));
        end loop;
        check(last_len(2) = 255 or last_len(2) = 0, "R2: lengths at node 2");
        if HOSTBUF = 0 then
            check(n_knocks(0) > s_knock(0), "R2: an unbuffered host receives by knock + arm");
        end if;

        banner("R3 all three CPUs send at once, four rounds");
        snap;
        for r in 0 to 3 loop
            for n in 0 to NODES - 1 loop
                cmd(n, 0, (n + 1 + r mod 2) mod NODES, 30 + r, 3 + 4 * n + r, 30);
            end loop;
            for n in 0 to NODES - 1 loop
                wait_done(n); expect(n, R_OK);
            end loop;
        end loop;
        settle;
        check(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) = s_ok(0) + s_ok(1) + s_ok(2) + 12,
              "R3: 12 packets sent, not 12 delivered");

        banner("R4 a slow host: reads and writes the window with long gaps");
        snap;
        rd_gap(0) <= 40; wr_gap(0) <= 25;
        send_ok(1, 0, 40, 30);
        send_ok(0, 2, 41, 30);
        rd_gap(0) <= 0; wr_gap(0) <= 0;
        settle;
        check(n_rx_ok(0) = s_ok(0) + 1 and n_rx_ok(2) = s_ok(2) + 1, "R4: delivery");

        banner("R5 a damaged bit: the card's hardware retries, the driver never notices");
        snap;
        cmd(2, 7, 0, 0, 0, 1); wait_done(2); e0 := c_result(2) mod 256;
        cmd(1, 0, 2, 44, 40, 1);
        wait until n_frames'event;
        tick(60);
        corrupt_bd(2) <= x"10"; tick(2); corrupt_bd(2) <= x"00";
        wait_done(1); expect(1, R_OK);
        check(c_hwatt(1) = 2 and c_attempts(1) = 1, "R5: expected one software attempt, two in hardware; got "
              & integer'image(c_attempts(1)) & "/" & integer'image(c_hwatt(1)));
        settle;
        check(n_rx_ok(2) = s_ok(2) + 1 and n_rx_bad(2) = s_bad(2) and n_rx_dup(2) = s_dup(2),
              "R5: exactly one good packet must surface at the buffered receiver");
        cmd(2, 7, 0, 0, 0, 1); wait_done(2);
        check(c_result(2) mod 256 = e0 + 1, "R5: the CRC error counter did not move");

        banner("R5b the same damage on the way into the host");
        snap;
        cmd(1, 0, 0, 45, 40, 1);
        if HOSTBUF = 0 then
            wait until n_knocks(0)'event;               -- refused, host arms, the retry lands
        end if;
        wait until n_frames'event;
        tick(60);
        corrupt_bd(0) <= x"04"; tick(2); corrupt_bd(0) <= x"00";
        wait_done(1); expect(1, R_OK);
        settle;
        check(n_rx_ok(0) = s_ok(0) + 1 and n_rx_dup(0) = s_dup(0), "R5b: one good packet at the host");
        if HOSTBUF = 0 then
            check(n_rx_bad(0) = s_bad(0) + 1, "R5b: an unbuffered host must SEE the bad attempt");
        else
            check(n_rx_bad(0) = s_bad(0), "R5b: a buffered host must not see the bad attempt");
        end if;

        banner("R6 channel protection: a closed channel refuses, an open one delivers");
        snap;
        cmd(2, 5, 0, 16#FFFB#, 0, 1); wait_done(2);     -- close channels 32..47 at node 2
        cmd(1, 0, 2, 40, 3, 1); wait_done(1); expect(1, R_REFUSED);
        check(c_hwatt(1) = 8, "R6: the hardware should have tried 8 times, tried "
              & integer'image(c_hwatt(1)));
        settle;
        check(n_rx_ok(2) = s_ok(2), "R6: a packet came through a closed channel");
        check(n_knocks(2) > s_knock(2), "R6: the refusal did not knock");
        cmd(2, 5, 0, 16#FFFF#, 0, 1); wait_done(2);
        send_ok(1, 2, 40, 3);
        settle;
        check(n_rx_ok(2) = s_ok(2) + 1, "R6: delivery after reopening");

        banner("R7 driver mistakes are flagged and never reach the wire");
        for n in 0 to 1 loop                            -- the host, then a card
            snap;
            cmd(n, 1, 2, 50, 4, 1); wait_done(n);
            check(c_result(n) = 1, "R7: one word too many was not flagged at node " & integer'image(n));
            cmd(n, 3, 2, 51, 4, 1); wait_done(n);
            check(c_result(n) = 1, "R7: a header while busy was not flagged at node " & integer'image(n));
            cmd(n, 4, 0, 0, 0, 1); wait_done(n);
            check(c_result(n) = 1, "R7: a read of nothing was not flagged at node " & integer'image(n));
            settle;
            check(n_rx_ok(2) = s_ok(2) + 2, "R7: node 2 should have exactly the two real packets");
            check(n_frames = f0 + 2, "R7: " & integer'image(n_frames - f0) & " packets on the wire, expected 2");
        end loop;

        banner("R8 CANCEL gets the driver out of every corner");
        snap;
        cmd(0, 2, 1, 52, 20, 1); wait_done(0); expect(0, R_ABORT);   -- half a packet, then cancel
        cmd(1, 2, 2, 53, 20, 1); wait_done(1); expect(1, R_ABORT);
        cmd(1, 6, 5, 54, 400, 1); wait_done(1); expect(1, R_ABORT);  -- retrying to nobody, then cancel
        if HOSTBUF = 2 then
            cmd(0, 6, 5, 54, 400, 1); wait_done(0); expect(0, R_ABORT);
        end if;
        settle;
        check(n_rx_ok(1) = s_ok(1) and n_rx_ok(2) = s_ok(2), "R8: a cancelled packet was delivered");
        send_ok(0, 1, 55, 6); send_ok(1, 2, 56, 6);
        settle;
        check(n_rx_ok(1) = s_ok(1) + 1 and n_rx_ok(2) = s_ok(2) + 1, "R8: the bus did not recover");

        banner("R9 polling instead of interrupts");
        snap;
        use_irq <= (others => '0');
        send_ok(1, 0, 57, 9); send_ok(0, 2, 58, 9);
        settle;
        use_irq <= (others => '1');
        check(n_rx_ok(0) = s_ok(0) + 1 and n_rx_ok(2) = s_ok(2) + 1, "R9: delivery");

        banner("R11 a wedged bus (FRAME# stuck low) must not hang a CPU");
        snap;
        wait until falling_edge(bclk_gen(0));           -- (a real fault is asynchronous; the police
        wedge <= '1';                                   --  below would then complain about the fault)
        tick(40);
        cmd(0, 0, 1, 59, 5, 1); wait_done(0); expect(0, R_ABORT);
        cmd(1, 6, 0, 59, 3000, 1); wait_done(1); expect(1, R_ABORT);   -- a card: waits, then cancels
        wait until falling_edge(bclk_gen(0));
        wedge <= '0';
        tick(200);
        send_ok(0, 1, 59, 5); send_ok(1, 2, 59, 5);
        settle;
        check(n_rx_ok(1) = s_ok(1) + 1 and n_rx_ok(2) = s_ok(2) + 1, "R11: the bus did not recover");

        banner("R10 soak: random traffic from all three CPUs, " & integer'image(SOAK) & " rounds");
        snap;
        for r in 1 to SOAK loop
            rnd(0, 20, d); rd_gap(0) <= d;
            rnd(0, 20, d); wr_gap(0) <= d;
            rnd(0, 6, d);  rd_gap(1) <= d;
            rnd(0, 6, d);  wr_gap(2) <= d;
            for n in 0 to NODES - 1 loop
                rnd(1, 2, d);
                rnd(0, 60, l);
                cmd(n, 0, (n + d) mod NODES, 60 + r mod 190, l, 40);
            end loop;
            for n in 0 to NODES - 1 loop
                wait_done(n); expect(n, R_OK);
                hw_total := hw_total + c_attempts(n);
            end loop;
        end loop;
        for n in 0 to NODES - 1 loop
            rd_gap(n) <= 0; wr_gap(n) <= 0;
        end loop;
        settle;
        check(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) = s_ok(0) + s_ok(1) + s_ok(2) + 3 * SOAK,
              "R10: not every packet was delivered exactly once: "
              & integer'image(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) - s_ok(0) - s_ok(1) - s_ok(2)));
        check(n_rx_dup(0) + n_rx_dup(1) + n_rx_dup(2) = s_dup(0) + s_dup(1) + s_dup(2),
              "R10: a duplicate without any acknowledge loss");

        if HOSTBUF < 2 then                         -- an unbuffered host TX can stall
            banner("R12 TXABT names the cause: a producer stall, then a cancel");
            wr_gap(0) <= 2 * 1024 + 600;            -- CPU cycles: past T_STALL BCLK
            cmd(0, 0, 2, 42, 5, 1); wait_done(0); expect(0, R_ABORT);
            wr_gap(0) <= 0;
            cmd(0, 9, 0, 0, 0, 1); wait_done(0);
            check(c_result(0) mod 16 = 1, "R12: reason " & integer'image(c_result(0) mod 16)
                  & ", expected 1 (the producer had no word)");
            check((c_result(0) / 256) mod 256 = 5, "R12: words left "
                  & integer'image((c_result(0) / 256) mod 256) & ", expected 5");
            check((c_result(0) / 65536) mod 16 = 1, "R12: abort count "
                  & integer'image((c_result(0) / 65536) mod 16) & ", expected 1");
            settle;
            cmd(0, 2, 2, 43, 20, 1); wait_done(0);
            cmd(0, 9, 0, 0, 0, 1); wait_done(0);
            check(c_result(0) mod 16 = 8, "R12: reason after CANCEL "
                  & integer'image(c_result(0) mod 16) & ", expected 8");
            settle;
        end if;

        -- 2026-11-24: the host's node on silicon refused every packet after its
        -- driver's ring had filled once (the packet left in the node, IE_RX off),
        -- the ring was drained and the held packet acknowledged. This is that
        -- sequence, with the host and then a card as the receiver that holds.
        banner("R13 a full ring: a held packet, refused senders, then the release must let packets in");
        for h in 0 to 1 loop
            if h = 1 or HOSTBUF >= 1 then
                snap;
                if h = 0 then a := 1; else a := 0; end if;
                hold(h) <= '1';
                send_ok(a, h, 60, 5);                   -- taken by the hardware, held by the CPU
                settle;
                check(n_rx_ok(h) = s_ok(h), "R13: the held packet was counted before its release");
                for k in 1 to 3 loop                    -- meanwhile every sender is refused
                    cmd(a, 0, h, 61, 3, 2); wait_done(a); expect(a, R_REFUSED);
                    cmd(2, 0, h, 62, 7, 2); wait_done(2); expect(2, R_REFUSED);
                end loop;
                check(c_hwatt(2) = 8, "R13: the hardware should have tried 8 times, tried "
                      & integer'image(c_hwatt(2)));
                hold(h) <= '0';                         -- room again: the driver re-enables, reads, acknowledges
                settle;
                check(n_rx_ok(h) = s_ok(h) + 1, "R13: the held packet was not delivered after the release");
                cmd(a, 0, h, 63, 5, 4); wait_done(a);   -- THE check: the receiver takes packets again
                check(c_result(a) = R_OK, "R13: node " & integer'image(h) & " still refuses after the release (result "
                      & integer'image(c_result(a)) & ")");
                cmd(2, 0, h, 64, 9, 4); wait_done(2);
                check(c_result(2) = R_OK, "R13: node " & integer'image(h) & " refuses node 2 after the release (result "
                      & integer'image(c_result(2)) & ")");
                settle;
                check(n_rx_ok(h) = s_ok(h) + 3, "R13: delivered after the release: "
                      & integer'image(n_rx_ok(h) - s_ok(h)) & " of 3");
            end if;
        end loop;

        check(n_word_bad(0) + n_word_bad(1) + n_word_bad(2) = 0,
              "a packet passed its CRC with wrong contents");
        check(n_x(0) + n_x(1) + n_x(2) = 0, "an undefined level was sampled");
        check(n_tviol(0) + n_tviol(1) + n_tviol(2) = 0, "setup/hold violated: "
              & integer'image(n_tviol(0)) & "/" & integer'image(n_tviol(1)) & "/" & integer'image(n_tviol(2)));
        check(mon_err = 0, "the monitor saw two drivers on one wire");
        report "soak: " & integer'image(3 * SOAK) & " packets, " & integer'image(hw_total)
               & " software attempts, " & integer'image(n_frames) & " frames on the wire in all" severity note;
        report "*** PASS (HOSTBUF=" & integer'image(HOSTBUF) & ", SKEW_SET=" & integer'image(SKEW_SET) & ")"
               severity note;
        finished <= true; halt <= '1';
        wait;
    end process;
end sim;
