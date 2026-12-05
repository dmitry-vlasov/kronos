-- beacon_rx -- one receiver for the OneChipBook's expansion_beacon (2400 8N1,
-- "Pddd\r\n" for ever on every slot line). Reports, per observation window:
--   good   a well-formed frame arrived; digits = its three decimal digits (BCD)
--   bad    bytes arrived that were not a beacon frame (noise, wrong rate, crosstalk)
--   edge   the line moved at all
--   level  the line as it is now
-- The window is the caller's: it reads the flags and pulses clear.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity beacon_rx is
    generic (BIT_CLKS : positive := 11250);          -- 27 MHz / 2400
    port (
        clk    : in  std_logic;
        rst    : in  std_logic;
        rx     : in  std_logic;
        clear  : in  std_logic;
        digits : out std_logic_vector(11 downto 0);
        good   : out std_logic;
        bad    : out std_logic;
        edge   : out std_logic;
        level  : out std_logic);
end beacon_rx;

architecture rtl of beacon_rx is
    type st_t is (S_IDLE, S_START, S_DATA, S_STOP);
    signal st   : st_t := S_IDLE;
    signal s1, s2, s3 : std_logic := '1';
    signal cnt  : integer range 0 to BIT_CLKS - 1 := 0;
    signal bitn : integer range 0 to 7 := 0;
    signal sh   : std_logic_vector(7 downto 0) := (others => '0');
    signal fidx : integer range 0 to 5 := 0;
    signal tmp  : std_logic_vector(11 downto 0) := (others => '0');
    signal good_r, bad_r, edge_r : std_logic := '0';
begin
    good <= good_r; bad <= bad_r; edge <= edge_r; level <= s2;

    process (clk)
        variable b : std_logic_vector(7 downto 0);
        variable byte_done : boolean;
    begin
        if rising_edge(clk) then
            s1 <= rx; s2 <= s1; s3 <= s2;
            byte_done := false;
            if rst = '1' then
                st <= S_IDLE; fidx <= 0;
                good_r <= '0'; bad_r <= '0'; edge_r <= '0';
            else
                if clear = '1' then
                    good_r <= '0'; bad_r <= '0'; edge_r <= '0';
                end if;
                if s2 /= s3 then
                    edge_r <= '1';
                end if;
                case st is
                    when S_IDLE =>
                        if s2 = '0' then                    -- a start bit begins
                            cnt <= BIT_CLKS / 2; st <= S_START;
                        end if;
                    when S_START =>                         -- mid start bit: still low?
                        if cnt = 0 then
                            if s2 = '0' then
                                cnt <= BIT_CLKS - 1; bitn <= 0; st <= S_DATA;
                            else
                                st <= S_IDLE;               -- a glitch
                            end if;
                        else
                            cnt <= cnt - 1;
                        end if;
                    when S_DATA =>
                        if cnt = 0 then
                            sh <= s2 & sh(7 downto 1);      -- LSB first
                            cnt <= BIT_CLKS - 1;
                            if bitn = 7 then
                                st <= S_STOP;
                            else
                                bitn <= bitn + 1;
                            end if;
                        else
                            cnt <= cnt - 1;
                        end if;
                    when S_STOP =>
                        if cnt = 0 then
                            if s2 = '1' then
                                byte_done := true;
                            else
                                bad_r <= '1';               -- framing error
                                fidx <= 0;
                            end if;
                            st <= S_IDLE;
                        else
                            cnt <= cnt - 1;
                        end if;
                end case;

                -- the frame: 'P' d d d CR LF
                if byte_done then
                    b := sh;
                    if b = x"50" then
                        fidx <= 1;
                    elsif fidx >= 1 and fidx <= 3 and b(7 downto 4) = x"3" and unsigned(b(3 downto 0)) <= 9 then
                        tmp(11 - 4 * (fidx - 1) downto 8 - 4 * (fidx - 1)) <= b(3 downto 0);
                        fidx <= fidx + 1;
                    elsif fidx = 4 and b = x"0D" then
                        fidx <= 5;
                    elsif fidx = 5 and b = x"0A" then
                        digits <= tmp; good_r <= '1'; fidx <= 0;
                    else
                        bad_r <= '1'; fidx <= 0;
                    end if;
                end if;
            end if;
        end if;
    end process;
end rtl;
