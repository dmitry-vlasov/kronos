-- bclkcount_20k -- does the 20K see each BCLK edge exactly once? A frequency
-- counter run two ways over the same one-second window:
--   own   a decimal counter CLOCKED BY BCLK itself -- every edge the clock tree
--         sees, glitches and double edges included (what the bus logic gets)
--   at27  BCLK sampled by the 27 MHz crystal clock through two flip-flops --
--         the edges of the underlying signal, glitches shorter than ~37 ns lost
-- The host runs bench_ocb (BCLK = 21.47727 MHz / 20 = 1,073,863 Hz, or / 2 =
-- 10,738,635 Hz). Every two seconds, at 115200:
--     BCLK own 01073863 at27 01073863 | CLEAN
-- own > at27 = the clock tree sees extra edges: ringing / a slow edge crossing the
-- threshold twice ("DOUBLE"). Nothing here drives a bus pin.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity bclkcount_20k is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        WIN    : positive := 27000000);                       -- gate window, clocks (1 s)
    port (
        clk     : in  std_logic;
        bclk    : in  std_logic;
        uart_tx : out std_logic);
end bclkcount_20k;

architecture rtl of bclkcount_20k is
    type bcd_t is array (0 to 7) of unsigned(3 downto 0);    -- digit 0 = units
    procedure inc(signal c : inout bcd_t) is
        variable v : bcd_t := c;
    begin
        for i in 0 to 7 loop
            if v(i) = 9 then
                v(i) := (others => '0');
            else
                v(i) := v(i) + 1;
                exit;
            end if;
        end loop;
        c <= v;
    end procedure;

    signal phase : integer range 0 to 2 * WIN - 1 := 0;
    signal gate  : std_logic := '0';
    -- BCLK domain
    signal g1, g2, g3 : std_logic := '0';
    signal own : bcd_t := (others => (others => '0'));
    -- 27 MHz domain
    signal b1, b2, b3 : std_logic := '0';
    signal at27 : bcd_t := (others => (others => '0'));
    -- the line
    signal s_own, s_at : bcd_t := (others => (others => '0'));
    signal verdict : integer range 0 to 2 := 0;               -- 0 CLEAN, 1 DOUBLE, 2 NONE
    signal want, active, sending : std_logic := '0';
    signal pos : integer range 0 to 63 := 0;
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');

    function to_int(c : bcd_t) return integer is
        variable r : integer := 0;
    begin
        for i in 7 downto 0 loop
            r := r * 10 + to_integer(c(i));
        end loop;
        return r;
    end function;
    function ascii(s : string; i : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(character'pos(s(i)), 8));
    end function;
begin
    uart_tx <= sh(0);

    -- the BCLK-clocked counter: cleared when the gate opens, counts while it is open
    process (bclk)
    begin
        if rising_edge(bclk) then
            g1 <= gate; g2 <= g1; g3 <= g2;
            if g2 = '1' and g3 = '0' then
                own <= (others => (others => '0'));
            elsif g2 = '1' then
                inc(own);
            end if;
        end if;
    end process;

    process (clk)
        variable a, b : integer;
    begin
        if rising_edge(clk) then
            b1 <= bclk; b2 <= b1; b3 <= b2;
            if phase = 2 * WIN - 1 then
                phase <= 0;
            else
                phase <= phase + 1;
            end if;
            if phase = 0 then
                gate <= '1';
                at27 <= (others => (others => '0'));
            elsif phase = WIN then
                gate <= '0';
            end if;
            if gate = '1' and b2 = '1' and b3 = '0' then
                inc(at27);
            end if;
            if phase = WIN + WIN / 2 then          -- the BCLK side has long frozen
                s_own <= own; s_at <= at27;
                a := to_int(own); b := to_int(at27);
                if b = 0 then
                    verdict <= 2;
                elsif a > b + 2 then
                    verdict <= 1;
                else
                    verdict <= 0;
                end if;
                want <= '1';
            end if;
            if active = '1' then
                want <= '0';
            end if;
        end if;
    end process;

    -- "BCLK own dddddddd at27 dddddddd | CLEAN" CR LF
    process (clk)
        constant HEAD : string := "BCLK own ";
        constant MID  : string := " at27 ";
        variable ch   : std_logic_vector(7 downto 0);
        variable last : boolean;
        variable word : string(1 to 9);
    begin
        if rising_edge(clk) then
            if sending = '1' then
                if divc = DIV - 1 then
                    divc <= 0;
                    sh <= '1' & sh(9 downto 1);
                    if bitc = 9 then sending <= '0'; else bitc <= bitc + 1; end if;
                else
                    divc <= divc + 1;
                end if;
            elsif active = '0' then
                if want = '1' then active <= '1'; pos <= 0; end if;
            else
                last := false;
                case verdict is
                    when 0      => word := " | CLEAN ";
                    when 1      => word := " | DOUBLE";
                    when others => word := " | NONE  ";
                end case;
                if pos < 9 then
                    ch := ascii(HEAD, pos + 1);
                elsif pos < 17 then
                    ch := std_logic_vector(to_unsigned(48, 8) + resize(s_own(16 - pos), 8));
                elsif pos < 23 then
                    ch := ascii(MID, pos - 16);
                elsif pos < 31 then
                    ch := std_logic_vector(to_unsigned(48, 8) + resize(s_at(30 - pos), 8));
                elsif pos < 40 then
                    ch := ascii(word, pos - 30);
                elsif pos = 40 then
                    ch := x"0D";
                else
                    ch := x"0A"; last := true;
                end if;
                sh <= '1' & ch & '0';
                bitc <= 0; divc <= 0; sending <= '1';
                if last then active <= '0'; else pos <= pos + 1; end if;
            end if;
        end if;
    end process;
end rtl;
