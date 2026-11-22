-- con_rx -- the card's end of CON_TX: an 8N1 UART receiver for the host's console
-- byte stream (the DL11's own transmit line, 57600 baud, mirrored onto slot
-- contact 7). Runs in the pixel-clock domain so the console needs no further
-- crossing: `tog` flips once per byte and `byte` is stable until the next one,
-- which is ~174 us away. A frame with a bad stop bit is dropped.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity con_rx is
    generic (
        CLK_HZ : positive := 64800000;
        BAUD   : positive := 57600);
    port (
        clk   : in  std_logic;
        reset : in  std_logic;
        rxd   : in  std_logic;
        byte  : out std_logic_vector(7 downto 0);
        tog   : out std_logic);
end con_rx;

architecture rtl of con_rx is
    constant DIV  : positive := CLK_HZ / BAUD;          -- clocks per bit (1125)
    signal s1, s2, s3 : std_logic := '1';
    signal busy  : std_logic := '0';
    signal cnt   : integer range 0 to DIV - 1 := 0;
    signal bitn  : integer range 0 to 9 := 0;           -- 0 = start, 1..8 data, 9 = stop
    signal sh    : std_logic_vector(7 downto 0) := (others => '0');
    signal t     : std_logic := '0';
begin
    tog <= t;
    process (clk)
    begin
        if rising_edge(clk) then
            s1 <= rxd; s2 <= s1; s3 <= s2;
            if reset = '1' then
                busy <= '0'; t <= '0'; byte <= (others => '0');
            elsif busy = '0' then
                if s3 = '1' and s2 = '0' then            -- start edge
                    busy <= '1'; bitn <= 0; cnt <= DIV / 2;   -- sample mid-bit
                end if;
            elsif cnt /= 0 then
                cnt <= cnt - 1;
            else
                cnt <= DIV - 1;
                if bitn = 0 then
                    if s2 = '1' then busy <= '0'; end if;   -- a glitch, not a start bit
                    bitn <= 1;
                elsif bitn <= 8 then
                    sh <= s2 & sh(7 downto 1);              -- LSB first
                    bitn <= bitn + 1;
                else
                    busy <= '0';
                    if s2 = '1' then                         -- good stop bit
                        byte <= sh; t <= not t;
                    end if;
                end if;
            end if;
        end if;
    end process;
end rtl;
