library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- Single-pin UART beacon: drives ONLY PIN_3 (= DB9 #1 pin 3 = the console TXD)
-- with the repeating string "PIN3 OK 012345\r\n" at 57600 8N1. Every other pin
-- is left tri-stated, so there is no multi-transmitter crosstalk to alias -- the
-- probe reads clean text the moment it touches pin 3. LED1 blinks = alive.
entity uart_beacon is
    port (
        clk      : in  std_logic;                    -- PIN_28, 21.47727 MHz
        rst_n    : in  std_logic;                     -- PIN_153
        led      : out std_logic_vector(8 downto 0);
        uart_txd : out std_logic                      -- PIN_3 only
    );
end uart_beacon;

architecture rtl of uart_beacon is
    constant BAUD_DIV : integer := 8949;              -- 21.47727 MHz / 2400 (slow+robust)
    type msg_t is array(0 to 15) of std_logic_vector(7 downto 0);
    constant MSG : msg_t := (                         -- "PIN3 OK 012345\r\n"
        x"50", x"49", x"4E", x"33", x"20", x"4F", x"4B", x"20",
        x"30", x"31", x"32", x"33", x"34", x"35", x"0D", x"0A");
    signal hb   : std_logic_vector(24 downto 0) := (others => '0');
    signal bcnt : integer range 0 to BAUD_DIV-1 := 0;
    signal bidx : integer range 0 to 10 := 0;
    signal midx : integer range 0 to 15 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');
    signal txd  : std_logic := '1';
begin
    led(0) <= hb(23);                                 -- ~1.3 Hz heartbeat
    led(8 downto 1) <= (others => '0');
    uart_txd <= txd;                                  -- non-inverted, 2400 baud

    process (clk) begin
        if rising_edge(clk) then
            hb <= hb + 1;
            if rst_n = '0' then
                bcnt <= 0; bidx <= 0; midx <= 0; txd <= '1'; sh <= (others => '1');
            elsif bcnt = BAUD_DIV-1 then
                bcnt <= 0;
                if bidx = 0 then
                    sh   <= '1' & MSG(midx) & '0';    -- stop | data(LSB..MSB) | start
                    txd  <= '1';
                    bidx <= 10;
                    if midx = 15 then midx <= 0; else midx <= midx + 1; end if;
                else
                    txd  <= sh(0);
                    sh   <= '1' & sh(9 downto 1);
                    bidx <= bidx - 1;
                end if;
            else
                bcnt <= bcnt + 1;
            end if;
        end if;
    end process;
end rtl;
