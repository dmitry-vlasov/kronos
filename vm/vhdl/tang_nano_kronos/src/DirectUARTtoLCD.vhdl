library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Direct UART-to-LCD: Captures Wishbone writes to UART address and displays on LCD
-- Bypasses the SerialPort entirely - no baud rate timing issues!
-- Simple version without scrolling to minimize resource usage.

entity DirectUARTtoLCD is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;

        -- Wishbone bus snooping (directly monitors CPU writes)
        wb_cyc      : in std_logic;
        wb_stb      : in std_logic;
        wb_we       : in std_logic;
        wb_adr      : in std_logic_vector(18 downto 0);
        wb_dat      : in std_logic_vector(7 downto 0);  -- Low byte of data bus
        wb_ack      : in std_logic;

        -- LCD text buffer output
        text_data   : out std_logic_vector(7 downto 0);
        text_wr     : out std_logic;
        text_addr   : out std_logic_vector(9 downto 0)
    );
end DirectUARTtoLCD;

architecture Behaviour of DirectUARTtoLCD is
    -- Cursor position (30 columns x 16 rows = 480 characters)
    signal cursor_x : integer range 0 to 29 := 0;
    signal cursor_y : integer range 0 to 15 := 0;

    -- State machine for character processing
    type state_type is (IDLE, WRITE_CHAR);
    signal state : state_type := IDLE;

    -- Pending character to write
    signal pending_char : std_logic_vector(7 downto 0);

begin
    process(clk_i)
        variable addr : integer range 0 to 479;
        variable write_detected : std_logic;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                cursor_x <= 0;
                cursor_y <= 0;
                state <= IDLE;
                text_wr <= '0';
                text_data <= (others => '0');
                text_addr <= (others => '0');
                pending_char <= (others => '0');
            else
                text_wr <= '0';  -- Default: no write

                -- Detect write to UART address range (0x7F000-0x7F00F)
                -- Narrow range to avoid capturing disk (0x7F010+) and LCD buffer (0x7F800+)
                -- Top bits: wb_adr(18:4) = "111111100000000" means 0x7F000-0x7F00F
                write_detected := '0';
                if wb_cyc = '1' and wb_stb = '1' and wb_we = '1' and
                   wb_adr(18 downto 4) = "111111100000000" then
                    write_detected := '1';
                end if;

                case state is
                    when IDLE =>
                        if write_detected = '1' then
                            pending_char <= wb_dat;
                            state <= WRITE_CHAR;
                        end if;

                    when WRITE_CHAR =>
                        case pending_char is
                            when X"0A" =>  -- Line Feed (LF)
                                -- Move to next line, wrap at bottom
                                if cursor_y = 15 then
                                    cursor_y <= 0;  -- Wrap to top
                                else
                                    cursor_y <= cursor_y + 1;
                                end if;
                                state <= IDLE;

                            when X"0D" =>  -- Carriage Return (CR)
                                cursor_x <= 0;
                                state <= IDLE;

                            when X"08" =>  -- Backspace
                                if cursor_x > 0 then
                                    cursor_x <= cursor_x - 1;
                                    -- Erase character at new position
                                    addr := cursor_y * 30 + (cursor_x - 1);
                                    text_addr <= std_logic_vector(to_unsigned(addr, 10));
                                    text_data <= X"20";
                                    text_wr <= '1';
                                end if;
                                state <= IDLE;

                            when others =>  -- Printable character
                                -- Write character to LCD
                                addr := cursor_y * 30 + cursor_x;
                                text_addr <= std_logic_vector(to_unsigned(addr, 10));
                                text_data <= pending_char;
                                text_wr <= '1';

                                -- Advance cursor
                                if cursor_x = 29 then
                                    cursor_x <= 0;
                                    if cursor_y = 15 then
                                        cursor_y <= 0;  -- Wrap to top
                                    else
                                        cursor_y <= cursor_y + 1;
                                    end if;
                                else
                                    cursor_x <= cursor_x + 1;
                                end if;
                                state <= IDLE;
                        end case;
                end case;
            end if;
        end if;
    end process;

end Behaviour;
