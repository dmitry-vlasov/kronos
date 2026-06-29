library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Testbench for DirectUARTtoLCD module

entity tb_direct_uart is
end tb_direct_uart;

architecture Behavioral of tb_direct_uart is
    constant clk_period : time := 37.04 ns;  -- 27 MHz

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Wishbone signals
    signal wb_cyc : std_logic := '0';
    signal wb_stb : std_logic := '0';
    signal wb_we  : std_logic := '0';
    signal wb_adr : std_logic_vector(18 downto 0) := (others => '0');
    signal wb_dat : std_logic_vector(7 downto 0) := (others => '0');
    signal wb_ack : std_logic := '0';

    -- LCD output
    signal text_data : std_logic_vector(7 downto 0);
    signal text_wr   : std_logic;
    signal text_addr : std_logic_vector(9 downto 0);

    -- UART address constant
    -- 0x7F000 = 520192 = "1111111000000000000" (19 bits)
    -- (Verified from reference DigilentSpartan3StarterBoard.vhdl)
    constant UART_ADDR : std_logic_vector(18 downto 0) := "1111111000000000000";  -- 0x7F000

    -- Track received characters
    signal char_count : integer := 0;

begin
    -- Clock generation
    clk <= not clk after clk_period / 2;

    -- Device under test
    dut : entity work.DirectUARTtoLCD
        port map (
            clk_i     => clk,
            rst_i     => rst,
            wb_cyc    => wb_cyc,
            wb_stb    => wb_stb,
            wb_we     => wb_we,
            wb_adr    => wb_adr,
            wb_dat    => wb_dat,
            wb_ack    => wb_ack,
            text_data => text_data,
            text_wr   => text_wr,
            text_addr => text_addr
        );

    -- Monitor LCD writes
    monitor : process(clk)
    begin
        if rising_edge(clk) then
            if text_wr = '1' then
                char_count <= char_count + 1;
                if text_data >= X"20" and text_data <= X"7E" then
                    report "LCD Write #" & integer'image(char_count) &
                           ": addr=" & integer'image(to_integer(unsigned(text_addr))) &
                           " char='" & character'val(to_integer(unsigned(text_data))) & "'" &
                           " (0x" & integer'image(to_integer(unsigned(text_data))) & ")"
                        severity note;
                else
                    report "LCD Write #" & integer'image(char_count) &
                           ": addr=" & integer'image(to_integer(unsigned(text_addr))) &
                           " data=0x" & integer'image(to_integer(unsigned(text_data)))
                        severity note;
                end if;
            end if;
        end if;
    end process;

    -- Stimulus process
    stim : process
        -- Procedure to write a byte to UART address
        procedure uart_write(data : std_logic_vector(7 downto 0)) is
        begin
            wait until rising_edge(clk);
            wb_cyc <= '1';
            wb_stb <= '1';
            wb_we <= '1';
            wb_adr <= UART_ADDR;
            wb_dat <= data;
            report "Wishbone write: addr=" & integer'image(to_integer(unsigned(UART_ADDR))) &
                   " data=0x" & integer'image(to_integer(unsigned(data))) severity note;
            wait until rising_edge(clk);
            wb_ack <= '1';
            wait until rising_edge(clk);
            wb_cyc <= '0';
            wb_stb <= '0';
            wb_we <= '0';
            wb_ack <= '0';
            -- Wait for processing
            wait for clk_period * 5;
        end procedure;

        -- Procedure to write a string
        procedure uart_write_string(s : string) is
        begin
            for i in s'range loop
                uart_write(std_logic_vector(to_unsigned(character'pos(s(i)), 8)));
            end loop;
        end procedure;

    begin
        -- Reset
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 100 ns;

        report "=== Starting DirectUARTtoLCD Test ===" severity note;

        -- Test 1: Write "Hello"
        report "Test 1: Writing 'Hello'" severity note;
        uart_write_string("Hello");

        wait for 1 us;

        -- Test 2: Write CR+LF (newline)
        report "Test 2: Writing CR+LF" severity note;
        uart_write(X"0D");  -- CR
        uart_write(X"0A");  -- LF

        wait for 1 us;

        -- Test 3: Write "World"
        report "Test 3: Writing 'World'" severity note;
        uart_write_string("World");

        wait for 1 us;

        -- Test 4: Test the boot message pattern
        report "Test 4: Writing boot message pattern" severity note;
        uart_write(X"0D");  -- CR
        uart_write(X"0D");  -- CR
        uart_write(X"47");  -- 'G'
        uart_write(X"30");  -- '0'
        uart_write(X"30");  -- '0'
        uart_write(X"30");  -- '0'

        wait for 1 us;

        report "=== Test Complete ===" severity note;
        report "Total characters written to LCD: " & integer'image(char_count) severity note;

        wait;
    end process;

end Behavioral;
