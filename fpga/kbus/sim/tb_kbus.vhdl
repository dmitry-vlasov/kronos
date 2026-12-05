-- tb_kbus -- self-checking testbench of the Kronos interprocessor bus.
--
-- Three nodes (0 = the BUS_MASTER with the arbiter, 1, 2) on one set of wires
-- with pull-ups. A monitor watches for two drivers on one wire; every node
-- checks every received word; the scenarios below provoke each failure path of
-- doc/BUS.md section 6 on purpose. Prints "*** PASS" at the end or stops at the
-- first failed check.
--
--   SKEW_SET  0 = ideal wires, 1 = moderate delays + clock skew, 2 = near the
--             limit, 3 = a node's data lands inside the receiver's setup window
--             -- MUST FAIL (proves the bench can), 4 = a node more than half a
--             cycle late: its data arrives one whole cycle later, cleanly --
--             must PASS (the protocol never counts on cycle alignment)
--   ROGUE     1 = a fourth party drives the data lines during a packet -- MUST
--             FAIL (proves the monitor sees contention)
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_tb_pkg.all;

entity tb_kbus is
    generic (
        SKEW_SET : integer := 0;
        ROGUE    : integer := 0;
        SOAK     : integer := 40;
        HOST2X   : integer := 1);       -- 1 = node 0 runs on a 2x clock and makes BCLK (the host)      -- rounds of random traffic in S17
end tb_kbus;

architecture sim of tb_kbus is
    constant TCLK : time := 77600 ps;                   -- 12.886 MHz = host sys/2

    type cfg_time is array (0 to 4, 0 to NODES - 1) of time;
    constant T_DOUT : cfg_time := ((0 ns, 0 ns, 0 ns), (8 ns, 3 ns, 5 ns), (20 ns, 10 ns, 15 ns),
                                   (20 ns, 10 ns, 15 ns), (20 ns, 10 ns, 15 ns));
    constant T_DIN  : cfg_time := ((0 ns, 0 ns, 0 ns), (2 ns, 4 ns, 6 ns), (5 ns, 8 ns, 12 ns),
                                   (5 ns, 8 ns, 12 ns), (5 ns, 8 ns, 12 ns));
    -- set 3: node 2 -> host arrives 38.8 + 18 + 15 + 5 = 76.8 ns, 0.8 ns before the edge
    constant T_SKEW : cfg_time := ((0 ns, 0 ns, 0 ns), (0 ns, 7 ns, 12 ns), (0 ns, 12 ns, 10 ns),
                                   (0 ns, 12 ns, 18 ns), (0 ns, 12 ns, 40 ns));

    constant TS_HDR  : std_logic_vector(3 downto 0) := "0010";   -- engine T_HDR
    constant TS_DATA : std_logic_vector(3 downto 0) := "0100";   -- engine T_DATA
    constant TS_STAT : std_logic_vector(3 downto 0) := "0111";   -- engine T_STAT

    signal clk2x : std_logic := '0';
    signal bclk : std_logic := '0';
    signal ph_r, ph_f : std_logic;
    signal rst  : std_logic := '1';

    -- the wires
    signal bd      : std_logic_vector(7 downto 0);
    signal frame_w, vld_w, rdy_w : std_logic;
    signal req_w, gnt_w : sl_arr;
    signal clk_n   : sl_arr;

    -- arbiter, as seen from node 0
    signal req_arb, gnt_arb : std_logic_vector(NODES - 1 downto 0);
    signal frame_arb, ev_revoke : std_logic;
    signal n_revoke : integer := 0;

    -- knobs
    signal alive  : sl_arr := (others => '1');
    signal armed  : sl_arr := (others => '1');
    signal prod_gap, cons_delay   : int_arr := (others => 0);
    signal prod_stall_at, cons_stall_at   : int_arr := (others => -1);
    signal prod_stall_len, cons_stall_len : int_arr := (others => 0);
    signal corrupt_bd  : byte_arr := (others => (others => '0'));
    signal corrupt_rdy : sl_arr := (others => '0');

    -- commands and results
    signal c_go : sl_arr := (others => '0');
    signal c_dst, c_chan, c_len, c_seq, c_max : int_arr := (others => 0);
    signal c_burst : int_arr := (others => 1);
    signal c_done_cnt, c_result, c_attempts : int_arr;
    signal n_rx_ok, n_rx_bad, n_rx_dup, n_word_bad, n_sop, n_knock, k_src, k_chan : int_arr;
    signal n_x, n_crc, n_rxabort, n_overrun, n_tviol, last_src, last_len : int_arr;
    signal o_own, o_rdy_oe : sl_arr;
    signal o_tstate : nib4_arr;

    signal mon_err : integer := 0;
    signal gap_other, gap_same : time := 1 sec;       -- shortest handover gaps seen
    signal finished : boolean := false;
begin
    clk2x <= not clk2x after TCLK / 4 when not finished else '0';
    process (clk2x)                                     -- BCLK = the 2x clock divided by two
    begin
        if rising_edge(clk2x) then
            bclk <= not bclk;
        end if;
    end process;
    ph_r <= not bclk;                                   -- the next 2x edge raises BCLK
    ph_f <= bclk;

    -- pull-ups: the FPGAs' weak ones plus the carrier's resistors
    bd      <= (others => 'H');
    frame_w <= 'H';
    vld_w   <= 'H';
    rdy_w   <= 'H';

    gen_nodes : for i in 0 to NODES - 1 generate
        req_w(i) <= 'H';
        node : entity work.kbus_node_sim
            generic map (ID => i, SYNC2X => (i = 0 and HOST2X = 1),
                         D_OUT => T_DOUT(SKEW_SET, i), D_IN => T_DIN(SKEW_SET, i),
                         CLK_SKEW => T_SKEW(SKEW_SET, i))
            port map (
                bclk_src => bclk, clk2x => clk2x, ph_r => ph_r, ph_f => ph_f,
                rst => rst, clk_out => clk_n(i),
                bd => bd, frame_w => frame_w, vld_w => vld_w, rdy_w => rdy_w,
                req_w => req_w(i), gnt_w => gnt_w(i),
                alive => alive(i), armed => armed(i),
                prod_gap => prod_gap(i), prod_stall_at => prod_stall_at(i),
                prod_stall_len => prod_stall_len(i),
                cons_delay => cons_delay(i), cons_stall_at => cons_stall_at(i),
                cons_stall_len => cons_stall_len(i),
                corrupt_bd => corrupt_bd(i), corrupt_rdy => corrupt_rdy(i),
                c_go => c_go(i), c_dst => c_dst(i), c_chan => c_chan(i), c_len => c_len(i),
                c_seq => c_seq(i), c_max => c_max(i), c_burst => c_burst(i),
                c_done_cnt => c_done_cnt(i), c_result => c_result(i), c_attempts => c_attempts(i),
                n_rx_ok => n_rx_ok(i), n_rx_bad => n_rx_bad(i), n_rx_dup => n_rx_dup(i),
                n_word_bad => n_word_bad(i), n_sop => n_sop(i), n_knock => n_knock(i),
                k_src => k_src(i), k_chan => k_chan(i), n_x => n_x(i), n_crc => n_crc(i),
                n_rxabort => n_rxabort(i), n_overrun => n_overrun(i), n_tviol => n_tviol(i),
                last_src => last_src(i), last_len => last_len(i),
                o_own => o_own(i), o_rdy_oe => o_rdy_oe(i), o_tstate => o_tstate(i));

        -- REQ#/GNT# between this node and the arbiter's pins on node 0
        req_arb(i) <= transport to_X01(req_w(i)) after T_DIN(SKEW_SET, 0);
        gnt_w(i)   <= transport gnt_arb(i)       after T_DOUT(SKEW_SET, 0);
    end generate;

    frame_arb <= transport to_X01(frame_w) after T_DIN(SKEW_SET, 0);

    arb_2x : if HOST2X = 1 generate
        arbiter : entity work.kbus_arbiter
            generic map (N => NODES, SYNC2X => true, T_PKT => 8192)
            port map (clk => clk2x, ce_r => ph_r, ce_f => ph_f, rst => rst, req_n => req_arb,
                      frame_i => frame_arb, gnt_n => gnt_arb, ev_revoke => ev_revoke);
    end generate;
    arb_dual : if HOST2X /= 1 generate
        arbiter : entity work.kbus_arbiter
            generic map (N => NODES, T_PKT => 8192)
            port map (clk => clk_n(0), rst => rst, req_n => req_arb,
                      frame_i => frame_arb, gnt_n => gnt_arb, ev_revoke => ev_revoke);
    end generate;

    process (clk_n(0))
    begin
        if rising_edge(clk_n(0)) and ev_revoke = '1' then
            n_revoke <= n_revoke + 1;
        end if;
    end process;

    -- ------------------------------------------------------------ bus monitor
    monitor : process (o_own, o_rdy_oe)
        variable owners, rdys : integer;
        variable prev  : sl_arr := (others => '0');
        variable t_rel : time := 0 ns;
        variable who   : integer := -1;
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
        -- how long the data lines float between one owner and the next
        for i in 0 to NODES - 1 loop
            if prev(i) = '1' and o_own(i) = '0' then
                t_rel := now; who := i;
            elsif prev(i) = '0' and o_own(i) = '1' and who >= 0 then
                if who = i then
                    if now - t_rel < gap_same then gap_same <= now - t_rel; end if;
                else
                    if now - t_rel < gap_other then gap_other <= now - t_rel; end if;
                end if;
            end if;
            prev(i) := o_own(i);
        end loop;
    end process;

    -- ------------------------------------------------------------ the rogue driver
    rogue_p : process
    begin
        bd <= (others => 'Z');
        if ROGUE = 1 then
            wait until o_tstate(1) = TS_DATA;
            for i in 1 to 3 loop
                wait until falling_edge(bclk);
            end loop;
            bd <= (others => '0');                      -- fights the sender's '1' bits
            for i in 1 to 6 loop
                wait until falling_edge(bclk);
            end loop;
            bd <= (others => 'Z');
        end if;
        wait;
    end process;

    -- ------------------------------------------------------------ the scenarios
    main : process
        variable pend  : int_arr := (others => 0);
        variable seqno : int_arr := (others => 0);
        variable s_ok, s_bad, s_dup, s_knock, s_crc, s_abort : int_arr;
        variable s_revoke : integer;
        variable seed : integer := 4711;
        variable att_total : integer := 0;
        variable d, l : integer;
        variable tv_excused, tv0 : integer := 0;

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
                wait until rising_edge(bclk);
            end loop;
        end procedure;

        procedure snap is
        begin
            for i in 0 to NODES - 1 loop
                s_ok(i) := n_rx_ok(i);   s_bad(i) := n_rx_bad(i);  s_dup(i) := n_rx_dup(i);
                s_knock(i) := n_knock(i); s_crc(i) := n_crc(i);    s_abort(i) := n_rxabort(i);
            end loop;
            s_revoke := n_revoke;
        end procedure;

        procedure send(n, dst, chan, len, maxatt : integer) is
        begin
            seqno(n) := (seqno(n) + 1) mod 16;
            pend(n)  := c_done_cnt(n);
            c_dst(n) <= dst; c_chan(n) <= chan; c_len(n) <= len;
            c_seq(n) <= seqno(n); c_max(n) <= maxatt; c_burst(n) <= 1;
            c_go(n)  <= not c_go(n);
            wait for 0 ns;
        end procedure;

        procedure send_burst(n, dst, chan, len, count : integer) is
        begin
            pend(n)  := c_done_cnt(n);
            c_dst(n) <= dst; c_chan(n) <= chan; c_len(n) <= len;
            c_seq(n) <= (seqno(n) + 1) mod 16; c_max(n) <= 1; c_burst(n) <= count;
            seqno(n) := (seqno(n) + count) mod 16;
            c_go(n)  <= not c_go(n);
            wait for 0 ns;
        end procedure;

        procedure wait_done(n : integer) is
        begin
            if c_done_cnt(n) = pend(n) then
                wait until c_done_cnt(n) /= pend(n) for 50 ms;
            end if;
            check(c_done_cnt(n) /= pend(n), "node " & integer'image(n) & ": command never completed");
            tick(12);                                   -- let the receiver finish its report
        end procedure;

        procedure expect(n, res, att_lo, att_hi : integer) is
        begin
            check(c_result(n) = res, "node " & integer'image(n) & ": result "
                  & integer'image(c_result(n)) & ", expected " & integer'image(res));
            check(c_attempts(n) >= att_lo and c_attempts(n) <= att_hi,
                  "node " & integer'image(n) & ": " & integer'image(c_attempts(n))
                  & " attempts, expected " & integer'image(att_lo) & ".." & integer'image(att_hi));
        end procedure;

        procedure rnd(lo, hi : integer; r : out integer) is
        begin
            seed := (seed * 75 + 74) mod 65537;
            r := lo + seed mod (hi - lo + 1);
        end procedure;
    begin
        rst <= '1';
        tick(8);
        rst <= '0';
        tick(16);

        banner("S1 one packet, 1 -> 2, 5 words");
        snap;
        send(1, 2, 17, 5, 1); wait_done(1); expect(1, R_OK, 1, 1);
        check(n_rx_ok(2) = s_ok(2) + 1, "S1: node 2 did not receive it");
        check(last_src(2) = 1 and last_len(2) = 5, "S1: wrong source or length at node 2");
        check(n_rx_ok(0) = s_ok(0), "S1: node 0 received a packet not meant for it");

        banner("S2 empty packet and maximum packet");
        snap;
        send(1, 2, 18, 0, 1);   wait_done(1); expect(1, R_OK, 1, 1);
        send(2, 1, 19, 255, 1); wait_done(2); expect(2, R_OK, 1, 1);
        check(n_rx_ok(2) = s_ok(2) + 1 and n_rx_ok(1) = s_ok(1) + 1, "S2: delivery");
        check(last_len(1) = 255, "S2: length of the maximum packet");

        banner("S3 every pair of nodes");
        snap;
        send(0, 1, 20, 1, 1);  wait_done(0); expect(0, R_OK, 1, 1);
        send(1, 0, 21, 2, 1);  wait_done(1); expect(1, R_OK, 1, 1);
        send(0, 2, 22, 3, 1);  wait_done(0); expect(0, R_OK, 1, 1);
        send(2, 0, 23, 7, 1);  wait_done(2); expect(2, R_OK, 1, 1);
        send(1, 2, 24, 16, 1); wait_done(1); expect(1, R_OK, 1, 1);
        send(2, 1, 25, 33, 1); wait_done(2); expect(2, R_OK, 1, 1);
        for i in 0 to NODES - 1 loop
            check(n_rx_ok(i) = s_ok(i) + 2, "S3: node " & integer'image(i) & " should have 2 packets");
        end loop;

        banner("S4 all three nodes request the bus at once, four rounds");
        snap;
        for r in 0 to 3 loop
            for n in 0 to NODES - 1 loop
                send(n, (n + 1 + r mod 2) mod NODES, 30 + r, 4 + 5 * n + r, 4);
            end loop;
            for n in 0 to NODES - 1 loop
                wait_done(n); expect(n, R_OK, 1, 4);
            end loop;
        end loop;
        check(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) = s_ok(0) + s_ok(1) + s_ok(2) + 12,
              "S4: 12 packets sent, not 12 received");

        banner("S4b back-to-back bursts from all nodes (the frame-stream pattern)");
        snap;
        for r in 0 to 1 loop
            for n in 0 to NODES - 1 loop
                send_burst(n, (n + 1 + r) mod NODES, 36 + r, 1 + n, 6);
            end loop;
            for n in 0 to NODES - 1 loop
                wait_done(n); expect(n, R_OK, 1, 1);
            end loop;
        end loop;
        check(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) = s_ok(0) + s_ok(1) + s_ok(2) + 36,
              "S4b: 36 packets sent back to back, not 36 received");

        banner("S5 slow consumer: flow control by RDY#");
        snap;
        cons_delay(2) <= 10;
        send(1, 2, 40, 20, 1); wait_done(1); expect(1, R_OK, 1, 1);
        cons_delay(2) <= 0;
        check(n_rx_ok(2) = s_ok(2) + 1, "S5: delivery");

        banner("S6 slow producer (the unbuffered host): gaps by VLD#");
        snap;
        prod_gap(0) <= 7;
        send(0, 1, 41, 20, 1); wait_done(0); expect(0, R_OK, 1, 1);
        prod_gap(0) <= 0;
        check(n_rx_ok(1) = s_ok(1) + 1, "S6: delivery");

        banner("S7 slow producer and slow consumer together");
        snap;
        prod_gap(1) <= 5; cons_delay(0) <= 9;
        send(1, 0, 42, 30, 1); wait_done(1); expect(1, R_OK, 1, 1);
        prod_gap(1) <= 0; cons_delay(0) <= 0;
        check(n_rx_ok(0) = s_ok(0) + 1, "S7: delivery");

        banner("S8 receiver not armed: refused, knock, back-off, delivered once armed");
        snap;
        armed(2) <= '0';
        send(1, 2, 43, 6, 12);
        tick(300);
        check(n_knock(2) > s_knock(2), "S8: no knock at the unarmed node");
        check(k_src(2) = 1 and k_chan(2) = 43, "S8: knock names the wrong source or channel");
        check(n_rx_ok(2) = s_ok(2), "S8: an unarmed node took a packet");
        armed(2) <= '1';
        wait_done(1); expect(1, R_OK, 2, 12);
        check(n_rx_ok(2) = s_ok(2) + 1, "S8: delivery after arming");

        banner("S9 one payload bit damaged on the way in: NAK, retry, no duplicate");
        snap;
        send(1, 2, 44, 40, 5);
        wait until n_sop(2)'event;
        tick(20);
        wait until falling_edge(bclk);
        corrupt_bd(2) <= x"10";
        wait until falling_edge(bclk);
        corrupt_bd(2) <= x"00";
        wait_done(1); expect(1, R_OK, 2, 2);
        check(n_crc(2) = s_crc(2) + 1, "S9: the CRC error was not counted");
        check(n_rx_bad(2) = s_bad(2) + 1 and n_rx_ok(2) = s_ok(2) + 1 and n_rx_dup(2) = s_dup(2),
              "S9: expected one bad, one good, no duplicate");

        banner("S9b the LENGTH byte damaged at the receiver: its 'ready' must not pass for an ACK");
        snap;
        send(1, 2, 44, 40, 5);
        wait until o_tstate(1) = TS_HDR;
        for i in 1 to 3 loop
            wait until falling_edge(bclk);
        end loop;
        corrupt_bd(2) <= x"04";                         -- 40 words become 44 in node 2's eyes
        wait until falling_edge(bclk);
        corrupt_bd(2) <= x"00";
        wait_done(1); expect(1, R_OK, 2, 2);
        check(n_rx_ok(2) = s_ok(2) + 1 and n_rx_dup(2) = s_dup(2),
              "S9b: the packet must arrive exactly once");
        -- (on a node that runs a cycle late the flipped bit lands on the channel byte
        -- instead, which is a plain CRC error -- either way the attempt must be rejected)
        check(n_rxabort(2) + n_crc(2) = s_abort(2) + s_crc(2) + 1,
              "S9b: the damaged attempt must end as an abort or a CRC error");

        banner("S10 acknowledge lost at the sender: retry arrives as a duplicate");
        snap;
        send(1, 2, 45, 6, 5);
        wait until o_tstate(1) = TS_STAT;
        corrupt_rdy(1) <= '1';
        tick(8);
        corrupt_rdy(1) <= '0';
        wait_done(1); expect(1, R_OK, 2, 2);
        check(n_rx_ok(2) = s_ok(2) + 1 and n_rx_dup(2) = s_dup(2) + 1,
              "S10: expected one delivery and one recognised duplicate");

        banner("S11 producer stalls longer than T_STALL: abort, retry");
        snap;
        prod_stall_at(1) <= 3; prod_stall_len(1) <= T_STALL_E + 40;
        send(1, 0, 46, 10, 5); wait_done(1); expect(1, R_OK, 2, 2);
        prod_stall_at(1) <= -1; prod_stall_len(1) <= 0;
        check(n_rxabort(0) = s_abort(0) + 1 and n_rx_bad(0) = s_bad(0) + 1
              and n_rx_ok(0) = s_ok(0) + 1, "S11: expected one aborted and one good packet");

        banner("S12 consumer stalls longer than T_STALL: sender gives up, retries");
        snap;
        cons_stall_at(2) <= 2; cons_stall_len(2) <= T_STALL_E + 140;
        send(0, 2, 47, 10, 8); wait_done(0); expect(0, R_OK, 2, 5);
        cons_stall_at(2) <= -1; cons_stall_len(2) <= 0;
        check(n_rx_ok(2) = s_ok(2) + 1 and n_rx_dup(2) = s_dup(2), "S12: delivery");

        banner("S13 destination does not exist: refused, bounded");
        snap;
        send(1, 5, 48, 4, 3); wait_done(1); expect(1, R_REFUSED, 3, 3);
        check(n_knock(0) = s_knock(0) and n_knock(2) = s_knock(2), "S13: somebody knocked");

        banner("S14 receiver vanishes mid-packet: sender aborts, bus lives on");
        snap;
        send(1, 2, 49, 60, 1);
        wait until n_sop(2)'event;
        tick(30);
        tv0 := n_tviol(0) + n_tviol(1) + n_tviol(2);
        alive(2) <= '0';
        wait_done(1); expect(1, R_ABORT, 1, 1);
        send(1, 0, 50, 4, 1); wait_done(1); expect(1, R_OK, 1, 1);
        alive(2) <= '1';
        tick(50);
        tv_excused := tv_excused + n_tviol(0) + n_tviol(1) + n_tviol(2) - tv0;  -- a death is asynchronous
        send(0, 2, 51, 4, 1); wait_done(0); expect(0, R_OK, 1, 1);
        check(n_rx_ok(0) = s_ok(0) + 1 and n_rx_ok(2) = s_ok(2) + 1, "S14: deliveries after the loss");

        banner("S15 sender vanishes mid-packet: receiver drops it, arbiter recovers");
        snap;
        send(2, 0, 52, 60, 1);
        wait until n_sop(0)'event;
        tick(30);
        tv0 := n_tviol(0) + n_tviol(1) + n_tviol(2);
        alive(2) <= '0';
        tick(40);
        check(n_rxabort(0) = s_abort(0) + 1, "S15: node 0 did not notice the sender vanish");
        send(1, 0, 53, 4, 1); wait_done(1); expect(1, R_OK, 1, 1);
        alive(2) <= '1';
        wait_done(2); expect(2, R_TIMEOUT, 1, 1);
        tv_excused := tv_excused + n_tviol(0) + n_tviol(1) + n_tviol(2) - tv0;
        send(2, 1, 54, 4, 1); wait_done(2); expect(2, R_OK, 1, 1);

        banner("S16 a packet that overstays: the arbiter withdraws the grant");
        snap;
        prod_gap(1) <= 40;
        send(1, 2, 55, 255, 1); wait_done(1); expect(1, R_ABORT, 1, 1);
        prod_gap(1) <= 0;
        check(n_revoke = s_revoke + 1, "S16: the arbiter did not revoke");
        send(1, 2, 56, 3, 1); wait_done(1); expect(1, R_OK, 1, 1);

        banner("S17 soak: random traffic from all nodes, " & integer'image(SOAK) & " rounds");
        snap;
        for r in 1 to SOAK loop
            for n in 0 to NODES - 1 loop
                rnd(0, 12, d); prod_gap(n) <= d;
                rnd(0, 12, d); cons_delay(n) <= d;
            end loop;
            for n in 0 to NODES - 1 loop
                rnd(1, 2, d);
                rnd(0, 48, l);
                send(n, (n + d) mod NODES, 60 + r mod 190, l, 12);
            end loop;
            for n in 0 to NODES - 1 loop
                wait_done(n); expect(n, R_OK, 1, 12);
                att_total := att_total + c_attempts(n);
            end loop;
        end loop;
        for n in 0 to NODES - 1 loop
            prod_gap(n) <= 0; cons_delay(n) <= 0;
        end loop;
        check(n_rx_ok(0) + n_rx_ok(1) + n_rx_ok(2) = s_ok(0) + s_ok(1) + s_ok(2) + 3 * SOAK,
              "S17: not every packet was delivered exactly once");
        check(n_rx_dup(0) + n_rx_dup(1) + n_rx_dup(2) = s_dup(0) + s_dup(1) + s_dup(2),
              "S17: a duplicate without any acknowledge loss");

        -- global invariants
        tick(20);
        check(n_word_bad(0) + n_word_bad(1) + n_word_bad(2) = 0,
              "a packet was ACKNOWLEDGED with wrong contents");
        check(n_overrun(0) + n_overrun(1) + n_overrun(2) = 0, "a receiver was overrun");
        check(n_x(0) + n_x(1) + n_x(2) = 0, "an undefined level was sampled (contention or float)");
        check(mon_err = 0, "the monitor saw two drivers on one wire");
        check(n_tviol(0) + n_tviol(1) + n_tviol(2) - tv_excused = 0,
              "setup/hold violated at a receiver: " & integer'image(n_tviol(0)) & "/"
              & integer'image(n_tviol(1)) & "/" & integer'image(n_tviol(2)));

        check(gap_other >= 2 * TCLK, "handover between two owners shorter than 2 idle cycles");
        report "handover gap, shortest seen: " & integer'image(gap_other / TCLK)
               & " cycles between different owners, " & integer'image(gap_same / TCLK)
               & " between two packets of one owner" severity note;
        report "soak: " & integer'image(3 * SOAK) & " packets in " & integer'image(att_total) & " attempts; delivered ok "
               & integer'image(n_rx_ok(0)) & "/" & integer'image(n_rx_ok(1)) & "/"
               & integer'image(n_rx_ok(2)) & ", bad " & integer'image(n_rx_bad(0) + n_rx_bad(1) + n_rx_bad(2))
               & ", duplicates " & integer'image(n_rx_dup(0) + n_rx_dup(1) + n_rx_dup(2))
               severity note;
        report "*** PASS (SKEW_SET=" & integer'image(SKEW_SET) & ")" severity note;
        finished <= true;
        wait;
    end process;
end sim;
