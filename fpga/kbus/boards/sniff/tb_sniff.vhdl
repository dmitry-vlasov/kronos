-- tb_sniff -- the sniffer listening to the real host bench (bench_ocb) with nobody
-- else on the bus: every packet must read N=04 B=10 1x .. 0x, RDY=n.
library ieee;
use ieee.std_logic_1164.all;

entity tb_sniff is
end tb_sniff;

architecture sim of tb_sniff is
    signal clk0, clk1 : std_logic := '0';
    signal rstn : std_logic := '0';
    signal finished : boolean := false;
    signal bclk, fr, vl, rd, tx : std_logic;
    signal bd : std_logic_vector(7 downto 0);
    signal rq, gn : std_logic_vector(2 downto 1);
    signal line : string(1 to 70) := (others => ' ');
    signal nl : integer := 0;
begin
    clk0 <= not clk0 after 23280 ps when not finished else '0';
    clk1 <= not clk1 after 18518 ps when not finished else '0';
    bd <= (others => 'H'); fr <= 'H'; vl <= 'H'; rd <= 'H'; rq <= (others => 'H'); gn <= (others => 'H');
    host : entity work.bench_ocb
        generic map (BCLK_DIV => 1, REPORT_PERIOD => 21477270 / 100)
        port map (clk => clk0, rst_n => rstn, sw8 => '1', uart_txd => open, led => open,
                  xb_clk => bclk, xb_bd => bd, xb_frame_n => fr, xb_vld_n => vl, xb_rdy_n => rd,
                  xb_req_n => rq, xb_gnt_n => gn);
    dut : entity work.sniff_20k
        generic map (WIN => 27000000 / 100)
        port map (clk => clk1, bclk => bclk, bd => bd, frame_n => fr, vld_n => vl, rdy_n => rd,
                  req1_n => rq(1), gnt1_n => gn(1), uart_tx => tx);
    rx : process
        constant B : time := 1 sec / 115200;
        variable val : integer; variable buf : string(1 to 70); variable k : integer := 0;
    begin
        wait until falling_edge(tx);
        wait for B / 2; val := 0;
        for i in 0 to 7 loop wait for B; if tx = '1' then val := val + 2 ** i; end if; end loop;
        wait for B / 2;
        if val = 10 then line <= buf; nl <= nl + 1; k := 0;
        elsif val /= 13 and k < 70 then k := k + 1; buf(k) := character'val(val); end if;
    end process;
    main : process
    begin
        wait for 20 us; rstn <= '1';
        wait for 45 ms;
        report "line: " & line severity note;
        assert nl >= 2 report "*** FAIL: no lines" severity failure;
        assert line(14 to 17) = "N=04" and line(19 to 23) = "B=10 " and line(24) = '1' and line(30) = '0'
               and line(45 to 49) = "RDY=n"
            report "*** FAIL: the sniffer did not see a clean header" severity failure;
        report "*** PASS (sniffer)" severity note;
        finished <= true; wait;
    end process;
end sim;
