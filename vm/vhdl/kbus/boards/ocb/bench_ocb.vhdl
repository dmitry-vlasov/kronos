-- bench_ocb -- the OneChipBook as bus MASTER with no Kronos on it: kbus_bench_top
-- (node 0: makes BCLK, holds the arbiter, exerciser + report) and nothing else.
-- The partner is the 20K on the internal-slot carrier running the `card1` bench.
--   clk      the board oscillator, 21.47727 MHz, used directly (no PLL)
--   BCLK     clk / (2 * BCLK_DIV): 10.7 MHz at 1, 1.07 MHz at 10
--   report   one line a second on the console DB9 (FPGA 3) at 57600, as the OS console
--   rst_n    the board RESET (FN+R, slot contact 15)
--   SW8      ON = receive only (switches are active low: OFF = '1')
--   LEDs     LED1 clk heartbeat, LED2 BCLK heartbeat, LED3 rx, LED4 tx,
--            LED5 STICKY something was wrong, LED6 STICKY a send was given up
library ieee;
use ieee.std_logic_1164.all;

entity bench_ocb is
    generic (
        BCLK_DIV : positive := 1;
        DST_MASK : std_logic_vector(15 downto 0) := x"0002";    -- node 1 only: the 20K
        REPORT_PERIOD : positive := 21477270);                  -- a line a second (sim: shorter)
    port (
        clk      : in    std_logic;
        rst_n    : in    std_logic;
        sw8      : in    std_logic;
        uart_txd : out   std_logic;
        led      : out   std_logic_vector(8 downto 0);
        xb_clk   : inout std_logic;
        xb_bd    : inout std_logic_vector(7 downto 0);
        xb_frame_n : inout std_logic;
        xb_vld_n : inout std_logic;
        xb_rdy_n : inout std_logic;
        xb_req_n : inout std_logic_vector(2 downto 1);
        xb_gnt_n : inout std_logic_vector(2 downto 1));
end bench_ocb;

architecture rtl of bench_ocb is
    constant CLK_HZ : positive := 21477270;
    signal rs : std_logic_vector(3 downto 0) := (others => '1');
    signal rst, run : std_logic;
    signal l : std_logic_vector(5 downto 0);
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                rs <= (others => '1');
            else
                rs <= rs(2 downto 0) & '0';
            end if;
        end if;
    end process;
    rst <= rs(3);
    run <= sw8;                                         -- OFF ('1') = send

    top : entity work.kbus_bench_top
        generic map (NODE_ID => 0, MASTER => true, BCLK_DIV => BCLK_DIV,
                     CLK_HZ => CLK_HZ, BAUD => 57600, GAP => 2000,
                     DST_MASK => DST_MASK, RD_LAT => 1, REPORT_PERIOD => REPORT_PERIOD)
        port map (clk => clk, rst => rst, run => run, uart_tx => uart_txd, led => l,
                  bclk => xb_clk, bd => xb_bd, frame_n => xb_frame_n, vld_n => xb_vld_n,
                  rdy_n => xb_rdy_n, req_n => xb_req_n, gnt_n => xb_gnt_n,
                  o_tx_ok => open, o_tx_fail => open, o_rx_ok => open, o_rx_bad => open,
                  o_rx_mis => open, o_rx_dup => open, o_misuse => open,
                  o_own => open, o_rdy_oe => open);
    led <= "000" & l;
end rtl;
