library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- The DL11's receive FIFO (RX_FIFO_DEPTH > 1), as the ESP-01S link uses it.
--
-- What must hold, against the failure it guards:
--   1. DEPTH bytes sent back to back with NO reads all come out, in order --
--      the single register would have kept only the last one.
--   2. The byte the CPU reads is the one it saw during the strobe: the pop
--      lands AFTER the bus sample cycle (io_ack), never on the strobe itself.
--   3. Byte DEPTH+1..N with the FIFO full are dropped and COUNTED (rx_ovr),
--      the high-water mark says DEPTH, and neither counter moves on a read.
--   4. Clearing resets the counters, not the FIFO contents.
--   5. rx_avail (RCSR bit 7) tracks "not empty", so the OS's ISR can drain
--      with a `while RCSR.7` loop.
--
--   ghdl -a $STD ../src/dl11_console.vhdl tb_dl11_fifo.vhdl
--   ghdl -e $STD tb_dl11_fifo && ghdl -r $STD tb_dl11_fifo

entity tb_dl11_fifo is
end tb_dl11_fifo;

architecture sim of tb_dl11_fifo is
    constant PERIOD   : time := 38.8 ns;           -- 25.77 MHz
    constant BAUD_DIV : integer := 224;            -- /115200
    constant BIT_T    : time := PERIOD * BAUD_DIV;
    constant DEPTH    : integer := 16;

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;

    signal reg_adr   : std_logic_vector(1 downto 0) := "00";
    signal reg_dat_i : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_dat_o : std_logic_vector(31 downto 0);
    signal reg_stb, reg_we : std_logic := '0';
    signal rxd : std_logic := '1';
    signal rx_irq, tx_irq, txd : std_logic;
    signal ovr, hwm, fill : std_logic_vector(15 downto 0);
    signal stat_clr : std_logic := '0';
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    dut : entity work.dl11_console
        generic map (BAUD_DIV => BAUD_DIV, RX_FIFO_DEPTH => DEPTH)
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_dat_i,
                  reg_dat_o => reg_dat_o, reg_stb => reg_stb, reg_we => reg_we,
                  rx_irq => rx_irq, tx_irq => tx_irq,
                  uart_txd => txd, uart_rxd => rxd,
                  rx_ovr => ovr, rx_hwm => hwm, rx_fill => fill, stat_clr => stat_clr);

    stim : process
        procedure send(b : std_logic_vector(7 downto 0)) is
        begin
            rxd <= '0'; wait for BIT_T;
            for i in 0 to 7 loop rxd <= b(i); wait for BIT_T; end loop;
            rxd <= '1'; wait for BIT_T;                   -- stop; next start may follow at once
        end procedure;

        -- A Kronos I/O read: strobe for one cycle, then sample the data in the
        -- FOLLOWING cycle, as the CPU does when io_ack rises.
        procedure rd(a : std_logic_vector(1 downto 0); v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_adr <= a; reg_stb <= '1'; reg_we <= '0';
            wait until rising_edge(clk);
            reg_stb <= '0';
            wait for 1 ns;                                -- the ack cycle: what the CPU samples
            v := reg_dat_o;
            wait until rising_edge(clk);
        end procedure;

        procedure wr(a : std_logic_vector(1 downto 0); d : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_adr <= a; reg_dat_i <= d; reg_stb <= '1'; reg_we <= '1';
            wait until rising_edge(clk);
            reg_stb <= '0'; reg_we <= '0';
        end procedure;

        variable v : std_logic_vector(31 downto 0);
        variable n : integer;
    begin
        wait for PERIOD * 20;
        reset <= '0';
        wait for BIT_T * 2;
        assert unsigned(fill) = 0 and unsigned(ovr) = 0 and unsigned(hwm) = 0
            report "FAIL: counters not zero after reset" severity failure;

        -- ---- 1. fill the FIFO exactly, no reads
        for i in 1 to DEPTH loop send(std_logic_vector(to_unsigned(i, 8))); end loop;
        wait for BIT_T;
        assert unsigned(fill) = DEPTH
            report "FAIL: fill /= DEPTH after DEPTH bytes: " & integer'image(to_integer(unsigned(fill)))
            severity failure;
        assert unsigned(ovr) = 0 report "FAIL: overrun counted while there was room" severity failure;
        assert unsigned(hwm) = DEPTH report "FAIL: high-water mark /= DEPTH" severity failure;
        rd("00", v);
        assert v(7) = '1' report "FAIL: rx_avail low with a full FIFO" severity failure;
        report "OK: " & integer'image(DEPTH) & " bytes held, hwm=" & integer'image(DEPTH) & ", no overrun";

        -- ---- 3a. two more bytes must be dropped and counted, hwm unchanged
        send(x"AA"); send(x"BB");
        wait for BIT_T;
        assert unsigned(ovr) = 2
            report "FAIL: overrun count /= 2: " & integer'image(to_integer(unsigned(ovr))) severity failure;
        assert unsigned(fill) = DEPTH and unsigned(hwm) = DEPTH
            report "FAIL: fill/hwm moved on a dropped byte" severity failure;
        report "OK: 2 bytes over the top dropped and counted";

        -- ---- 1b/2. drain: each read returns the next byte IN ORDER, sampled
        --            in the ack cycle, and the dropped bytes never appear
        for i in 1 to DEPTH loop
            rd("01", v);
            assert v(7 downto 0) = std_logic_vector(to_unsigned(i, 8))
                report "FAIL: byte " & integer'image(i) & " read as " & integer'image(to_integer(unsigned(v(7 downto 0))))
                     & " -- order lost or the pop landed before the bus sample"
                severity failure;
        end loop;
        rd("00", v);
        assert v(7) = '0' report "FAIL: rx_avail still set after draining" severity failure;
        assert unsigned(fill) = 0 report "FAIL: fill /= 0 after draining" severity failure;
        assert unsigned(ovr) = 2 and unsigned(hwm) = DEPTH
            report "FAIL: reads changed the counters" severity failure;
        report "OK: drained in order, counters untouched by reads";

        -- ---- 5. interleaved: a byte arrives while another waits -> both delivered
        send(x"5A");
        rd("00", v); assert v(7) = '1' report "FAIL: avail after one byte" severity failure;
        send(x"A5");
        rd("01", v); assert v(7 downto 0) = x"5A" report "FAIL: first of two" severity failure;
        rd("01", v); assert v(7 downto 0) = x"A5" report "FAIL: second of two" severity failure;
        rd("00", v); assert v(7) = '0' report "FAIL: avail after two reads" severity failure;
        assert unsigned(hwm) = DEPTH report "FAIL: hwm changed by small traffic" severity failure;

        -- ---- 4. clear: counters to zero, a waiting byte survives
        send(x"C3");
        wait until rising_edge(clk); stat_clr <= '1'; wait until rising_edge(clk); stat_clr <= '0';
        wait until rising_edge(clk);                  -- clear lands
        wait until rising_edge(clk); wait for 1 ns;   -- hwm restarts from the fill
        assert unsigned(ovr) = 0 and unsigned(hwm) = 1
            report "FAIL: clear did not reset ovr/hwm (hwm restarts from the current fill)" severity failure;
        rd("01", v);
        assert v(7 downto 0) = x"C3" report "FAIL: clear lost a waiting byte" severity failure;
        report "OK: clear resets the counters and keeps the data";

        -- ---- an empty-FIFO read must not corrupt anything
        rd("01", v);
        assert unsigned(fill) = 0 report "FAIL: reading an empty FIFO changed fill" severity failure;
        send(x"11"); rd("01", v);
        assert v(7 downto 0) = x"11" report "FAIL: byte after an empty read" severity failure;

        report "*** PASS: DL11 rx FIFO -- holds DEPTH bytes in order, pops after the "
             & "bus sample, counts overruns and the high-water mark, clears cleanly ***";
        done <= true;
        wait;
    end process;
end sim;
