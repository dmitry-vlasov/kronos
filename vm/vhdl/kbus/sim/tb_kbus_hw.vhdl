-- tb_kbus_hw -- the hardware-served channels of kbus_regs (HW_CHANS, GPU.md 7):
-- two real nodes on one set of wires. Node 0 is the host as built (bus master,
-- CPU clock = 2 x BCLK, receive buffer only); node 1 is a card (own clock,
-- both buffers) with channels 2 and 4 served by hardware. The host's "CPU"
-- sends a packet on channel 2: it must appear on the card's hw_pkt with its
-- header, its words must read out of the buffer through hw_raddr / hw_q, and
-- the card's CPU must see neither RX_PKT nor an interrupt; after hw_free a
-- second one must come through. A packet on channel 3 must still arrive the old
-- way (RX_PKT, interrupt, window reads). VHDL-93, part of run_kbus.sh.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_kbus_hw is
end tb_kbus_hw;

architecture sim of tb_kbus_hw is
    constant T0 : time := 38760 ps;                     -- 25.8 MHz: the host's CPU clock, BCLK = half
    constant T1 : time := 32407 ps;                     -- 30.857 MHz: the card's clock
    signal clk0, clk1 : std_logic := '0';
    signal rst : std_logic := '1';
    signal finished : boolean := false;
    -- the wires
    signal bclk : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal fr, vl, rd : std_logic;
    signal req1, gnt1 : std_logic;
    signal areq, agnt : std_logic_vector(3 downto 0);
    signal bd_x : std_logic_vector(7 downto 0);
    signal fr_x, vl_x, rd_x, bclk_x, gnt1_x : std_logic;
    -- node 0's pins
    signal bd0_o : std_logic_vector(7 downto 0);
    signal own0, fr0_o, vl0_o, rd0_o, rdoe0 : std_logic;
    -- node 1's pins
    signal bd1_o : std_logic_vector(7 downto 0);
    signal own1, fr1_o, vl1_o, rd1_o, rdoe1 : std_logic;
    -- node 0's CPU side
    signal stb0, we0, win0, ack0, irq0 : std_logic := '0';
    signal adr0 : std_logic_vector(3 downto 0) := x"0";
    signal d0_i, d0_o : std_logic_vector(31 downto 0) := (others => '0');
    -- node 1's CPU side and hardware side
    signal stb1, we1, win1, ack1, irq1 : std_logic := '0';
    signal adr1 : std_logic_vector(3 downto 0) := x"0";
    signal d1_i, d1_o : std_logic_vector(31 downto 0) := (others => '0');
    signal hw_pkt, hw_free : std_logic := '0';
    signal hw_hdr, hw_q : std_logic_vector(31 downto 0);
    signal hw_raddr : std_logic_vector(7 downto 0) := (others => '0');
    signal irq1_seen : boolean := false;
    signal fails : integer := 0;
    signal card_ready : boolean := false;

    function pat(p, k : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((p * 1000003 + k * 7919 + 77) mod 2 ** 30, 32));
    end function;
begin
    clk0 <= not clk0 after T0 / 2 when not finished else '0';
    clk1 <= not clk1 after T1 / 2 when not finished else '0';

    -- the wires: open-drain style with pull-ups, both nodes' output enables
    bd <= (others => 'H'); fr <= 'H'; vl <= 'H'; rd <= 'H'; req1 <= 'H';
    bd <= bd0_o when own0 = '1' else (others => 'Z');
    fr <= fr0_o when own0 = '1' else 'Z';
    vl <= vl0_o when own0 = '1' else 'Z';
    rd <= rd0_o when rdoe0 = '1' else 'Z';
    bd <= bd1_o when own1 = '1' else (others => 'Z');
    fr <= fr1_o when own1 = '1' else 'Z';
    vl <= vl1_o when own1 = '1' else 'Z';
    rd <= rd1_o when rdoe1 = '1' else 'Z';
    areq <= "11" & req1 & '1';                          -- node 1's REQ# into the host's arbiter
    gnt1 <= agnt(1);
    bd_x <= to_X01(bd); fr_x <= to_X01(fr); vl_x <= to_X01(vl); rd_x <= to_X01(rd);
    bclk_x <= to_X01(bclk); gnt1_x <= to_X01(gnt1);

    host : entity work.kbus_node
        generic map (NODE_ID => 0, SYNC2X => true, MASTER => true, N_NODES => 4,
                     TX_BUF_AW => 0, RX_BUF_AW => 8, RD_LAT => 1, T_PKT => 8192)
        port map (
            cclk => clk0, crst => rst, stb => stb0, we => we0, win => win0, adr => adr0,
            dat_i => d0_o, dat_o => d0_i, ack => ack0, irq => irq0,
            bclk_i => '0', bclk_o => bclk, ce_r_o => open,
            bd_i => bd_x, bd_o => bd0_o, own_oe => own0,
            frame_i => fr_x, frame_o => fr0_o, vld_i => vl_x, vld_o => vl0_o,
            rdy_i => rd_x, rdy_o => rd0_o, rdy_oe => rdoe0,
            req_o => open, gnt_i => '1', arb_req_n => areq, arb_gnt_n => agnt,
            dbg_tstate => open, dbg_rstate => open);

    card : entity work.kbus_node
        generic map (NODE_ID => 1, SYNC2X => false, MASTER => false, N_NODES => 4,
                     TX_BUF_AW => 8, RX_BUF_AW => 8, RD_LAT => 1, T_PKT => 0,
                     HW_CHANS => x"0014")
        port map (
            cclk => clk1, crst => rst, stb => stb1, we => we1, win => win1, adr => adr1,
            dat_i => d1_o, dat_o => d1_i, ack => ack1, irq => irq1,
            hw_pkt => hw_pkt, hw_hdr => hw_hdr, hw_raddr => hw_raddr, hw_q => hw_q, hw_free => hw_free,
            bclk_i => bclk_x, bclk_o => open, ce_r_o => open,
            bd_i => bd_x, bd_o => bd1_o, own_oe => own1,
            frame_i => fr_x, frame_o => fr1_o, vld_i => vl_x, vld_o => vl1_o,
            rdy_i => rd_x, rdy_o => rd1_o, rdy_oe => rdoe1,
            req_o => req1, gnt_i => gnt1_x, arb_req_n => "1111", arb_gnt_n => open,
            dbg_tstate => open, dbg_rstate => open);

    watch : process (clk1)
    begin
        if rising_edge(clk1) then
            if irq1 = '1' then irq1_seen <= true; end if;
        end if;
    end process;

    -- the host's CPU: sends what the test asks for
    sender : process
        procedure wr0(w : std_logic; a : integer; v : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk0);
            stb0 <= '1'; we0 <= '1'; win0 <= w; adr0 <= std_logic_vector(to_unsigned(a, 4)); d0_o <= v;
            wait until rising_edge(clk0) and ack0 = '1';
            stb0 <= '0'; we0 <= '0';
        end procedure;
        procedure rd0(a : integer; v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk0);
            stb0 <= '1'; we0 <= '0'; win0 <= '0'; adr0 <= std_logic_vector(to_unsigned(a, 4));
            wait until rising_edge(clk0) and ack0 = '1';
            v := d0_i; stb0 <= '0';
        end procedure;
        procedure send(chan, len, seq, p : integer) is
            variable st : std_logic_vector(31 downto 0);
            variable hdr : std_logic_vector(31 downto 0);
        begin
            hdr := "0000" & std_logic_vector(to_unsigned(seq, 4)) & std_logic_vector(to_unsigned(len, 8))
                   & std_logic_vector(to_unsigned(chan, 8)) & x"1" & x"0";
            loop
                rd0(1, st);
                exit when st(0) = '0';                  -- TX_BUSY
            end loop;
            wr0('0', 6, hdr);
            for k in 0 to len - 1 loop wr0('1', 0, pat(p, k)); end loop;
            loop
                rd0(1, st);
                exit when st(1) = '1';                  -- TX_DONE
            end loop;
            assert st(3 downto 2) = "00" report "*** FAIL: the host's send was not acknowledged (result "
                   & integer'image(to_integer(unsigned(st(3 downto 2)))) & ")" severity failure;
            wr0('0', 3, x"00000001");
        end procedure;
    begin
        wait until rst = '0';
        wait until card_ready;
        wait for 2 us;
        send(2, 5, 1, 1);                               -- channel 2: hardware-served
        wait for 30 us;
        send(2, 255, 2, 2);                             -- a full one
        wait for 120 us;
        send(3, 4, 3, 3);                               -- channel 3: the CPU's
        wait;
    end process;

    -- the card: its CPU opens the channels and arms; its hardware consumer reads
    main : process
        procedure wr1(w : std_logic; a : integer; v : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk1);
            stb1 <= '1'; we1 <= '1'; win1 <= w; adr1 <= std_logic_vector(to_unsigned(a, 4)); d1_o <= v;
            wait until rising_edge(clk1) and ack1 = '1';
            stb1 <= '0'; we1 <= '0';
        end procedure;
        procedure rd1(w : std_logic; a : integer; v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk1);
            stb1 <= '1'; we1 <= '0'; win1 <= w; adr1 <= std_logic_vector(to_unsigned(a, 4));
            wait until rising_edge(clk1) and ack1 = '1';
            v := d1_i; stb1 <= '0';
        end procedure;
        procedure check(c : boolean; msg : string) is
        begin
            if c then report "ok    " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        -- the consumer: wait for hw_pkt, check the header, read the words, free
        procedure consume(chan, len, seq, p : integer; tag : string) is
            variable bad : integer := 0;
            variable st : std_logic_vector(31 downto 0);
        begin
            wait until rising_edge(clk1) and hw_pkt = '1' for 400 us;
            check(hw_pkt = '1', tag & ": the packet surfaced on hw_pkt");
            if hw_pkt = '1' then
                check(to_integer(unsigned(hw_hdr(15 downto 8))) = chan and to_integer(unsigned(hw_hdr(23 downto 16))) = len
                      and to_integer(unsigned(hw_hdr(27 downto 24))) = seq and hw_hdr(3 downto 0) = x"0",
                      tag & ": header channel/len/seq/src right");
                for k in 0 to len - 1 loop
                    hw_raddr <= std_logic_vector(to_unsigned(k, 8));
                    wait until rising_edge(clk1); wait until rising_edge(clk1);   -- RD_LAT 1 + the address register
                    if hw_q /= pat(p, k) then bad := bad + 1; end if;
                end loop;
                check(bad = 0, tag & ": " & integer'image(len) & " words right, " & integer'image(bad) & " wrong");
                rd1('0', 1, st);
                check(st(4) = '0', tag & ": RX_PKT stays clear for the CPU");
                check(not irq1_seen, tag & ": no interrupt");
                wait until rising_edge(clk1); hw_free <= '1';
                wait until rising_edge(clk1); hw_free <= '0';
                wait until rising_edge(clk1); wait until rising_edge(clk1);
                check(hw_pkt = '0', tag & ": hw_pkt falls on hw_free");
            end if;
        end procedure;
        variable v : std_logic_vector(31 downto 0);
        variable bad : integer;
    begin
        wait for 1 us; rst <= '0';
        wait for 2 us;
        wr1('0', 4, x"00000001");                       -- CHMASK: channels 0..15 open
        wr1('0', 2, x"0000000A");                       -- CTL: IE_RX + ARM
        card_ready <= true;
        consume(2, 5, 1, 1, "5 words on channel 2");
        consume(2, 255, 2, 2, "255 words on channel 2");
        -- channel 3: the CPU's path, as before
        wait until rising_edge(clk1) and irq1 = '1' for 400 us;
        check(irq1 = '1', "channel 3: the interrupt");
        rd1('0', 7, v);
        check(to_integer(unsigned(v(15 downto 8))) = 3 and to_integer(unsigned(v(23 downto 16))) = 4, "channel 3: RXHDR");
        bad := 0;
        for k in 0 to 3 loop
            rd1('1', 0, v);
            if v /= pat(3, k) then bad := bad + 1; end if;
        end loop;
        check(bad = 0, "channel 3: 4 words through the window");
        check(hw_pkt = '0', "channel 3: not on hw_pkt");
        wr1('0', 3, x"00000002");                       -- ACK RX_PKT
        wait for 2 us;
        if fails = 0 then report "*** PASS (hardware-served channels)" severity note;
        else report "*** FAIL: " & integer'image(fails) & " checks failed" severity note; end if;
        finished <= true;
        wait;
    end process;
end sim;
