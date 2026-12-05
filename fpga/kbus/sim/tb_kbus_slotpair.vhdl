-- tb_kbus_slotpair -- the slot bench exactly as built: the OneChipBook as master
-- (bench_ocb: 21.47727 MHz, BCLK = clk / (2 * BCLK_DIV), sends to node 1 only,
-- report at 57600 on the console pin) and the 20K as card 1 (27 MHz, sends to
-- node 0 only; the card1 build with DST=0001). Two nodes on one set of wires,
-- nobody else -- in particular nobody answers for node 2. (Wire delay and clock
-- skew are the business of tb_kbus; this bench checks the configuration.)
-- Passes when both sides have sent and received with every error counter at
-- zero, and the host's report line on its UART says so.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_kbus_slotpair is
    generic (BCLK_DIV : positive := 1;
             RUN_T    : time := 35 ms);
end tb_kbus_slotpair;

architecture sim of tb_kbus_slotpair is
    signal clk0, clk1 : std_logic := '0';
    signal rstn0 : std_logic := '0';
    signal rst1 : std_logic := '1';
    signal finished : boolean := false;
    signal bclk : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal fr, vl, rd : std_logic;
    signal rq, gn : std_logic_vector(2 downto 1);
    signal uart0 : std_logic;
    signal tx_ok1, tx_fail1, rx_ok1, rx_bad1, rx_mis1, rx_dup1 : std_logic_vector(15 downto 0);
    signal mis1 : std_logic;
    signal led0 : std_logic_vector(8 downto 0);
    -- the host's report, decoded
    signal last_line : string(1 to 52) := (others => ' ');
    signal n_lines : integer := 0;
begin
    clk0 <= not clk0 after 23280 ps when not finished else '0';      -- 21.47727 MHz
    clk1 <= not clk1 after 18518 ps when not finished else '0';      -- 27 MHz

    bd <= (others => 'H'); fr <= 'H'; vl <= 'H'; rd <= 'H'; rq <= (others => 'H'); gn <= (others => 'H');

    host : entity work.bench_ocb
        generic map (BCLK_DIV => BCLK_DIV, REPORT_PERIOD => 21477270 / 100)
        port map (clk => clk0, rst_n => rstn0, sw8 => '1', uart_txd => uart0, led => led0,
                  xb_clk => bclk, xb_bd => bd, xb_frame_n => fr, xb_vld_n => vl,
                  xb_rdy_n => rd, xb_req_n => rq, xb_gnt_n => gn);

    card : entity work.kbus_bench_top
        generic map (NODE_ID => 1, MASTER => false, CLK_HZ => 27000000, BAUD => 115200,
                     GAP => 2000, DST_MASK => x"0001", RD_LAT => 1, REPORT_PERIOD => 27000000)
        port map (clk => clk1, rst => rst1, run => '1', uart_tx => open, led => open,
                  bclk => bclk, bd => bd, frame_n => fr, vld_n => vl, rdy_n => rd,
                  req_n => rq, gnt_n => gn,
                  o_tx_ok => tx_ok1, o_tx_fail => tx_fail1, o_rx_ok => rx_ok1, o_rx_bad => rx_bad1,
                  o_rx_mis => rx_mis1, o_rx_dup => rx_dup1, o_misuse => mis1,
                  o_own => open, o_rdy_oe => open);

    -- the host's UART at 57600
    rx : process
        constant B : time := 1 sec / 57600;
        variable v : integer;
        variable buf : string(1 to 52);
        variable n : integer := 0;
    begin
        wait until falling_edge(uart0);
        wait for B / 2;
        v := 0;
        for k in 0 to 7 loop
            wait for B;
            if uart0 = '1' then v := v + 2 ** k; end if;
        end loop;
        wait for B / 2;
        if v = 10 then
            last_line <= buf; n_lines <= n_lines + 1; n := 0;
        elsif v /= 13 and n < 52 then
            n := n + 1; buf(n) := character'val(v);
        end if;
    end process;

    main : process
        function u(v : std_logic_vector) return integer is
        begin
            return to_integer(unsigned(v));
        end function;
        -- 4 hex digits after the letter c in the host's line, as an integer
        function field(l : string; c : character) return integer is
            variable r, d : integer;
        begin
            for i in l'low + 1 to l'high loop
                if l(i) = c and l(i - 1) = ' ' and i + 4 <= l'high then   -- a field label, not a hex digit
                    r := 0;
                    for k in 1 to 4 loop
                        d := character'pos(l(i + k));
                        if d >= 65 then d := d - 55; else d := d - 48; end if;
                        r := r * 16 + d;
                    end loop;
                    return r;
                end if;
            end loop;
            return -1;
        end function;
    begin
        wait for 50 us; rstn0 <= '1';
        wait for 30 us; rst1 <= '0';
        wait for RUN_T;
        report "host:  " & last_line severity note;
        report "card:  T=" & integer'image(u(tx_ok1)) & " F=" & integer'image(u(tx_fail1))
               & " R=" & integer'image(u(rx_ok1)) & " B=" & integer'image(u(rx_bad1))
               & " M=" & integer'image(u(rx_mis1)) & " D=" & integer'image(u(rx_dup1)) severity note;
        assert n_lines >= 2 report "*** FAIL: no report lines from the host" severity failure;
        assert last_line(1 to 2) = "K0" report "*** FAIL: the host's line does not start K0" severity failure;
        assert field(last_line, 'T') > 20 and field(last_line, 'R') > 20
            report "*** FAIL: the host exchanged too little" severity failure;
        assert field(last_line, 'F') = 0 and field(last_line, 'B') = 0 and field(last_line, 'M') = 0
               and field(last_line, 'D') = 0 and last_line(51) = '0'
            report "*** FAIL: an error counter on the host is not zero" severity failure;
        assert u(tx_ok1) > 20 and u(rx_ok1) > 20 report "*** FAIL: the card exchanged too little" severity failure;
        assert u(tx_fail1) = 0 and u(rx_bad1) = 0 and u(rx_mis1) = 0 and u(rx_dup1) = 0 and mis1 = '0'
            report "*** FAIL: an error counter on the card is not zero" severity failure;
        report "*** PASS (slot pair, BCLK_DIV " & integer'image(BCLK_DIV) & ")" severity note;
        finished <= true;
        wait;
    end process;
end sim;
