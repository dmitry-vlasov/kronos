-- kbus_bench_top -- everything a board needs to take part in a bench link with no
-- CPU on it: bus node + exerciser + serial report, with real tri-state pins. The
-- board file on top of this only names pins and turns the LEDs the right way up.
--
-- Bench convention: the master is node 0 (it makes BCLK and holds the arbiter),
-- the other boards are nodes 1 and 2; REQ1#/GNT1# and REQ2#/GNT2# as on the
-- 26-way ribbon of doc/BUS.md section 5a.
--   MASTER = true    clk / (2 * BCLK_DIV) goes OUT on bclk; req_n are inputs,
--                    gnt_n outputs.
--   MASTER = false   bclk is an input; this node drives req_n(NODE_ID) and reads
--                    gnt_n(NODE_ID); the other pair is left alone.
-- LEDs (active high here): 0 heartbeat of clk, 1 heartbeat of BCLK, 2 blinks with
-- packets received, 3 blinks with packets sent, 4 STICKY: something was wrong
-- (bad / wrong contents / MISUSE), 5 STICKY: a transmission was given up.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_bench_top is
    generic (
        NODE_ID  : natural range 0 to 2 := 0;
        MASTER   : boolean := true;
        BCLK_DIV : positive := 1;
        CLK_HZ   : positive := 27000000;
        BAUD     : positive := 115200;
        GAP      : natural := 2000;
        LEN_MASK : std_logic_vector(7 downto 0) := x"3F";
        DST_MASK : std_logic_vector(15 downto 0) := x"0006";
        RD_LAT   : natural range 1 to 2 := 1;
        REPORT_PERIOD : positive := 27000000);
    port (
        clk     : in    std_logic;
        rst     : in    std_logic;                       -- active high
        run     : in    std_logic;                       -- '1' = send as well as receive
        uart_tx : out   std_logic;
        led     : out   std_logic_vector(5 downto 0);
        bclk    : inout std_logic;
        bd      : inout std_logic_vector(7 downto 0);
        frame_n : inout std_logic;
        vld_n   : inout std_logic;
        rdy_n   : inout std_logic;
        req_n   : inout std_logic_vector(2 downto 1);
        gnt_n   : inout std_logic_vector(2 downto 1);
        -- for a testbench; leave open on a board
        o_tx_ok, o_tx_fail, o_rx_ok, o_rx_bad, o_rx_mis, o_rx_dup : out std_logic_vector(15 downto 0);
        o_misuse : out std_logic;
        o_own, o_rdy_oe : out std_logic);
end kbus_bench_top;

architecture rtl of kbus_bench_top is
    signal stb, we, win, ack : std_logic;
    signal adr : std_logic_vector(3 downto 0);
    signal cpu_o, cpu_i, errcnt : std_logic_vector(31 downto 0);
    signal bd_o : std_logic_vector(7 downto 0);
    signal own_oe, frame_o, vld_o, rdy_o, rdy_oe, req_o, gnt_i, bclk_o : std_logic;
    signal areq, agnt : std_logic_vector(2 downto 0);
    signal tx_ok, tx_fail, rx_ok, rx_bad, rx_mis, rx_dup : std_logic_vector(15 downto 0);
    signal misuse : std_logic;
    signal hb  : unsigned(24 downto 0) := (others => '0');
    signal bhb : unsigned(22 downto 0) := (others => '0');
    signal bad_seen, fail_seen : std_logic := '0';
    -- the pins as the logic sees them (to_X01 only matters in simulation, where a
    -- pulled-up line reads 'H')
    signal bclk_x, frame_x, vld_x, rdy_x : std_logic;
    signal alive, brst : std_logic;
    signal bd_x : std_logic_vector(7 downto 0);
    signal req_x, gnt_x : std_logic_vector(2 downto 1);
begin
    -- a card drives nothing, and keeps its bus logic in reset, unless the master's
    -- BCLK is running (kbus_alive); the master makes BCLK and is always alive
    g_alive_card : if not MASTER generate
        al : entity work.kbus_alive port map (clk => clk, bclk => bclk, alive => alive);
    end generate;
    g_alive_master : if MASTER generate
        alive <= '1';
    end generate;
    brst <= rst or not alive;

    bclk_x <= to_X01(bclk); frame_x <= to_X01(frame_n); vld_x <= to_X01(vld_n);
    rdy_x  <= to_X01(rdy_n); bd_x <= to_X01(bd); req_x <= to_X01(req_n); gnt_x <= to_X01(gnt_n);

    node : entity work.kbus_node
        generic map (NODE_ID => NODE_ID, SYNC2X => MASTER, MASTER => MASTER, BCLK_DIV => BCLK_DIV,
                     N_NODES => 3, TX_BUF_AW => 8, RX_BUF_AW => 8, RD_LAT => RD_LAT, T_PKT => 0)
        port map (
            cclk => clk, crst => brst, stb => stb, we => we, win => win, adr => adr,
            dat_i => cpu_o, dat_o => cpu_i, ack => ack, irq => open,
            bclk_i => bclk_x, bclk_o => bclk_o, ce_r_o => open,
            bd_i => bd_x, bd_o => bd_o, own_oe => own_oe,
            frame_i => frame_x, frame_o => frame_o, vld_i => vld_x, vld_o => vld_o,
            rdy_i => rdy_x, rdy_o => rdy_o, rdy_oe => rdy_oe,
            req_o => req_o, gnt_i => gnt_i, arb_req_n => areq, arb_gnt_n => agnt,
            dbg_tstate => open, dbg_rstate => open);

    exer : entity work.kbus_exerciser
        generic map (NODE_ID => NODE_ID, GAP => GAP, LEN_MASK => LEN_MASK)
        port map (clk => clk, rst => brst, run => run, dst_mask => DST_MASK,
                  stb => stb, we => we, win => win, adr => adr, dat_o => cpu_o, dat_i => cpu_i,
                  ack => ack,
                  tx_ok => tx_ok, tx_fail => tx_fail, rx_ok => rx_ok, rx_bad => rx_bad,
                  rx_mis => rx_mis, rx_dup => rx_dup, errcnt => errcnt, misuse => misuse,
                  beat => open);

    rep : entity work.kbus_bench_report
        generic map (NODE_ID => NODE_ID, CLK_HZ => CLK_HZ, BAUD => BAUD, PERIOD => REPORT_PERIOD)
        port map (clk => clk, rst => rst, tx_ok => tx_ok, tx_fail => tx_fail, rx_ok => rx_ok,
                  rx_bad => rx_bad, rx_mis => rx_mis, rx_dup => rx_dup, errcnt => errcnt,
                  misuse => misuse, txd => uart_tx);

    -- pins
    bd      <= bd_o    when own_oe = '1' and alive = '1' else (others => 'Z');
    frame_n <= frame_o when own_oe = '1' and alive = '1' else 'Z';
    vld_n   <= vld_o   when own_oe = '1' and alive = '1' else 'Z';
    rdy_n   <= rdy_o   when rdy_oe = '1' and alive = '1' else 'Z';

    g_master : if MASTER generate
        bclk  <= bclk_o;
        areq  <= req_x & '1';                           -- bit 0 = this node, wired inside
        gnt_n <= agnt(2 downto 1);
        req_n <= (others => 'Z');
        gnt_i <= '1';
    end generate;
    g_card : if not MASTER generate
        bclk  <= 'Z';
        areq  <= (others => '1');
        gnt_n <= (others => 'Z');
        gnt_i <= gnt_x(NODE_ID);
        g_req : for i in 1 to 2 generate
            req_n(i) <= req_o when i = NODE_ID and alive = '1' else 'Z';
        end generate;
    end generate;

    -- LEDs
    process (clk)
    begin
        if rising_edge(clk) then
            hb <= hb + 1;
            if rst = '1' then
                bad_seen <= '0'; fail_seen <= '0';
            else
                if unsigned(rx_bad) /= 0 or unsigned(rx_mis) /= 0 or misuse = '1' then
                    bad_seen <= '1';
                end if;
                if unsigned(tx_fail) /= 0 then
                    fail_seen <= '1';
                end if;
            end if;
        end if;
    end process;
    process (bclk_x)
    begin
        if rising_edge(bclk_x) then
            bhb <= bhb + 1;
        end if;
    end process;
    led <= fail_seen & bad_seen & tx_ok(6) & rx_ok(6) & bhb(bhb'high) & hb(hb'high);

    o_tx_ok <= tx_ok; o_tx_fail <= tx_fail; o_rx_ok <= rx_ok; o_rx_bad <= rx_bad;
    o_rx_mis <= rx_mis; o_rx_dup <= rx_dup; o_misuse <= misuse;
    o_own <= own_oe and alive; o_rdy_oe <= rdy_oe and alive;
end rtl;
