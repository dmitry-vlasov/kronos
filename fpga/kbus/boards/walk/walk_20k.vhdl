-- walk_20k -- the 20K half of the walking-zero test: every bus and video pad an input with its
-- pull-up; whenever the set of pads reading LOW changes and then holds for 20 ms,
-- one line at 115200:
--     low: 48
--     low: none
-- With walk_ocb on the host the lines follow its steps (the host prints which FPGA pin
-- it drives); an open shows as "none" in the middle of the walk, a short as two pads.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity walk_20k is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        SETTLE : positive := 27000000 / 50);
    port (
        clk     : in  std_logic;
        w       : in  std_logic_vector(33 downto 0);
        uart_tx : out std_logic);
end walk_20k;

architecture rtl of walk_20k is
    constant N : integer := 34;
    type int_arr is array (0 to N - 1) of integer;
    -- the pad number of each w(i) -- must match walk_20k.cst; 0..15 the bus (BUS.md 5b),
    -- 16..27 the video return path + CON_TX (GPU.md 10 / doc/CARRIER-WIRING.md)
    -- 28..33: the remaining header IO pads, watched so a misplaced wire end shows by number
    constant PADS : int_arr := (77, 76, 75, 74, 73, 72, 71, 27, 28, 29, 30, 31, 41, 42, 48, 86,
                                26, 49, 15, 16, 17, 18, 19, 20, 25, 79, 54, 55,
                                80, 85, 52, 53, 56, 51);
    signal s1, s2, cur, shown : std_logic_vector(N - 1 downto 0) := (others => '1');
    signal stable : integer range 0 to SETTLE := 0;
    signal snap : std_logic_vector(N - 1 downto 0) := (others => '1');
    signal want, active, sending : std_logic := '0';
    signal idx  : integer range 0 to N + 12 := 0;           -- 0..N-1 pads, then the tail
    signal sub  : integer range 0 to 3 := 0;
    signal any  : std_logic := '0';
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');
    function d(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(48 + n, 8));
    end function;
begin
    uart_tx <= sh(0);
    process (clk)
    begin
        if rising_edge(clk) then
            s1 <= to_X01(w); s2 <= s1;
            if s2 /= cur then
                cur <= s2; stable <= 0;
            elsif stable /= SETTLE then
                stable <= stable + 1;
            elsif cur /= shown and active = '0' and want = '0' then
                shown <= cur; snap <= cur; want <= '1';
            end if;
            if active = '1' then want <= '0'; end if;
        end if;
    end process;

    -- "low:" then " pp" for each low pad, or " none", CR LF
    process (clk)
        variable ch : std_logic_vector(7 downto 0);
        variable emit, last : boolean;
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
                if want = '1' then active <= '1'; idx <= N + 4; sub <= 0; any <= '0'; end if;
            else
                -- idx: N+4 the head "low:", 0..N-1 the pads, N " none" if no pad, N+1 its
                -- last letter, N+2 CR, N+3 LF
                emit := true; last := false;
                if idx = N + 4 then
                    case sub is
                        when 0 => ch := x"6C"; when 1 => ch := x"6F";
                        when 2 => ch := x"77"; when others => ch := x"3A";
                    end case;
                    if sub = 3 then idx <= 0; sub <= 0; else sub <= sub + 1; end if;
                elsif idx < N then
                    if snap(idx) = '0' then
                        case sub is
                            when 0 => ch := x"20";
                            when 1 => ch := d(PADS(idx) / 10);
                            when others => ch := d(PADS(idx) mod 10);
                        end case;
                        any <= '1';
                        if sub = 2 then sub <= 0; idx <= idx + 1; else sub <= sub + 1; end if;
                    else
                        emit := false; idx <= idx + 1;
                    end if;
                elsif idx = N then
                    if any = '0' then
                        case sub is
                            when 0 => ch := x"20"; when 1 => ch := x"6E";
                            when 2 => ch := x"6F"; when others => ch := x"6E";
                        end case;
                        if sub = 3 then sub <= 0; idx <= N + 1; else sub <= sub + 1; end if;
                    else
                        emit := false; idx <= N + 2;
                    end if;
                elsif idx = N + 1 then
                    ch := x"65"; idx <= N + 2;
                elsif idx = N + 2 then
                    ch := x"0D"; idx <= N + 3;
                else
                    ch := x"0A"; last := true;
                end if;
                if emit then
                    sh <= '1' & ch & '0'; bitc <= 0; divc <= 0; sending <= '1';
                end if;
                if last then active <= '0'; end if;
            end if;
        end if;
    end process;
end rtl;
