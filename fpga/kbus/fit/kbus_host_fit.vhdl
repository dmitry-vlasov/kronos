-- kbus_host_fit -- the host's bus node alone, as a top level, so that a synthesis
-- and fit for the EP1C12 tells what it costs BEFORE it is put into OneChipBook.vhdl
-- (which has ~760 LE and no M4K to spare). See fit_host.sh.
library ieee;
use ieee.std_logic_1164.all;

entity kbus_host_fit is
    generic (
        TX_BUF_AW : natural := 0;
        RX_BUF_AW : natural := 0);
    port (
        cclk, crst, stb, we, win : in std_logic;
        adr   : in  std_logic_vector(3 downto 0);
        dat_i : in  std_logic_vector(31 downto 0);
        dat_o : out std_logic_vector(31 downto 0);
        ack, irq, bclk_o : out std_logic;
        bd    : inout std_logic_vector(7 downto 0);
        frame_n, vld_n, rdy_n : inout std_logic;
        req_n : in  std_logic_vector(3 downto 1);
        gnt_n : out std_logic_vector(3 downto 1));
end kbus_host_fit;

architecture rtl of kbus_host_fit is
    signal bd_o : std_logic_vector(7 downto 0);
    signal own_oe, frame_o, vld_o, rdy_o, rdy_oe : std_logic;
    signal areq, agnt : std_logic_vector(3 downto 0);
begin
    areq <= req_n & '1';
    gnt_n <= agnt(3 downto 1);
    bd      <= bd_o    when own_oe = '1' else (others => 'Z');
    frame_n <= frame_o when own_oe = '1' else 'Z';
    vld_n   <= vld_o   when own_oe = '1' else 'Z';
    rdy_n   <= rdy_o   when rdy_oe = '1' else 'Z';

    node : entity work.kbus_node
        generic map (NODE_ID => 0, SYNC2X => true, MASTER => true, N_NODES => 4,
                     TX_BUF_AW => TX_BUF_AW, RX_BUF_AW => RX_BUF_AW,
                     CNT_W => 4, KNOCK_MAP => false, KNOCK_INFO => false, T_PKT => 0)
        port map (
            cclk => cclk, crst => crst, stb => stb, we => we, win => win, adr => adr,
            dat_i => dat_i, dat_o => dat_o, ack => ack, irq => irq,
            bclk_o => bclk_o,
            bd_i => bd, bd_o => bd_o, own_oe => own_oe,
            frame_i => frame_n, frame_o => frame_o, vld_i => vld_n, vld_o => vld_o,
            rdy_i => rdy_n, rdy_o => rdy_o, rdy_oe => rdy_oe,
            req_o => open, gnt_i => '1', arb_req_n => areq, arb_gnt_n => agnt,
            dbg_tstate => open, dbg_rstate => open);
end rtl;
