-- tb_kbus_txfill -- the host's DMA fill of the transmit buffer (kbus_txfill):
-- two real nodes on one set of wires, the host one buffered both ways as flashed
-- 2026-11-23; kbus_txfill between the host's "CPU" and its node; a 12-cycle
-- memory model behind an arbiter the host's CPU shares (as the top's); the card
-- consumes channel 2 by hardware (hw_pkt) and checks the words against the
-- memory's contents. Checks the signature, a short and a full packet by DMA,
-- back-to-back packets, the busy / left readback, a CPU-path packet after them,
-- the CPU's own memory reads during a fill. VHDL-93, part of run_kbus.sh.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_kbus_txfill is
end tb_kbus_txfill;

architecture sim of tb_kbus_txfill is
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
    signal bd0_o : std_logic_vector(7 downto 0);
    signal own0, fr0_o, vl0_o, rd0_o, rdoe0 : std_logic;
    signal bd1_o : std_logic_vector(7 downto 0);
    signal own1, fr1_o, vl1_o, rd1_o, rdoe1 : std_logic;
    -- the host's CPU side (into kbus_txfill)
    signal stb0, we0, win0, ack0 : std_logic := '0';
    signal stb0_m : std_logic;                          -- the strobe as the OneChipBook presents it: masked by the acknowledge
    signal adr0 : std_logic_vector(3 downto 0) := x"0";
    signal d0_i, d0_o : std_logic_vector(31 downto 0) := (others => '0');
    -- kbus_txfill -> the node
    signal kn_stb, kn_we, kn_win, kn_ack, irq0 : std_logic;
    signal kn_adr : std_logic_vector(3 downto 0);
    signal kn_di, kn_do : std_logic_vector(31 downto 0);
    -- the memory bus: the fill and a CPU stand-in through one arbiter
    signal fill_stb, fill_ack, stg_open, fill_busy : std_logic;
    signal fill_adr : std_logic_vector(22 downto 0);
    signal cpu_mstb, cpu_mack : std_logic := '0';
    signal cpu_madr : std_logic_vector(22 downto 0) := (others => '0');
    signal sdc_stb, sdc_ack : std_logic := '0';
    signal sdc_adr : std_logic_vector(22 downto 0);
    signal sdc_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal granted_fill : std_logic := '0';
    -- the card's CPU side and hardware side
    signal stb1, we1, win1, ack1, irq1 : std_logic := '0';
    signal adr1 : std_logic_vector(3 downto 0) := x"0";
    signal d1_i, d1_o : std_logic_vector(31 downto 0) := (others => '0');
    signal hw_pkt, hw_free : std_logic := '0';
    signal hw_hdr, hw_q : std_logic_vector(31 downto 0);
    signal hw_raddr : std_logic_vector(7 downto 0) := (others => '0');
    signal fails, fails0, cpu_mem_bad, cpu_mem_reads : integer := 0;   -- the card's and the host's counts
    signal card_ready, stop_cpu : boolean := false;

    function memw(a : integer) return std_logic_vector is                -- what the memory holds at word a
    begin
        return std_logic_vector(to_unsigned((a * 7919 + 1234567) mod 2 ** 30, 32));
    end function;
    function pat(p, k : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((p * 1000003 + k * 7919 + 77) mod 2 ** 30, 32));
    end function;
begin
    clk0 <= not clk0 after T0 / 2 when not finished else '0';
    clk1 <= not clk1 after T1 / 2 when not finished else '0';

    bd <= (others => 'H'); fr <= 'H'; vl <= 'H'; rd <= 'H'; req1 <= 'H';
    bd <= bd0_o when own0 = '1' else (others => 'Z');
    fr <= fr0_o when own0 = '1' else 'Z';
    vl <= vl0_o when own0 = '1' else 'Z';
    rd <= rd0_o when rdoe0 = '1' else 'Z';
    bd <= bd1_o when own1 = '1' else (others => 'Z');
    fr <= fr1_o when own1 = '1' else 'Z';
    vl <= vl1_o when own1 = '1' else 'Z';
    rd <= rd1_o when rdoe1 = '1' else 'Z';
    areq <= "11" & req1 & '1';
    gnt1 <= agnt(1);
    bd_x <= to_X01(bd); fr_x <= to_X01(fr); vl_x <= to_X01(vl); rd_x <= to_X01(rd);
    bclk_x <= to_X01(bclk); gnt1_x <= to_X01(gnt1);
    stb0_m <= stb0 and not ack0;                      -- as the top's kbus_stb

    fill : entity work.kbus_txfill
        generic map (ADDR_BITS => 23)
        port map (clk => clk0, reset => rst,
                  c_stb => stb0_m, c_we => we0, c_win => win0, c_adr => adr0, c_dat_i => d0_o, c_dat_o => d0_i, c_ack => ack0,
                  k_stb => kn_stb, k_we => kn_we, k_win => kn_win, k_adr => kn_adr, k_dat_i => kn_di,
                  k_dat_o => kn_do, k_ack => kn_ack,
                  m_stb => fill_stb, m_adr => fill_adr, m_dat => sdc_dat, m_ack => fill_ack,
                  stg_open => stg_open, busy => fill_busy);

    host : entity work.kbus_node
        generic map (NODE_ID => 0, SYNC2X => true, MASTER => true, N_NODES => 4,
                     TX_BUF_AW => 8, RX_BUF_AW => 8, RD_LAT => 1, T_PKT => 8192)
        port map (
            cclk => clk0, crst => rst, stb => kn_stb, we => kn_we, win => kn_win, adr => kn_adr,
            dat_i => kn_di, dat_o => kn_do, ack => kn_ack, irq => irq0,
            bclk_i => '0', bclk_o => bclk, ce_r_o => open,
            bd_i => bd_x, bd_o => bd0_o, own_oe => own0,
            frame_i => fr_x, frame_o => fr0_o, vld_i => vl_x, vld_o => vl0_o,
            rdy_i => rd_x, rdy_o => rd0_o, rdy_oe => rdoe0,
            req_o => open, gnt_i => '1', arb_req_n => areq, arb_gnt_n => agnt,
            dbg_tstate => open, dbg_rstate => open);

    card : entity work.kbus_node
        generic map (NODE_ID => 1, SYNC2X => false, MASTER => false, N_NODES => 4,
                     TX_BUF_AW => 8, RX_BUF_AW => 8, RD_LAT => 1, T_PKT => 0,
                     HW_CHANS => x"0004")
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

    -- the memory arbiter, as the top's: the fill gets the bus when the CPU is not asking
    process (clk0)
    begin
        if rising_edge(clk0) then
            if rst = '1' then granted_fill <= '0';
            elsif granted_fill = '1' then
                -- held from word to word while the fill streams and the CPU is quiet
                if fill_stb = '0' or (sdc_ack = '1' and cpu_mstb = '1') then granted_fill <= '0'; end if;
            elsif fill_stb = '1' and cpu_mstb = '0' then
                granted_fill <= '1';
            end if;
        end if;
    end process;
    sdc_adr  <= fill_adr when granted_fill = '1' else cpu_madr;
    sdc_stb  <= fill_stb when granted_fill = '1' else cpu_mstb;
    fill_ack <= sdc_ack and granted_fill;
    cpu_mack <= sdc_ack and not granted_fill;

    -- the memory: 12 clocks per word, as the SDRAM's open-row access
    mem : process (clk0)
        variable n : integer := 0;
    begin
        if rising_edge(clk0) then
            sdc_ack <= '0';
            if sdc_stb = '1' and sdc_ack = '0' then
                if n = 11 then
                    n := 0; sdc_ack <= '1'; sdc_dat <= memw(to_integer(unsigned(sdc_adr)));
                else
                    n := n + 1;
                end if;
            else
                n := 0;
            end if;
        end if;
    end process;

    -- the CPU's own memory traffic: a read every ~1 us, checked
    cpumem : process
        variable a : integer := 100;
    begin
        wait until rst = '0';
        while not stop_cpu loop
            wait for 1 us;
            wait until rising_edge(clk0);
            cpu_madr <= std_logic_vector(to_unsigned(a, 23)); cpu_mstb <= '1';
            wait until rising_edge(clk0) and cpu_mack = '1';
            if sdc_dat /= memw(a) then cpu_mem_bad <= cpu_mem_bad + 1; end if;
            cpu_mem_reads <= cpu_mem_reads + 1;
            cpu_mstb <= '0';
            a := (a + 37) mod 5000;
        end loop;
        wait;
    end process;

    -- the host's CPU: TXHDR, then TXDMA (or the words itself), then TX_DONE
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
        procedure check(c : boolean; msg : string) is
        begin
            if c then report "ok    " & msg severity note;
            else report "FAIL: " & msg severity note; fails0 <= fails0 + 1; end if;
        end procedure;
        procedure finish(st : std_logic_vector(31 downto 0); tag : string) is
        begin
            check(st(1) = '1' and st(3 downto 2) = "00", tag & ": TX_DONE with result OK");
            wr0('0', 3, x"00000001");
        end procedure;
        procedure dma(len, seq, srcw : integer; tag : string; peek : boolean) is
            variable st, v : std_logic_vector(31 downto 0);
            variable hdr : std_logic_vector(31 downto 0);
            variable busy_seen, left_seen : boolean := false;
            variable t_start : time;
        begin
            hdr := "0000" & std_logic_vector(to_unsigned(seq, 4)) & std_logic_vector(to_unsigned(len, 8))
                   & std_logic_vector(to_unsigned(2, 8)) & x"1" & x"0";
            loop rd0(1, st); exit when st(0) = '0'; end loop;        -- TX_BUSY
            wr0('0', 6, hdr);
            wr0('0', 10, '0' & std_logic_vector(to_unsigned(len, 8)) & std_logic_vector(to_unsigned(srcw, 23)));
            t_start := now;
            if peek then
                rd0(10, v);
                busy_seen := v(0) = '1' and v(31 downto 24) = x"DA";
                left_seen := to_integer(unsigned(v(15 downto 8))) > 0 and to_integer(unsigned(v(15 downto 8))) <= len;
                check(busy_seen and left_seen, tag & ": TXDMA reads busy with words left during the fill");
            end if;
            loop rd0(1, st); exit when st(1) = '1'; end loop;        -- TX_DONE (polling the node all the while)
            finish(st, tag);
            report "      " & tag & ": TXDMA write to TX_DONE " & integer'image((now - t_start) / 1 us) & " us" severity note;
            rd0(10, v);
            check(v(0) = '0' and v(15 downto 8) = x"00", tag & ": TXDMA idle afterwards");
        end procedure;
        variable v, st : std_logic_vector(31 downto 0);
        variable hdr : std_logic_vector(31 downto 0);
    begin
        wait until rst = '0';
        wait until card_ready;
        wait for 2 us;
        rd0(10, v);
        check(v(31 downto 24) = x"DA" and v(0) = '0', "TXDMA signature DA, idle");
        rd0(11, v);
        check(v(0) = '0', "the staging window is closed at reset");
        wr0('0', 11, x"00000001");
        rd0(11, v); check(v(0) = '1' and stg_open = '1', "STGWIN opens the window");
        rd0(0, v);
        check(v(4) = '1' and v(5) = '1', "the node's ID reads through: tx and rx buffered");
        dma(5, 1, 1000, "5 words by DMA", false);
        wait for 20 us;
        dma(255, 2, 2000, "255 words by DMA", true);
        wait for 20 us;
        dma(255, 3, 3000, "back-to-back 1", false);
        dma(100, 4, 4000, "back-to-back 2", false);
        wait for 20 us;
        -- the CPU's own path still works: a packet written word by word
        hdr := "0000" & x"5" & x"04" & x"02" & x"1" & x"0";
        loop rd0(1, st); exit when st(0) = '0'; end loop;
        wr0('0', 6, hdr);
        for k in 0 to 3 loop wr0('1', 0, pat(9, k)); end loop;
        loop rd0(1, st); exit when st(1) = '1'; end loop;
        finish(st, "4 words by the CPU after the DMA packets");
        wait for 40 us;
        stop_cpu <= true;
        wait for 3 us;
        dma(255, 6, 6000, "255 words by DMA on a quiet bus", false);
        wait for 2 us;
        check(cpu_mem_bad = 0 and cpu_mem_reads > 50, "the CPU's own memory reads during the fills: " & integer'image(cpu_mem_reads) & " right, " & integer'image(cpu_mem_bad) & " wrong");
        wait;
    end process;

    -- the card: opens channel 2 to hardware and consumes what arrives
    main : process
        procedure wr1(w : std_logic; a : integer; v : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk1);
            stb1 <= '1'; we1 <= '1'; win1 <= w; adr1 <= std_logic_vector(to_unsigned(a, 4)); d1_o <= v;
            wait until rising_edge(clk1) and ack1 = '1';
            stb1 <= '0'; we1 <= '0';
        end procedure;
        procedure check(c : boolean; msg : string) is
        begin
            if c then report "ok    " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        -- a packet whose words are the memory's from srcw on (srcw < 0: pat(p, k))
        procedure consume(len, seq, srcw, p : integer; tag : string) is
            variable bad : integer := 0;
        begin
            wait until rising_edge(clk1) and hw_pkt = '1' for 2 ms;
            check(hw_pkt = '1', tag & ": the packet arrived");
            if hw_pkt = '1' then
                check(to_integer(unsigned(hw_hdr(23 downto 16))) = len and to_integer(unsigned(hw_hdr(27 downto 24))) = seq,
                      tag & ": header len/seq right");
                for k in 0 to len - 1 loop
                    hw_raddr <= std_logic_vector(to_unsigned(k, 8));
                    wait until rising_edge(clk1); wait until rising_edge(clk1);
                    if srcw >= 0 then
                        if hw_q /= memw(srcw + k) then bad := bad + 1; end if;
                    else
                        if hw_q /= pat(p, k) then bad := bad + 1; end if;
                    end if;
                end loop;
                check(bad = 0, tag & ": " & integer'image(len) & " words right, " & integer'image(bad) & " wrong");
                wait until rising_edge(clk1); hw_free <= '1';
                wait until rising_edge(clk1); hw_free <= '0';
                wait until rising_edge(clk1); wait until rising_edge(clk1);
            end if;
        end procedure;
    begin
        wait for 1 us; rst <= '0';
        wait for 2 us;
        wr1('0', 4, x"00000001");                       -- CHMASK: channels 0..15 open
        wr1('0', 2, x"0000000A");                       -- CTL: IE_RX + ARM
        card_ready <= true;
        consume(5, 1, 1000, 0, "5 words by DMA");
        consume(255, 2, 2000, 0, "255 words by DMA");
        consume(255, 3, 3000, 0, "back-to-back 1");
        consume(100, 4, 4000, 0, "back-to-back 2");
        consume(4, 5, -1, 9, "4 words by the CPU");
        consume(255, 6, 6000, 0, "255 words by DMA on a quiet bus");
        wait for 50 us;
        if fails + fails0 = 0 then report "*** PASS (the host's DMA fill of the transmit buffer)" severity note;
        else report "*** FAIL: " & integer'image(fails + fails0) & " checks failed" severity note; end if;
        finished <= true;
        wait;
    end process;
end sim;
