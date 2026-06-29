library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- UART to LCD Text Display Bridge
-- Captures UART TX output and displays on LCD as text terminal
-- 30 columns x 16 rows

entity UARTtoLCD is
    generic (
        SAMPLE_OFFSET : integer := 235  -- Adjustable sample point (default 235 for 57600 baud)
    );
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;

        -- UART TX monitoring
        uart_txd    : in std_logic;

        -- LCD text buffer interface
        text_data   : out std_logic_vector(7 downto 0);
        text_wr     : out std_logic;
        text_addr   : out std_logic_vector(9 downto 0)
    );
end UARTtoLCD;

architecture Behaviour of UARTtoLCD is

    -- Text buffer cursor
    signal cursor_x : integer range 0 to 29 := 0;  -- 30 columns
    signal cursor_y : integer range 0 to 15 := 0;  -- 16 rows

    -- Startup message display
    signal startup_done : std_logic := '0';
    signal startup_cnt  : integer range 0 to 15 := 0;

    -- Scrolling state machine
    type scroll_state_type is (SCROLL_IDLE, SCROLL_COPY, SCROLL_CLEAR);
    signal scroll_state : scroll_state_type := SCROLL_IDLE;
    signal scroll_row : integer range 0 to 15 := 0;
    signal scroll_col : integer range 0 to 29 := 0;

    -- Internal text buffer for scrolling (stores all rows)
    type text_buffer_type is array(0 to 479) of std_logic_vector(7 downto 0);
    signal text_buffer : text_buffer_type := (others => X"20");

    -- UART RX state machine (sampling TX line)
    type uart_state_type is (IDLE, START_BIT, DATA_BITS, STOP_BIT);
    signal uart_state : uart_state_type;

    signal bit_count : integer range 0 to 7;
    signal shift_reg : std_logic_vector(7 downto 0);
    signal sample_cnt : integer range 0 to 699; -- Counter for bit timing (extended for first bit)

    signal char_received : std_logic;
    signal received_char : std_logic_vector(7 downto 0);

    -- Synchronize TXD
    signal uart_txd_sync : std_logic_vector(2 downto 0);

begin

    -- Synchronize UART TXD
    process (clk_i)
    begin
        if rising_edge(clk_i) then
            uart_txd_sync <= uart_txd_sync(1 downto 0) & uart_txd;
        end if;
    end process;

    -- UART receiver (samples TX line to capture output)
    -- Simple counter-based approach with 8x oversampling
    process (clk_i)
        variable sample_point : integer;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                uart_state <= IDLE;
                bit_count <= 0;
                sample_cnt <= 0;
                shift_reg <= (others => '0');
                char_received <= '0';

            else
                char_received <= '0';  -- Pulse

                case uart_state is
                    when IDLE =>
                        sample_cnt <= 0;
                        if uart_txd_sync(2) = '0' then  -- Start bit detected
                            uart_state <= START_BIT;
                            -- Use generic parameter for easy tuning
                            sample_cnt <= SAMPLE_OFFSET;
                            bit_count <= 0;
                        end if;

                    when START_BIT =>
                        if sample_cnt > 0 then
                            sample_cnt <= sample_cnt - 1;
                        else
                            -- Sample now at counter = 0
                            -- Verify start bit is still low
                            if uart_txd_sync(2) = '0' then
                                uart_state <= DATA_BITS;
                                -- Hardware testing: 453-464 give same result (H instead of G)
                                -- 452 is garbled, so we're at lower boundary. Try higher: 480
                                sample_cnt <= 200;
                            else
                                -- False start
                                uart_state <= IDLE;
                            end if;
                        end if;

                    when DATA_BITS =>
                        if sample_cnt > 0 then
                            sample_cnt <= sample_cnt - 1;
                        else
                            -- Sample data bit at counter = 0
                            shift_reg <= uart_txd_sync(2) & shift_reg(7 downto 1);

                            if bit_count = 7 then
                                uart_state <= STOP_BIT;
                                received_char <= uart_txd_sync(2) & shift_reg(7 downto 1);
                                sample_cnt <= 464;  -- Wait for stop bit
                            else
                                bit_count <= bit_count + 1;
                                sample_cnt <= 464;  -- Next data bit
                            end if;
                        end if;

                    when STOP_BIT =>
                        if sample_cnt > 0 then
                            sample_cnt <= sample_cnt - 1;
                        else
                            char_received <= '1';  -- Character complete
                            uart_state <= IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- Text buffer management
    process (clk_i)
        variable addr : integer range 0 to 479;
        type startup_msg_type is array(0 to 15) of std_logic_vector(7 downto 0);
        constant startup_msg : startup_msg_type := (
            X"4B",  -- K
            X"72",  -- r
            X"6F",  -- o
            X"6E",  -- n
            X"6F",  -- o
            X"73",  -- s
            X"20",  -- space
            X"43",  -- C
            X"50",  -- P
            X"55",  -- U
            X"20",  -- space
            X"52",  -- R
            X"65",  -- e
            X"61",  -- a
            X"64",  -- d
            X"79"   -- y
        );
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                cursor_x <= 0;
                cursor_y <= 0;
                text_wr <= '0';
                text_data <= X"20";  -- Space
                text_addr <= (others => '0');
                startup_done <= '0';
                startup_cnt <= 0;

            -- Display startup message DISABLED to see actual CPU output
            elsif startup_done = '0' then
                -- Skip startup message, go straight to waiting for UART
                startup_done <= '1';
                text_wr <= '0';
                cursor_x <= 0;
                cursor_y <= 0;  -- Start from first line

            elsif char_received = '1' then
                text_wr <= '1';

                case received_char is
                    when X"0A" =>  -- Newline (LF)
                        -- Move to next line
                        cursor_x <= 0;
                        if cursor_y = 15 then
                            -- Already at bottom, need to scroll
                            scroll_state <= SCROLL_COPY;
                            scroll_row <= 0;
                            scroll_col <= 0;
                            cursor_y <= 15;  -- Stay at bottom
                        else
                            cursor_y <= cursor_y + 1;
                        end if;
                        text_wr <= '0';  -- Don't write LF

                    when X"0D" =>  -- Carriage return (CR)
                        cursor_x <= 0;
                        text_wr <= '0';  -- Don't write CR

                    when X"08" =>  -- Backspace
                        if cursor_x > 0 then
                            cursor_x <= cursor_x - 1;
                            addr := cursor_y * 30 + (cursor_x - 1);
                            text_addr <= conv_std_logic_vector(addr, 10);
                            text_data <= X"20";  -- Erase with space
                        else
                            text_wr <= '0';
                        end if;

                    when others =>  -- Printable character
                        addr := cursor_y * 30 + cursor_x;
                        text_addr <= conv_std_logic_vector(addr, 10);
                        text_data <= received_char;

                        -- Update internal buffer
                        text_buffer(addr) <= received_char;

                        -- Advance cursor
                        if cursor_x = 29 then
                            cursor_x <= 0;
                            if cursor_y = 15 then
                                cursor_y <= 15;  -- Stay at bottom
                            else
                                cursor_y <= cursor_y + 1;
                            end if;
                        else
                            cursor_x <= cursor_x + 1;
                        end if;
                end case;

            -- Scrolling state machine
            elsif scroll_state /= SCROLL_IDLE then
                case scroll_state is
                    when SCROLL_COPY =>
                        -- Copy row (scroll_row + 1) to row (scroll_row)
                        if scroll_row < 15 then
                            addr := scroll_row * 30 + scroll_col;
                            text_addr <= conv_std_logic_vector(addr, 10);

                            -- Read from next row in internal buffer
                            text_data <= text_buffer((scroll_row + 1) * 30 + scroll_col);
                            text_wr <= '1';

                            -- Update internal buffer
                            text_buffer(addr) <= text_buffer((scroll_row + 1) * 30 + scroll_col);

                            -- Advance column
                            if scroll_col = 29 then
                                scroll_col <= 0;
                                scroll_row <= scroll_row + 1;
                            else
                                scroll_col <= scroll_col + 1;
                            end if;
                        else
                            -- Done copying, now clear last row
                            scroll_state <= SCROLL_CLEAR;
                            scroll_col <= 0;
                        end if;

                    when SCROLL_CLEAR =>
                        -- Clear last row (row 15)
                        addr := 15 * 30 + scroll_col;
                        text_addr <= conv_std_logic_vector(addr, 10);
                        text_data <= X"20";  -- Space
                        text_wr <= '1';

                        -- Update internal buffer
                        text_buffer(addr) <= X"20";

                        -- Advance column
                        if scroll_col = 29 then
                            scroll_state <= SCROLL_IDLE;
                            scroll_col <= 0;
                        else
                            scroll_col <= scroll_col + 1;
                        end if;

                    when others =>
                        scroll_state <= SCROLL_IDLE;
                        text_wr <= '0';
                end case;

            else
                text_wr <= '0';
            end if;
        end if;
    end process;

end Behaviour;
