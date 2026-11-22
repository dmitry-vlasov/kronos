-- walk_ocb -- the host half of a walking-zero interconnect test. Every slot line in
-- PINS is a push-pull OUTPUT, all high, except one: step k drives line k low for a
-- quarter second; after the last step all lines stay high for one second (the
-- separator). At each step one line on the console DB9 (57600):
--     H step 09 drives FPGA 175 low
-- The 20K runs walk_20k and prints which of its pads go low. Slow DC levels on purpose:
-- opens, shorts and swaps show up regardless of edges or timing. Never drives 153
-- (RESET) or the +/-12 V contacts.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity walk_ocb is
    generic (
        CLK_HZ : positive := 21477270;
        BAUD   : positive := 57600;
        STEP   : positive := 21477270 / 4);
    port (
        clk      : in  std_logic;
        led      : out std_logic_vector(8 downto 0);
        uart_txd : out std_logic;
        w        : out std_logic_vector(27 downto 0));
end walk_ocb;

architecture rtl of walk_ocb is
    constant N : integer := 28;
    type int_arr is array (0 to N - 1) of integer;
    -- the FPGA pin of each w(k) -- must match walk_ocb's pin assignments; 0..15 the bus,
    -- 16..27 the video return path + CON_TX (slot contacts 7 8 9 10 11 12 13 14 16 17 18 19)
    constant PINS : int_arr := (144, 162, 163, 164, 165, 166, 167, 168, 169, 175, 176, 177, 178, 122, 123, 124,
                                128, 131, 132, 133, 134, 135, 136, 137, 138, 139, 140, 141);
    signal k    : integer range 0 to N + 3 := 0;            -- N .. N+3 = the separator
    signal cnt  : integer range 0 to STEP - 1 := 0;
    signal want, active, sending : std_logic := '0';
    signal pos  : integer range 0 to 40 := 0;
    signal pk   : integer range 0 to N - 1 := 0;
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');
    signal hb   : unsigned(23 downto 0) := (others => '0');
    function d(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(48 + n, 8));
    end function;
    function c(ch : character) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(character'pos(ch), 8));
    end function;
begin
    uart_txd <= sh(0);
    g : for i in 0 to N - 1 generate
        w(i) <= '0' when k = i else '1';
    end generate;
    process (clk)
    begin
        if rising_edge(clk) then
            hb <= hb + 1;
            if cnt = STEP - 1 then
                cnt <= 0;
                if k = N + 3 then k <= 0; else k <= k + 1; end if;
                if k = N + 3 or k < N - 1 then              -- the next k is a real step
                    want <= '1';
                    if k = N + 3 then pk <= 0; else pk <= k + 1; end if;
                end if;
            else
                cnt <= cnt + 1;
            end if;
            if active = '1' then want <= '0'; end if;
        end if;
    end process;
    led <= "00000000" & std_logic(hb(23));

    -- "H step kk drives FPGA ppp low" CR LF
    process (clk)
        constant T : string := "H step kk drives FPGA ppp low";
        variable ch : std_logic_vector(7 downto 0);
        variable last : boolean;
    begin
        if rising_edge(clk) then
            if sending = '1' then
                if divc = DIV - 1 then
                    divc <= 0; sh <= '1' & sh(9 downto 1);
                    if bitc = 9 then sending <= '0'; else bitc <= bitc + 1; end if;
                else
                    divc <= divc + 1;
                end if;
            elsif active = '0' then
                if want = '1' then active <= '1'; pos <= 1; end if;
            else
                last := false;
                if pos <= T'length then
                    case pos is
                        when 8  => ch := d(pk / 10);
                        when 9  => ch := d(pk mod 10);
                        when 23 => ch := d(PINS(pk) / 100);
                        when 24 => ch := d((PINS(pk) / 10) mod 10);
                        when 25 => ch := d(PINS(pk) mod 10);
                        when others => ch := c(T(pos));
                    end case;
                elsif pos = T'length + 1 then
                    ch := x"0D";
                else
                    ch := x"0A"; last := true;
                end if;
                sh <= '1' & ch & '0'; bitc <= 0; divc <= 0; sending <= '1';
                if last then active <= '0'; else pos <= pos + 1; end if;
            end if;
        end if;
    end process;
end rtl;
