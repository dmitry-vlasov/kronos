library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- Hardware Text Scroller
-- Automatically scrolls the LCD text buffer vertically (upward)
-- Demonstrates terminal-like scrolling behavior
--
-- This module:
-- 1. Copies row 1 to row 0, row 2 to row 1, etc.
-- 2. Clears the last row (fills with spaces)
-- 3. Scrolls every ~2 seconds
--
entity TextScroller is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;
        enable      : in std_logic;  -- Enable scrolling

        -- Memory-mapped LCD text buffer interface
        scroll_addr : out std_logic_vector(9 downto 0);
        scroll_data : out std_logic_vector(7 downto 0);
        scroll_wr   : out std_logic
    );
end TextScroller;

architecture Behaviour of TextScroller is

    -- Scrolling state machine
    type scroll_state_type is (
        IDLE,
        INIT_MESSAGE,       -- Write initial scrolling message
        WAIT_DELAY,         -- Wait before next scroll
        READ_FIRST,         -- Read first character (will wrap to end)
        SHIFT_CHARS,        -- Shift characters left
        WRITE_LAST,         -- Write first char to last position
        DONE_SCROLL         -- Scroll complete, return to wait
    );
    signal state : scroll_state_type := INIT_MESSAGE;

    -- Delay counter for scroll speed (~0.5 seconds at 27 MHz)
    constant SCROLL_DELAY : integer := 13500000;  -- 0.5 seconds
    signal delay_counter : integer range 0 to SCROLL_DELAY := 0;

    -- Character shifting
    signal char_index : integer range 0 to 29 := 0;  -- Current position
    signal saved_char : std_logic_vector(7 downto 0);  -- First char to wrap around
    signal temp_char  : std_logic_vector(7 downto 0);  -- Character being shifted

    -- Initialization
    signal init_done : std_logic := '0';
    signal init_count : integer range 0 to 29 := 0;

    -- Initial scrolling message: ">> SCROLL TEST HELLO WORLD <<"
    type message_array is array(0 to 29) of std_logic_vector(7 downto 0);
    constant SCROLL_MESSAGE : message_array := (
        X"3E",  -- >
        X"3E",  -- >
        X"20",  -- space
        X"53",  -- S
        X"43",  -- C
        X"52",  -- R
        X"4F",  -- O
        X"4C",  -- L
        X"4C",  -- L
        X"20",  -- space
        X"54",  -- T
        X"45",  -- E
        X"53",  -- S
        X"54",  -- T
        X"20",  -- space
        X"48",  -- H
        X"45",  -- E
        X"4C",  -- L
        X"4C",  -- L
        X"4F",  -- O
        X"20",  -- space
        X"57",  -- W
        X"4F",  -- O
        X"52",  -- R
        X"4C",  -- L
        X"44",  -- D
        X"20",  -- space
        X"3C",  -- <
        X"3C",  -- <
        X"20"   -- space
    );

    -- Internal text buffer for row 0 (30 characters)
    type row_buffer_type is array(0 to 29) of std_logic_vector(7 downto 0);
    signal row_buffer : row_buffer_type := (others => X"20");

begin

    process (clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                state <= INIT_MESSAGE;
                delay_counter <= 0;
                char_index <= 0;
                saved_char <= X"20";
                scroll_wr <= '0';
                scroll_addr <= (others => '0');
                scroll_data <= X"20";
                init_done <= '0';
                init_count <= 0;
                row_buffer <= (others => X"20");

            else
                case state is

                    when INIT_MESSAGE =>
                        -- Write initial message to LCD and local buffer
                        if init_count < 30 then
                            row_buffer(init_count) <= SCROLL_MESSAGE(init_count);
                            scroll_addr <= conv_std_logic_vector(init_count, 10);
                            scroll_data <= SCROLL_MESSAGE(init_count);
                            scroll_wr <= '1';
                            init_count <= init_count + 1;
                        else
                            scroll_wr <= '0';
                            init_done <= '1';
                            state <= WAIT_DELAY;
                            delay_counter <= 0;
                        end if;

                    when WAIT_DELAY =>
                        scroll_wr <= '0';
                        if enable = '1' then
                            if delay_counter = SCROLL_DELAY then
                                delay_counter <= 0;
                                char_index <= 0;
                                state <= READ_FIRST;
                            else
                                delay_counter <= delay_counter + 1;
                            end if;
                        end if;

                    when READ_FIRST =>
                        -- Save first character to wrap around
                        saved_char <= row_buffer(0);
                        char_index <= 0;
                        scroll_wr <= '0';
                        state <= SHIFT_CHARS;

                    when SHIFT_CHARS =>
                        -- Shift characters left in both buffer and LCD
                        if char_index < 29 then
                            -- Read from position i+1, write to position i
                            row_buffer(char_index) <= row_buffer(char_index + 1);
                            scroll_addr <= conv_std_logic_vector(char_index, 10);
                            scroll_data <= row_buffer(char_index + 1);
                            scroll_wr <= '1';
                            char_index <= char_index + 1;
                        else
                            scroll_wr <= '0';
                            state <= WRITE_LAST;
                        end if;

                    when WRITE_LAST =>
                        -- Write saved first character to last position
                        row_buffer(29) <= saved_char;
                        scroll_addr <= conv_std_logic_vector(29, 10);
                        scroll_data <= saved_char;
                        scroll_wr <= '1';
                        state <= DONE_SCROLL;

                    when DONE_SCROLL =>
                        scroll_wr <= '0';
                        state <= WAIT_DELAY;
                        delay_counter <= 0;

                    when IDLE =>
                        scroll_wr <= '0';
                        if enable = '1' then
                            state <= WAIT_DELAY;
                        end if;

                end case;
            end if;
        end if;
    end process;

end Behaviour;
