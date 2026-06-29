library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- UART Diagnostic Display
-- Shows raw UART writes and their hex values on LCD for debugging

entity UARTDiagnostic is
    port (
        clk_i       : in std_logic;
        rst_i       : in std_logic;

        -- Wishbone signals to monitor UART writes
        wb_cyc      : in std_logic;
        wb_stb      : in std_logic;
        wb_we       : in std_logic;
        wb_adr      : in std_logic_vector(18 downto 0);
        wb_dat      : in std_logic_vector(7 downto 0);
        wb_ack      : in std_logic;

        -- LCD text buffer interface
        text_data   : out std_logic_vector(7 downto 0);
        text_wr     : out std_logic;
        text_addr   : out std_logic_vector(9 downto 0)
    );
end UARTDiagnostic;

architecture Behaviour of UARTDiagnostic is
    signal char_count : integer range 0 to 479 := 0;
    signal write_pending : std_logic := '0';
    signal pending_char : std_logic_vector(7 downto 0);

    -- Convert nibble to hex ASCII
    function nibble_to_hex(nibble : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable result : std_logic_vector(7 downto 0);
    begin
        case nibble is
            when "0000" => result := X"30"; -- '0'
            when "0001" => result := X"31"; -- '1'
            when "0010" => result := X"32"; -- '2'
            when "0011" => result := X"33"; -- '3'
            when "0100" => result := X"34"; -- '4'
            when "0101" => result := X"35"; -- '5'
            when "0110" => result := X"36"; -- '6'
            when "0111" => result := X"37"; -- '7'
            when "1000" => result := X"38"; -- '8'
            when "1001" => result := X"39"; -- '9'
            when "1010" => result := X"41"; -- 'A'
            when "1011" => result := X"42"; -- 'B'
            when "1100" => result := X"43"; -- 'C'
            when "1101" => result := X"44"; -- 'D'
            when "1110" => result := X"45"; -- 'E'
            when "1111" => result := X"46"; -- 'F'
            when others => result := X"3F"; -- '?'
        end case;
        return result;
    end function;

begin

    process (clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                char_count <= 0;
                text_wr <= '0';
                write_pending <= '0';

            else
                -- Detect ANY write in the peripheral range (0x7E000 and above)
                -- This will show us what the bootloader is actually accessing
                if wb_cyc = '1' and wb_stb = '1' and wb_we = '1' and
                   wb_adr(18 downto 12) = "1111111" then  -- 0x7E000 - 0x7FFFF range
                    write_pending <= '1';
                    pending_char <= wb_dat;

                elsif write_pending = '1' and char_count < 450 then
                    -- Write character as hex: "XX "
                    -- First hex digit (high nibble)
                    if char_count mod 3 = 0 then
                        text_data <= nibble_to_hex(pending_char(7 downto 4));
                        text_addr <= conv_std_logic_vector(char_count, 10);
                        text_wr <= '1';
                        char_count <= char_count + 1;

                    -- Second hex digit (low nibble)
                    elsif char_count mod 3 = 1 then
                        text_data <= nibble_to_hex(pending_char(3 downto 0));
                        text_addr <= conv_std_logic_vector(char_count, 10);
                        text_wr <= '1';
                        char_count <= char_count + 1;

                    -- Space
                    else
                        text_data <= X"20"; -- space
                        text_addr <= conv_std_logic_vector(char_count, 10);
                        text_wr <= '1';
                        char_count <= char_count + 1;
                        write_pending <= '0';
                    end if;

                else
                    text_wr <= '0';
                end if;
            end if;
        end if;
    end process;

end Behaviour;
