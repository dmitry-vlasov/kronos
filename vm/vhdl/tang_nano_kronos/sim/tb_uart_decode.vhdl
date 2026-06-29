library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity tb_uart_decode is
end tb_uart_decode;

architecture Behavioral of tb_uart_decode is
    constant clk_period : time := 37.04 ns;  -- 27 MHz
    constant BAUD_RATE : integer := 57600;
    -- SerialPort uses 465 clock cycles per bit (15 * 31)
    constant BIT_PERIOD : time := 17223.6 ns;  -- 465 * 37.04 ns

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal uart_txd : std_logic := '1';

    -- Test with different sample offsets
    signal rx_text_data_228 : std_logic_vector(7 downto 0);
    signal rx_text_wr_228 : std_logic;
    signal rx_text_addr_228 : std_logic_vector(9 downto 0);

    signal rx_text_data_232 : std_logic_vector(7 downto 0);
    signal rx_text_wr_232 : std_logic;
    signal rx_text_addr_232 : std_logic_vector(9 downto 0);

    signal rx_text_data_235 : std_logic_vector(7 downto 0);
    signal rx_text_wr_235 : std_logic;
    signal rx_text_addr_235 : std_logic_vector(9 downto 0);

    -- Test data from actual bootloader output
    type test_data_type is array(0 to 10) of std_logic_vector(7 downto 0);
    constant test_data : test_data_type := (
        X"0D",  -- CR
        X"47",  -- 'G'
        X"30",  -- '0'
        X"30",  -- '0'
        X"30",  -- '0'
        X"30",  -- '0'
        X"30",  -- '0'
        X"30",  -- '0'
        X"35",  -- '5'
        X"30",  -- '0'
        X"20"   -- space
    );

    procedure send_uart_byte(
        signal txd : out std_logic;
        constant data : in std_logic_vector(7 downto 0)) is
    begin
        -- Start bit
        txd <= '0';
        wait for BIT_PERIOD;

        -- Data bits (LSB first)
        for i in 0 to 7 loop
            txd <= data(i);
            wait for BIT_PERIOD;
        end loop;

        -- Stop bit
        txd <= '1';
        wait for BIT_PERIOD;
    end procedure;

begin

    clk_process : process
    begin
        clk <= '0';
        wait for clk_period/2;
        clk <= '1';
        wait for clk_period/2;
    end process;

    -- Test with SAMPLE_OFFSET = 228
    uart_rx_228 : entity work.UARTtoLCD
        generic map (SAMPLE_OFFSET => 228)
        port map (
            clk_i => clk, rst_i => rst, uart_txd => uart_txd,
            text_data => rx_text_data_228, text_wr => rx_text_wr_228,
            text_addr => rx_text_addr_228);

    -- Test with SAMPLE_OFFSET = 232
    uart_rx_232 : entity work.UARTtoLCD
        generic map (SAMPLE_OFFSET => 232)
        port map (
            clk_i => clk, rst_i => rst, uart_txd => uart_txd,
            text_data => rx_text_data_232, text_wr => rx_text_wr_232,
            text_addr => rx_text_addr_232);

    -- Test with SAMPLE_OFFSET = 235
    uart_rx_235 : entity work.UARTtoLCD
        generic map (SAMPLE_OFFSET => 235)
        port map (
            clk_i => clk, rst_i => rst, uart_txd => uart_txd,
            text_data => rx_text_data_235, text_wr => rx_text_wr_235,
            text_addr => rx_text_addr_235);

    -- Monitor all receivers with hex formatting
    monitor : process(clk)
        variable hex_str : string(1 to 2);

        function to_hex_char(val : integer) return character is
        begin
            if val < 10 then
                return character'val(48 + val);  -- '0' to '9'
            else
                return character'val(55 + val);  -- 'A' to 'F'
            end if;
        end function;

        function byte_to_hex(val : std_logic_vector(7 downto 0)) return string is
            variable result : string(1 to 2);
            variable int_val : integer;
        begin
            int_val := conv_integer(unsigned(val));
            result(1) := to_hex_char(int_val / 16);
            result(2) := to_hex_char(int_val mod 16);
            return result;
        end function;
    begin
        if rising_edge(clk) then
            if rx_text_wr_228 = '1' then
                report "[228] Received: 0x" & byte_to_hex(rx_text_data_228) &
                       " (binary: " & integer'image(conv_integer(unsigned(rx_text_data_228(7 downto 4)))) &
                       " " & integer'image(conv_integer(unsigned(rx_text_data_228(3 downto 0)))) & ")" severity note;
            end if;
            if rx_text_wr_232 = '1' then
                report "[232] Received: 0x" & byte_to_hex(rx_text_data_232) &
                       " (binary: " & integer'image(conv_integer(unsigned(rx_text_data_232(7 downto 4)))) &
                       " " & integer'image(conv_integer(unsigned(rx_text_data_232(3 downto 0)))) & ")" severity note;
            end if;
            if rx_text_wr_235 = '1' then
                report "[235] Received: 0x" & byte_to_hex(rx_text_data_235) &
                       " (binary: " & integer'image(conv_integer(unsigned(rx_text_data_235(7 downto 4)))) &
                       " " & integer'image(conv_integer(unsigned(rx_text_data_235(3 downto 0)))) & ")" severity note;
            end if;
        end if;
    end process;

    -- Transmit test sequence
    stim_process : process
        function to_hex_char(val : integer) return character is
        begin
            if val < 10 then
                return character'val(48 + val);
            else
                return character'val(55 + val);
            end if;
        end function;
    begin
        rst <= '1';
        uart_txd <= '1';
        wait for 1 us;
        rst <= '0';
        wait for 1 us;

        report "=== Starting UART transmission test ===" severity note;
        report "Expected: 0D 47 30 30 30 30 30 30 35 30 20" severity note;

        -- Send test data
        for i in 0 to 10 loop
            report "=== Sending byte " & integer'image(i) & ": 0x" &
                   to_hex_char(conv_integer(unsigned(test_data(i))) / 16) &
                   to_hex_char(conv_integer(unsigned(test_data(i))) mod 16) &
                   " (binary: " &
                   integer'image(conv_integer(unsigned(test_data(i)(7 downto 4)))) & " " &
                   integer'image(conv_integer(unsigned(test_data(i)(3 downto 0)))) & ")" severity note;
            send_uart_byte(uart_txd, test_data(i));
            wait for 100 us;  -- Gap between characters
        end loop;

        wait for 500 us;
        report "=== Test completed ===" severity note;
        wait;
    end process;

end Behavioral;
