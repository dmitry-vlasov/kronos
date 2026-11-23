-- kbus_node -- one node of the Kronos interprocessor bus, ready to drop into a
-- board's top level: protocol engine + CPU registers (+ the arbiter and the bus
-- clock, if this node has the BUS_MASTER role). The pins come out split into
-- in / out / output-enable; the board file turns them into tri-state pads:
--     BD     <= bd_o    when own_oe = '1' else (others => 'Z');
--     FRAME# <= frame_o when own_oe = '1' else 'Z';     (same for VLD#)
--     RDY#   <= rdy_o   when rdy_oe = '1' else 'Z';
--
--   SYNC2X = true   this node MAKES the bus clock from its own: bclk_o = cclk /
--                   (2 * BCLK_DIV). BCLK_DIV = 1 is the host (12.9 MHz); a large
--                   one gives the ~1 MHz bus of a first bring-up under an analyser. One clock domain; buffers optional. This
--                   is the host, or a bench master.
--   SYNC2X = false  the bus clock comes in on bclk_i; the CPU has its own clock;
--                   both packet buffers are required. This is a card.
--   MASTER          the arbiter lives here: arb_req_n / arb_gnt_n are the other
--                   nodes' REQ# / GNT# pins (bit NODE_ID is wired inside).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_node is
    generic (
        NODE_ID   : natural range 0 to 14 := 0;
        SYNC2X    : boolean := false;
        MASTER    : boolean := false;
        BCLK_DIV  : positive := 1;
        N_NODES   : positive := 4;
        TX_BUF_AW : natural := 8;
        RX_BUF_AW : natural := 8;
        RD_LAT    : natural range 1 to 2 := 1;
        TX_TRIES  : natural range 1 to 15 := 8;
        CNT_W     : natural range 1 to 8 := 8;
        KNOCK_MAP : boolean := true;
        KNOCK_INFO : boolean := true;
        T_PKT     : natural := 32768;
        HW_CHANS  : std_logic_vector(15 downto 0) := (others => '0'));  -- kbus_regs: channels served by hardware
    port (
        -- CPU
        cclk  : in  std_logic;
        crst  : in  std_logic;
        stb   : in  std_logic;
        we    : in  std_logic;
        win   : in  std_logic;
        adr   : in  std_logic_vector(3 downto 0);
        dat_i : in  std_logic_vector(31 downto 0);
        dat_o : out std_logic_vector(31 downto 0);
        ack   : out std_logic;
        irq   : out std_logic;
        -- the hardware consumer of HW_CHANS packets (kbus_regs)
        hw_pkt   : out std_logic;
        hw_hdr   : out std_logic_vector(31 downto 0);
        hw_raddr : in  std_logic_vector(7 downto 0) := (others => '0');
        hw_q     : out std_logic_vector(31 downto 0);
        hw_free  : in  std_logic := '0';
        -- bus clock
        bclk_i : in  std_logic := '0';                   -- card: BCLK from the pin
        bclk_o : out std_logic;                          -- SYNC2X: BCLK to the pin
        ce_r_o : out std_logic;                          -- SYNC2X: '1' in the cclk cycle that raises BCLK
        -- bus pins
        bd_i    : in  std_logic_vector(7 downto 0);
        bd_o    : out std_logic_vector(7 downto 0);
        own_oe  : out std_logic;
        frame_i : in  std_logic;
        frame_o : out std_logic;
        vld_i   : in  std_logic;
        vld_o   : out std_logic;
        rdy_i   : in  std_logic;
        rdy_o   : out std_logic;
        rdy_oe  : out std_logic;
        req_o   : out std_logic;                         -- not MASTER: this node's REQ#
        gnt_i   : in  std_logic := '1';                  -- not MASTER: this node's GNT#
        arb_req_n : in  std_logic_vector(N_NODES - 1 downto 0) := (others => '1');
        arb_gnt_n : out std_logic_vector(N_NODES - 1 downto 0);
        dbg_tstate : out std_logic_vector(3 downto 0);
        dbg_rstate : out std_logic_vector(2 downto 0));
end kbus_node;

architecture rtl of kbus_node is
    signal eclk, ph, ce_r, ce_f, brst : std_logic := '0';
    signal dcnt : integer range 0 to BCLK_DIV - 1 := 0;
    signal rs1, rs2 : std_logic := '1';
    signal tx_valid, tx_ready, tx_cancel, tx_idle, tx_done : std_logic;
    signal tx_data, rx_hdr, rx_data : std_logic_vector(31 downto 0);
    signal tx_result : std_logic_vector(1 downto 0);
    signal tx_why    : std_logic_vector(3 downto 0);
    signal tx_wleft  : std_logic_vector(7 downto 0);
    signal q_src  : std_logic_vector(3 downto 0);
    signal q_chan, q_len : std_logic_vector(7 downto 0);
    signal rx_free : std_logic;
    signal q_ok, rx_sop, rx_valid, rx_ready, rx_done, rx_ok, knock : std_logic;
    signal ev_crc, ev_rxabort, ev_overrun : std_logic;
    signal e_req, e_gnt : std_logic;
    signal req_v, gnt_v : std_logic_vector(N_NODES - 1 downto 0);
    signal bce : std_logic;
begin
    -- clocks: either the bus clock is made here, or it comes in
    eclk <= cclk when SYNC2X else bclk_i;
    process (cclk)
    begin
        if rising_edge(cclk) then
            if dcnt = BCLK_DIV - 1 then
                dcnt <= 0;
                ph   <= not ph;
            else
                dcnt <= dcnt + 1;
            end if;
        end if;
    end process;
    bclk_o <= ph;
    ce_r <= '1' when ph = '0' and dcnt = BCLK_DIV - 1 else '0';   -- the next cclk edge raises BCLK
    ce_f <= '1' when ph = '1' and dcnt = BCLK_DIV - 1 else '0';   --   ... lowers it
    ce_r_o <= ce_r;
    bce  <= ce_r when SYNC2X else '1';

    -- the bus side's reset: crst brought into its clock domain
    process (eclk)
    begin
        if rising_edge(eclk) then
            rs1 <= crst;
            rs2 <= rs1;
        end if;
    end process;
    brst <= crst when SYNC2X else rs2;

    engine : entity work.kbus_engine
        generic map (NODE_ID => NODE_ID, SYNC2X => SYNC2X)
        port map (
            clk => eclk, ce_r => ce_r, ce_f => ce_f, rst => brst,
            bd_i => bd_i, bd_o => bd_o, own_oe => own_oe,
            frame_i => frame_i, frame_o => frame_o, vld_i => vld_i, vld_o => vld_o,
            rdy_i => rdy_i, rdy_o => rdy_o, rdy_oe => rdy_oe,
            req_o => e_req, gnt_i => e_gnt,
            tx_valid => tx_valid, tx_data => tx_data, tx_ready => tx_ready,
            tx_cancel => tx_cancel, tx_idle => tx_idle,
            tx_done => tx_done, tx_result => tx_result, tx_why => tx_why, tx_wleft => tx_wleft,
            rx_q_valid => open, rx_q_src => q_src, rx_q_chan => q_chan, rx_q_len => q_len,
            rx_q_ok => q_ok, rx_free => rx_free,
            rx_sop => rx_sop, rx_hdr => rx_hdr, rx_valid => rx_valid, rx_data => rx_data,
            rx_ready => rx_ready, rx_done => rx_done, rx_ok => rx_ok,
            knock => knock,
            ev_crc => ev_crc, ev_rxabort => ev_rxabort, ev_overrun => ev_overrun,
            dbg_tstate => dbg_tstate, dbg_rstate => dbg_rstate);

    regs : entity work.kbus_regs
        generic map (NODE_ID => NODE_ID, MASTER => MASTER,
                     TX_BUF_AW => TX_BUF_AW, RX_BUF_AW => RX_BUF_AW,
                     ASYNC => not SYNC2X, RD_LAT => RD_LAT, TX_TRIES => TX_TRIES,
                     CNT_W => CNT_W, KNOCK_MAP => KNOCK_MAP, KNOCK_INFO => KNOCK_INFO,
                     HW_CHANS => HW_CHANS)
        port map (
            cclk => cclk, crst => crst, stb => stb, we => we, win => win, adr => adr,
            dat_i => dat_i, dat_o => dat_o, ack => ack, irq => irq,
            hw_pkt => hw_pkt, hw_hdr => hw_hdr, hw_raddr => hw_raddr, hw_q => hw_q, hw_free => hw_free,
            bclk => eclk, bce => bce, brst => brst,
            tx_valid => tx_valid, tx_data => tx_data, tx_ready => tx_ready,
            tx_cancel => tx_cancel, tx_idle => tx_idle,
            tx_done => tx_done, tx_result => tx_result, tx_why => tx_why, tx_wleft => tx_wleft,
            rx_q_src => q_src, rx_q_chan => q_chan, rx_q_len => q_len, rx_q_ok => q_ok,
            rx_free => rx_free,
            rx_sop => rx_sop, rx_hdr => rx_hdr, rx_valid => rx_valid, rx_data => rx_data,
            rx_ready => rx_ready, rx_done => rx_done, rx_ok => rx_ok,
            knock => knock,
            ev_crc => ev_crc, ev_rxabort => ev_rxabort, ev_overrun => ev_overrun);

    -- arbitration: through the pins, or inside when this node is the master
    gen_slave : if not MASTER generate
        req_o <= e_req;
        e_gnt <= gnt_i;
        arb_gnt_n <= (others => '1');
    end generate;

    gen_master : if MASTER generate
        req_o <= '1';
        process (arb_req_n, e_req)
        begin
            req_v <= arb_req_n;
            req_v(NODE_ID) <= e_req;
        end process;
        e_gnt <= gnt_v(NODE_ID);
        arb_gnt_n <= gnt_v;
        arbiter : entity work.kbus_arbiter
            generic map (N => N_NODES, SYNC2X => SYNC2X, T_PKT => T_PKT)
            port map (clk => eclk, ce_r => ce_r, ce_f => ce_f, rst => brst,
                      req_n => req_v, frame_i => frame_i, gnt_n => gnt_v, ev_revoke => open);
    end generate;
end rtl;
