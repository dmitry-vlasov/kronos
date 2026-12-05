-- kbus_regnode_sim -- a complete node for the register-level testbench (simulation
-- only): kbus_node (engine + registers, + arbiter and bus clock on the master),
-- the same wire model and setup/hold police as kbus_node_sim, and a CPU running
-- the driver (kbus_cpu_sim).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_tb_pkg.all;

entity kbus_regnode_sim is
    generic (
        ID        : natural := 0;
        MASTER    : boolean := false;         -- also: runs on clk2x and makes BCLK
        TX_BUF_AW : natural := 8;
        RX_BUF_AW : natural := 8;
        RD_LAT    : natural := 1;
        BCLK_DIV  : positive := 1;
        CPU_PERIOD : time := 40 ns;           -- a card's own CPU clock
        D_OUT     : time := 0 ns;
        D_IN      : time := 0 ns;
        CLK_SKEW  : time := 0 ns;
        T_SU      : time := 4 ns;
        T_H       : time := 2 ns);
    port (
        clk2x    : in    std_logic;           -- master: CPU clock = twice BCLK
        bclk_w   : in    std_logic;           -- card: BCLK from the wire
        bclk_gen : out   std_logic;           -- master: BCLK to the wire
        rst      : in    std_logic;
        halt     : in    std_logic;           -- stops the card's CPU clock so the run can end
        bd       : inout std_logic_vector(7 downto 0);
        frame_w  : inout std_logic;
        vld_w    : inout std_logic;
        rdy_w    : inout std_logic;
        req_w    : out   std_logic;
        gnt_w    : in    std_logic;
        areq_n   : in    std_logic_vector(NODES - 1 downto 0);
        agnt_n   : out   std_logic_vector(NODES - 1 downto 0);
        corrupt_bd : in  std_logic_vector(7 downto 0);
        rd_gap   : in integer;
        wr_gap   : in integer;
        use_irq  : in std_logic;
        hold     : in std_logic := '0';
        c_go     : in std_logic;
        c_op, c_dst, c_chan, c_len, c_seq, c_max : in integer;
        c_done_cnt, c_result, c_attempts, c_hwatt : out integer;
        n_rx_ok, n_rx_bad, n_rx_dup, n_word_bad, n_knocks : out integer;
        last_src, last_len : out integer;
        id_reg   : out std_logic_vector(31 downto 0);
        n_x, n_tviol : out integer;
        o_own, o_rdy_oe : out std_logic);
end kbus_regnode_sim;

architecture sim of kbus_regnode_sim is
    signal cclk, cclk_own, bclk_n, eclk, ece, ph, ce_r_m : std_logic := '0';
    signal stb, we, win, ack, irq : std_logic;
    signal adr : std_logic_vector(3 downto 0);
    signal cdat_o, cdat_i : std_logic_vector(31 downto 0);
    signal e_bd_i, e_bd_o, bd_in, bd_drv : std_logic_vector(7 downto 0);
    signal e_own, e_frame_o, e_vld_o, e_rdy_o, e_rdy_oe, e_req_o : std_logic;
    signal frame_in, vld_in, rdy_in, gnt_in : std_logic;
    signal frame_drv, vld_drv, rdy_drv : std_logic;
    signal t_rise  : time := 0 ns;
    signal bd_used : boolean := false;
begin
    cclk_own <= not cclk_own after CPU_PERIOD / 2 when halt = '0' else '0';
    cclk   <= clk2x when MASTER else cclk_own;
    bclk_n <= transport bclk_w after CLK_SKEW;
    bclk_gen <= ph;
    eclk   <= clk2x when MASTER else bclk_n;      -- when the engine samples ...
    ece    <= ce_r_m when MASTER else '1';        -- ... (for the police below)

    bd_drv    <= e_bd_o    when e_own = '1'    else (others => 'Z');
    frame_drv <= e_frame_o when e_own = '1'    else 'Z';
    vld_drv   <= e_vld_o   when e_own = '1'    else 'Z';
    rdy_drv   <= e_rdy_o   when e_rdy_oe = '1' else 'Z';
    bd      <= transport bd_drv    after D_OUT;
    frame_w <= transport frame_drv after D_OUT;
    vld_w   <= transport vld_drv   after D_OUT;
    rdy_w   <= transport rdy_drv   after D_OUT;
    req_w   <= transport e_req_o   after D_OUT;
    bd_in    <= transport to_X01(bd)      after D_IN;
    frame_in <= transport to_X01(frame_w) after D_IN;
    vld_in   <= transport to_X01(vld_w)   after D_IN;
    rdy_in   <= transport to_X01(rdy_w)   after D_IN;
    gnt_in   <= transport to_X01(gnt_w)   after D_IN;
    e_bd_i   <= bd_in xor corrupt_bd;
    o_own    <= e_own;
    o_rdy_oe <= e_rdy_oe;

    node : entity work.kbus_node
        generic map (NODE_ID => ID, SYNC2X => MASTER, MASTER => MASTER, BCLK_DIV => BCLK_DIV,
                     N_NODES => NODES,
                     TX_BUF_AW => TX_BUF_AW, RX_BUF_AW => RX_BUF_AW, RD_LAT => RD_LAT,
                     T_PKT => 8192)
        port map (
            cclk => cclk, crst => rst, stb => stb, we => we, win => win, adr => adr,
            dat_i => cdat_o, dat_o => cdat_i, ack => ack, irq => irq,
            bclk_i => bclk_n, bclk_o => ph, ce_r_o => ce_r_m,
            bd_i => e_bd_i, bd_o => e_bd_o, own_oe => e_own,
            frame_i => frame_in, frame_o => e_frame_o, vld_i => vld_in, vld_o => e_vld_o,
            rdy_i => rdy_in, rdy_o => e_rdy_o, rdy_oe => e_rdy_oe,
            req_o => e_req_o, gnt_i => gnt_in,
            arb_req_n => areq_n, arb_gnt_n => agnt_n,
            dbg_tstate => open, dbg_rstate => open);

    cpu : entity work.kbus_cpu_sim
        generic map (ID => ID)
        port map (
            cclk => cclk, crst => rst, stb => stb, we => we, win => win, adr => adr,
            dat_o => cdat_o, dat_i => cdat_i, ack => ack, irq => irq,
            rd_gap => rd_gap, wr_gap => wr_gap, use_irq => use_irq, hold => hold,
            c_go => c_go, c_op => c_op, c_dst => c_dst, c_chan => c_chan, c_len => c_len,
            c_seq => c_seq, c_max => c_max,
            c_done_cnt => c_done_cnt, c_result => c_result, c_attempts => c_attempts,
            c_hwatt => c_hwatt,
            n_rx_ok => n_rx_ok, n_rx_bad => n_rx_bad, n_rx_dup => n_rx_dup,
            n_word_bad => n_word_bad, n_knocks => n_knocks,
            last_src => last_src, last_len => last_len, id_reg => id_reg);

    -- undefined levels and setup/hold at this node's inputs (as in kbus_node_sim)
    police : process (eclk, frame_in, vld_in, rdy_in, gnt_in, bd_in)
        variable v, x : integer := 0;
    begin
        if rst = '0' and now > 1 ns then
            if rising_edge(eclk) and ece = '1' then
                t_rise  <= now;
                bd_used <= (frame_in = '0' and vld_in = '0');
                if is_x(frame_in) or is_x(vld_in) or is_x(rdy_in) or is_x(gnt_in) then
                    x := x + 1;
                elsif frame_in = '0' and vld_in = '0' and is_x(bd_in) then
                    x := x + 1;
                end if;
                if frame_in'last_event < T_SU or vld_in'last_event < T_SU
                   or rdy_in'last_event < T_SU or gnt_in'last_event < T_SU then
                    v := v + 1;
                elsif frame_in = '0' and vld_in = '0' and bd_in'last_event < T_SU then
                    v := v + 1;
                end if;
            end if;
            if (frame_in'event or vld_in'event or rdy_in'event or gnt_in'event)
               and now - t_rise < T_H and t_rise > 0 ns then
                v := v + 1;
            elsif bd_in'event and bd_used and now - t_rise < T_H then
                v := v + 1;
            end if;
        end if;
        n_tviol <= v; n_x <= x;
    end process;
end sim;
