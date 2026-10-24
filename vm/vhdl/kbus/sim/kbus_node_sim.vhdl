-- kbus_node_sim -- one node of the bus as the testbench sees it (simulation only):
-- the real kbus_engine, a model of its pins and wires, a packet producer with
-- retry and back-off, and a consumer that checks every received word.
--
-- Wire model: outputs reach the shared wire D_OUT after the pin, the wire
-- reaches the engine D_IN later, and the node's clock arrives CLK_SKEW late.
-- A dead node (alive = '0') floats every pin and holds its engine in reset.
-- corrupt_bd / corrupt_rdy flip bits between the wire and the engine, which is
-- how the testbench damages a packet or an acknowledge on its way in.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_pkg.all;
use work.kbus_tb_pkg.all;

entity kbus_node_sim is
    generic (
        ID       : natural := 0;
        SYNC2X   : boolean := false;  -- this node makes BCLK itself from a 2x clock
        D_OUT    : time := 0 ns;
        D_IN     : time := 0 ns;
        CLK_SKEW : time := 0 ns;
        T_SU     : time := 4 ns;      -- inputs must be still this long before a rising edge
        T_H      : time := 2 ns);     --   ... and this long after it
    port (
        bclk_src : in    std_logic;
        clk2x    : in    std_logic := '0';   -- SYNC2X only: twice BCLK ...
        ph_r     : in    std_logic := '1';   --   ... '1' in the cycle that ends with BCLK rising
        ph_f     : in    std_logic := '1';   --   ... and with BCLK falling
        rst      : in    std_logic;
        clk_out  : out   std_logic;
        -- the shared wires
        bd       : inout std_logic_vector(7 downto 0);
        frame_w  : inout std_logic;
        vld_w    : inout std_logic;
        rdy_w    : inout std_logic;
        req_w    : out   std_logic;
        gnt_w    : in    std_logic;
        -- behaviour knobs
        alive          : in std_logic;
        armed          : in std_logic;
        prod_gap       : in integer;      -- idle cycles before each pushed word
        prod_stall_at  : in integer;      -- payload word index of one long stall (-1 = none)
        prod_stall_len : in integer;      --   ... first attempt only
        cons_delay     : in integer;      -- cycles a word waits before it is taken
        cons_stall_at  : in integer;      -- one long stall at this word index (-1 = none)
        cons_stall_len : in integer;      --   ... once, until the knob returns to 0
        corrupt_bd     : in std_logic_vector(7 downto 0);
        corrupt_rdy    : in std_logic;
        -- send command (c_go toggles)
        c_go     : in  std_logic;
        c_dst    : in  integer;
        c_chan   : in  integer;
        c_len    : in  integer;
        c_seq    : in  integer;
        c_max    : in  integer;
        c_burst  : in  integer;       -- > 1: that many packets back to back, no retries
        c_done_cnt : out integer;
        c_result   : out integer;
        c_attempts : out integer;
        -- what the node has seen
        n_rx_ok    : out integer;
        n_rx_bad   : out integer;
        n_rx_dup   : out integer;
        n_word_bad : out integer;
        n_sop      : out integer;
        n_knock    : out integer;
        k_src      : out integer;
        k_chan     : out integer;
        n_x        : out integer;
        n_crc      : out integer;
        n_rxabort  : out integer;
        n_overrun  : out integer;
        n_tviol    : out integer;     -- setup/hold violations at this node's inputs
        last_src   : out integer;
        last_len   : out integer;
        -- taps for the bus monitor
        o_own    : out std_logic;
        o_rdy_oe : out std_logic;
        o_tstate : out std_logic_vector(3 downto 0));
end kbus_node_sim;

architecture sim of kbus_node_sim is
    signal clk, nrst : std_logic := '0';
    signal eclk, ece : std_logic;                 -- the engine's clock and its enable
    signal q_src_i   : std_logic_vector(3 downto 0);
    signal q_chan_i  : std_logic_vector(7 downto 0);
    signal e_bd_i, e_bd_o, bd_in, bd_drv : std_logic_vector(7 downto 0);
    signal e_own, e_frame_o, e_vld_o, e_rdy_o, e_rdy_oe, e_req_o : std_logic;
    signal frame_in, vld_in, rdy_in, gnt_in, e_rdy_i : std_logic;
    signal frame_drv, vld_drv, rdy_drv, req_drv : std_logic;

    signal tx_valid, tx_ready, tx_done : std_logic := '0';
    signal tx_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_result : std_logic_vector(1 downto 0);
    signal q_src     : std_logic_vector(3 downto 0);
    signal q_chan    : std_logic_vector(7 downto 0);
    signal rx_sop, rx_valid, rx_ready, rx_done, rx_ok : std_logic;
    signal rx_hdr, rx_data : std_logic_vector(31 downto 0);
    signal knock, ev_crc, ev_rxabort, ev_overrun : std_logic;
    signal knock_src  : std_logic_vector(3 downto 0);
    signal knock_chan : std_logic_vector(7 downto 0);

    signal done_cnt : integer := 0;
    signal done_res : integer := 0;
    signal done_bad : integer := 0;
    signal t_rise   : time := 0 ns;
    signal bd_used  : boolean := false;
begin
    clk     <= transport bclk_src after CLK_SKEW;
    eclk    <= clk2x when SYNC2X else clk;
    ece     <= ph_r  when SYNC2X else '1';
    clk_out <= clk;
    nrst    <= rst or not alive;

    -- ---------------------------------------------------------------- pins and wires
    bd_drv    <= e_bd_o    when e_own = '1' and alive = '1'    else (others => 'Z');
    frame_drv <= e_frame_o when e_own = '1' and alive = '1'    else 'Z';
    vld_drv   <= e_vld_o   when e_own = '1' and alive = '1'    else 'Z';
    rdy_drv   <= e_rdy_o   when e_rdy_oe = '1' and alive = '1' else 'Z';
    req_drv   <= e_req_o   when alive = '1'                    else 'Z';
    bd      <= transport bd_drv    after D_OUT;
    frame_w <= transport frame_drv after D_OUT;
    vld_w   <= transport vld_drv   after D_OUT;
    rdy_w   <= transport rdy_drv   after D_OUT;
    req_w   <= transport req_drv   after D_OUT;

    bd_in    <= transport to_X01(bd)      after D_IN;
    frame_in <= transport to_X01(frame_w) after D_IN;
    vld_in   <= transport to_X01(vld_w)   after D_IN;
    rdy_in   <= transport to_X01(rdy_w)   after D_IN;
    gnt_in   <= transport to_X01(gnt_w)   after D_IN;
    e_bd_i   <= bd_in xor corrupt_bd;
    e_rdy_i  <= rdy_in xor corrupt_rdy;

    o_own    <= e_own and alive;
    o_rdy_oe <= e_rdy_oe and alive;

    engine : entity work.kbus_engine
        generic map (NODE_ID => ID, SYNC2X => SYNC2X)
        port map (
            clk => eclk, ce_r => ph_r, ce_f => ph_f, rst => nrst,
            bd_i => e_bd_i, bd_o => e_bd_o, own_oe => e_own,
            frame_i => frame_in, frame_o => e_frame_o,
            vld_i => vld_in, vld_o => e_vld_o,
            rdy_i => e_rdy_i, rdy_o => e_rdy_o, rdy_oe => e_rdy_oe,
            req_o => e_req_o, gnt_i => gnt_in,
            tx_valid => tx_valid, tx_data => tx_data, tx_ready => tx_ready,
            tx_cancel => '0', tx_idle => open,
            tx_done => tx_done, tx_result => tx_result,
            rx_q_valid => open, rx_q_src => q_src_i, rx_q_chan => q_chan_i, rx_q_len => open,
            rx_q_ok => armed,
            rx_sop => rx_sop, rx_hdr => rx_hdr,
            rx_valid => rx_valid, rx_data => rx_data, rx_ready => rx_ready,
            rx_done => rx_done, rx_ok => rx_ok,
            knock => knock,
            ev_crc => ev_crc, ev_rxabort => ev_rxabort, ev_overrun => ev_overrun,
            dbg_tstate => o_tstate, dbg_rstate => open);
    knock_src  <= q_src_i;
    knock_chan <= q_chan_i;

    -- ---------------------------------------------------------------- bookkeeping
    process (eclk)
        variable v_knock, v_x, v_crc, v_abort, v_over : integer := 0;
    begin
        if rising_edge(eclk) and ece = '1' then
            if tx_done = '1' then
                done_cnt <= done_cnt + 1;
                done_res <= to_integer(unsigned(tx_result));
                if tx_result /= TXR_OK then
                    done_bad <= done_bad + 1;
                end if;
            end if;
            if knock = '1' then
                v_knock := v_knock + 1;
                k_src  <= to_integer(unsigned(knock_src));
                k_chan <= to_integer(unsigned(knock_chan));
            end if;
            if ev_crc = '1'     then v_crc   := v_crc + 1;   end if;
            if ev_rxabort = '1' then v_abort := v_abort + 1; end if;
            if ev_overrun = '1' then v_over  := v_over + 1;  end if;
            -- an X on a sampled line means two drivers fought, or nobody drove it
            if alive = '1' and rst = '0' then
                if is_x(frame_in) or is_x(vld_in) or is_x(rdy_in) or is_x(gnt_in) then
                    v_x := v_x + 1;
                elsif frame_in = '0' and vld_in = '0' and is_x(bd_in) then
                    v_x := v_x + 1;
                end if;
            end if;
            n_knock <= v_knock; n_x <= v_x; n_crc <= v_crc;
            n_rxabort <= v_abort; n_overrun <= v_over;
        end if;
    end process;

    -- ---------------------------------------------------------------- setup / hold
    -- A simulator samples a changing line without complaint; silicon does not.
    -- So the bench itself polices the window around every sampling edge.
    timing : process (eclk, frame_in, vld_in, rdy_in, gnt_in, bd_in)
        variable v : integer := 0;
    begin
        if alive = '1' and rst = '0' and now > 1 ns then
            if rising_edge(eclk) and ece = '1' then
                t_rise  <= now;
                bd_used <= (frame_in = '0' and vld_in = '0');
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
        n_tviol <= v;
    end process;

    -- ---------------------------------------------------------------- producer
    producer : process
        variable attempt : integer;
        variable res     : integer;
        variable dc      : integer;
        variable backoff : integer;
        variable waited  : integer;
        variable ncmd    : integer := 0;

        procedure push(w : std_logic_vector(31 downto 0)) is
        begin
            tx_data  <= w;
            tx_valid <= '1';
            loop
                wait until rising_edge(eclk) and ece = '1';
                exit when tx_ready = '1';
            end loop;
            tx_valid <= '0';
        end procedure;
    begin
        tx_valid   <= '0';
        c_done_cnt <= 0;
        c_result   <= 0;
        c_attempts <= 0;
        loop
            wait on c_go;
            attempt := 0;
            if c_burst > 1 then                         -- back to back, no retries
                attempt := 1;
                dc := done_cnt;
                waited := done_bad;
                for k in 0 to c_burst - 1 loop
                    push(mk_hdr(c_dst, ID, c_chan, c_len, c_seq + k));
                    for i in 0 to c_len - 1 loop
                        push(payload_word(ID, c_seq + k, c_chan, i));
                    end loop;
                end loop;
                backoff := 0;
                while done_cnt < dc + c_burst and backoff < 200000 loop
                    wait until rising_edge(eclk) and ece = '1';
                    backoff := backoff + 1;
                end loop;
                if done_cnt < dc + c_burst then
                    res := R_TIMEOUT;
                elsif done_bad /= waited then
                    res := R_NAK;
                else
                    res := R_OK;
                end if;
            else
            loop
                attempt := attempt + 1;
                dc := done_cnt;
                push(mk_hdr(c_dst, ID, c_chan, c_len, c_seq));
                for i in 0 to c_len - 1 loop
                    for g in 1 to prod_gap loop
                        wait until rising_edge(eclk) and ece = '1';
                    end loop;
                    if attempt = 1 and i = prod_stall_at then
                        for g in 1 to prod_stall_len loop
                            wait until rising_edge(eclk) and ece = '1';
                        end loop;
                    end if;
                    push(payload_word(ID, c_seq, c_chan, i));
                end loop;
                waited := 0;
                while done_cnt = dc and waited < 60000 loop
                    wait until rising_edge(eclk) and ece = '1';
                    waited := waited + 1;
                end loop;
                if done_cnt = dc then
                    res := R_TIMEOUT;
                else
                    res := done_res;
                end if;
                exit when res = R_OK or res = R_TIMEOUT or attempt >= c_max;
                backoff := 16;                          -- 16, 32, ... capped at 4096 cycles
                for k in 2 to attempt loop
                    if backoff < 4096 then
                        backoff := backoff * 2;
                    end if;
                end loop;
                for g in 1 to backoff loop
                    wait until rising_edge(eclk) and ece = '1';
                end loop;
            end loop;
            end if;
            c_result   <= res;
            c_attempts <= attempt;
            ncmd := ncmd + 1;
            c_done_cnt <= ncmd;
            wait for 0 ns;
        end loop;
    end process;

    -- ---------------------------------------------------------------- consumer
    consumer : process (eclk)
        type seq_arr is array (0 to 15) of integer;
        variable last_seq : seq_arr := (others => -1);
        variable h_src, h_chan, h_len, h_seq : integer := 0;
        variable widx, mism : integer := 0;
        variable dcnt : integer := 0;
        variable v_ok, v_bad, v_dup, v_wbad, v_sop : integer := 0;
        variable stall_used : boolean := false;
        variable stall_left : integer := 0;
        variable take  : boolean;
    begin
        if rising_edge(eclk) and ece = '1' then
            if nrst = '1' then
                rx_ready <= '0';
                dcnt := 0;
            else
                if cons_stall_len = 0 then
                    stall_used := false;
                end if;
                take := (rx_valid = '1' and rx_ready = '1');

                if rx_sop = '1' then
                    h_src  := to_integer(unsigned(rx_hdr(3 downto 0)));
                    h_chan := to_integer(unsigned(rx_hdr(15 downto 8)));
                    h_len  := to_integer(unsigned(rx_hdr(23 downto 16)));
                    h_seq  := to_integer(unsigned(rx_hdr(27 downto 24)));
                    widx := 0; mism := 0;
                    v_sop := v_sop + 1;
                    assert to_integer(unsigned(rx_hdr(7 downto 4))) = ID
                        report "node accepted a packet that was not addressed to it" severity failure;
                end if;

                if take then
                    if rx_data /= payload_word(h_src, h_seq, h_chan, widx) then
                        mism := mism + 1;
                    end if;
                    widx := widx + 1;
                end if;

                if rx_done = '1' then
                    if rx_ok = '1' then
                        if mism /= 0 or widx /= h_len then
                            v_wbad := v_wbad + 1;       -- ACKed but wrong: the worst kind of bug
                        elsif last_seq(h_src) = h_seq then
                            v_dup := v_dup + 1;         -- a retry of something already taken
                        else
                            v_ok := v_ok + 1;
                            last_seq(h_src) := h_seq;
                            last_src <= h_src;
                            last_len <= h_len;
                        end if;
                    else
                        v_bad := v_bad + 1;
                    end if;
                end if;

                -- when to take the next word
                if stall_left > 0 then                  -- inside the one long stall
                    stall_left := stall_left - 1;
                    rx_ready <= '0';
                    dcnt := 0;
                elsif widx = cons_stall_at and cons_stall_len > 0 and not stall_used then
                    stall_used := true;
                    stall_left := cons_stall_len;
                    rx_ready <= '0';
                    dcnt := 0;
                elsif cons_delay = 0 then
                    rx_ready <= '1';
                    dcnt := 0;
                elsif rx_valid = '1' and not take then
                    if dcnt >= cons_delay - 1 then
                        rx_ready <= '1';
                        dcnt := 0;
                    else
                        rx_ready <= '0';
                        dcnt := dcnt + 1;
                    end if;
                else
                    rx_ready <= '0';
                    dcnt := 0;
                end if;

                n_rx_ok <= v_ok; n_rx_bad <= v_bad; n_rx_dup <= v_dup;
                n_word_bad <= v_wbad; n_sop <= v_sop;
            end if;
        end if;
    end process;
end sim;
