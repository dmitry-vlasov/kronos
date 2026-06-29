library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity tb_uart_test is
end tb_uart_test;

architecture Behavioral of tb_uart_test is
    -- Clock period
    constant clk_period : time := 37.04 ns;  -- 27 MHz

    -- Signals
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal uart_txd : std_logic := '1';

    -- UART transmitter signals
    signal tx_dat_i : std_logic_vector(7 downto 0) := X"00";
    signal tx_stb : std_logic := '0';
    signal tx_we : std_logic := '0';
    signal tx_ack : std_logic;

    -- UART receiver (UARTtoLCD) signals
    signal rx_text_data : std_logic_vector(7 downto 0);
    signal rx_text_wr : std_logic;
    signal rx_text_addr : std_logic_vector(9 downto 0);

    -- Test data
    type test_data_type is array(0 to 7) of std_logic_vector(7 downto 0);
    constant test_data : test_data_type := (
        X"4B",  -- K
        X"42",  -- B
        X"20",  -- space
        X"6D",  -- m
        X"65",  -- e
        X"6D",  -- m
        X"6F",  -- o
        X"72"   -- r
    );

begin

    -- Clock generation
    clk_process : process
    begin
        clk <= '0';
        wait for clk_period/2;
        clk <= '1';
        wait for clk_period/2;
    end process;

    -- SerialPort (UART transmitter)
    uart_tx : entity work.SerialPort
        generic map (
            clock_sp_rate => 27000000.0,
            baud_rate => 57600)
        port map (
            clk_i    => clk,
            rst_i    => rst,
            dat_i    => tx_dat_i,
            dat_o    => open,
            stb_i    => tx_stb,
            we_i     => tx_we,
            ack_o    => tx_ack,
            rx_int   => open,
            clock_sp => clk,
            TxD      => uart_txd,
            RxD      => '1');

    -- UARTtoLCD (UART receiver)
    uart_rx : entity work.UARTtoLCD
        port map (
            clk_i      => clk,
            rst_i      => rst,
            uart_txd   => uart_txd,
            text_data  => rx_text_data,
            text_wr    => rx_text_wr,
            text_addr  => rx_text_addr);

    -- Monitor received characters
    monitor_process : process(clk)
        variable char : character;
    begin
        if rising_edge(clk) then
            if rx_text_wr = '1' then
                char := character'val(conv_integer(unsigned(rx_text_data)));
                report "*** RECEIVED: '" & char & "' (0x" &
                       integer'image(conv_integer(unsigned(rx_text_data))) &
                       ") at position " & integer'image(conv_integer(unsigned(rx_text_addr)))
                       severity note;
            end if;
        end if;
    end process;

    -- Test stimulus
    stim_process : process
    begin
        -- Reset
        rst <= '1';
        tx_stb <= '0';
        tx_we <= '0';
        wait for 100 ns;
        rst <= '0';
        wait for 100 ns;

        -- Send test string "KB memor"
        report "=== Starting UART transmission test ===" severity note;

        for i in 0 to 7 loop
            -- Wait for UART to be ready
            wait for 1 us;

            -- Send character
            tx_dat_i <= test_data(i);
            tx_stb <= '1';
            tx_we <= '1';
            wait until tx_ack = '1';
            wait until rising_edge(clk);
            tx_stb <= '0';
            tx_we <= '0';

            report "*** SENT: '" & character'val(conv_integer(unsigned(test_data(i)))) &
                   "' (0x" & integer'image(conv_integer(unsigned(test_data(i)))) & ")"
                   severity note;

            -- Wait for transmission to complete (about 1ms at 57600 baud)
            wait for 200 us;
        end loop;

        -- Wait a bit more to see all received characters
        wait for 500 us;

        report "=== Test completed ===" severity note;
        wait;
    end process;

end Behavioral;
