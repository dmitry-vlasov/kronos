library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity UARTTestPattern is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;
        -- Wishbone master interface (to UART)
        dat_o       : out std_logic_vector(7 downto 0);
        stb_o       : out std_logic;
        we_o        : out std_logic;
        ack_i       : in std_logic
    );
end UARTTestPattern;

architecture Behavioral of UARTTestPattern is
    type STATE_TYPE is (IDLE, WAIT_DELAY, SEND_CHAR, WAIT_ACK);
    signal state : STATE_TYPE := IDLE;

    -- Test message: "TEST\n" (shorter for easier debugging)
    type message_type is array(0 to 5) of std_logic_vector(7 downto 0);
    constant test_message : message_type := (
        X"54",  -- 'T'
        X"45",  -- 'E'
        X"53",  -- 'S'
        X"54",  -- 'T'
        X"0A",  -- '\n' (newline)
        X"00"   -- End marker
    );

    signal char_index : integer range 0 to 31 := 0;
    signal delay_counter : integer range 0 to 5000000 := 0;  -- ~0.18 second delay at 27MHz (faster for testing)

begin

    process(clk_i, rst_i)
    begin
        if rst_i = '1' then
            state <= IDLE;
            char_index <= 0;
            delay_counter <= 0;
            dat_o <= X"00";
            stb_o <= '0';
            we_o <= '0';

        elsif rising_edge(clk_i) then
            case state is
                when IDLE =>
                    -- Start immediately (skip delay for testing)
                    stb_o <= '0';
                    we_o <= '0';
                    delay_counter <= 0;
                    char_index <= 0;
                    state <= SEND_CHAR;  -- Changed from WAIT_DELAY to SEND_CHAR for immediate start

                when WAIT_DELAY =>
                    -- Wait for delay period
                    stb_o <= '0';
                    we_o <= '0';
                    if delay_counter = 5000000 then
                        delay_counter <= 0;
                        char_index <= 0;
                        state <= SEND_CHAR;
                    else
                        delay_counter <= delay_counter + 1;
                    end if;

                when SEND_CHAR =>
                    -- Check if we've reached end of message
                    if test_message(char_index) = X"00" then
                        -- End of message, go back to delay
                        stb_o <= '0';
                        we_o <= '0';
                        char_index <= 0;
                        delay_counter <= 0;
                        state <= WAIT_DELAY;
                    else
                        -- Send current character
                        dat_o <= test_message(char_index);
                        stb_o <= '1';
                        we_o <= '1';
                        state <= WAIT_ACK;
                    end if;

                when WAIT_ACK =>
                    -- Wait for UART to acknowledge
                    if ack_i = '1' then
                        stb_o <= '0';
                        we_o <= '0';
                        char_index <= char_index + 1;
                        state <= SEND_CHAR;
                    end if;

            end case;
        end if;
    end process;

end Behavioral;
