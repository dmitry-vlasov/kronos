-- sniff_20k -- what does the 20K actually receive? A passive bus sniffer: every bus
-- pin is an input, nothing is driven. Clocked by BCLK on pin 77 exactly as the bus
-- engine is (sample on the rising edge), it counts packets (FRAME# falling) and
-- keeps the first 8 data bytes (VLD# low) of a packet, whether RDY# was ever low in
-- it, and the GNT1#/REQ1# levels. Once a second, at 115200:
--   SNIFF P=0123 N=04 B=10 1C 05 03 .. .. .. .. RDY=n GNT1=1 REQ1=1
-- With the host's bench_ocb sending to node 1 and nobody answering, every packet is
-- a header alone: N=04, B=10 1x LL 0s (dst 1 / src 0, channel 16-31, length, seq).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sniff_20k is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        WIN    : positive := 27000000);
    port (
        clk     : in std_logic;
        bclk    : in std_logic;
        bd      : in std_logic_vector(7 downto 0);
        frame_n : in std_logic;
        vld_n   : in std_logic;
        rdy_n   : in std_logic;
        req1_n  : in std_logic;
        gnt1_n  : in std_logic;
        uart_tx : out std_logic);
end sniff_20k;

architecture rtl of sniff_20k is
    type bytes_t is array (0 to 7) of std_logic_vector(7 downto 0);
    -- BCLK domain
    signal f, v, r, fp : std_logic := '1';
    signal b : std_logic_vector(7 downto 0) := (others => '0');
    signal pk : unsigned(15 downto 0) := (others => '0');
    signal n  : unsigned(7 downto 0) := (others => '0');
    signal cur : bytes_t := (others => (others => '0'));
    signal rdy_low : std_logic := '0';
    signal rq1, rq2, ack : std_logic := '0';
    signal s_pk : unsigned(15 downto 0) := (others => '0');
    signal s_n  : unsigned(7 downto 0) := (others => '0');
    signal s_b  : bytes_t := (others => (others => '0'));
    signal s_r  : std_logic := '0';
    -- 27 MHz domain
    signal req : std_logic := '0';
    signal a1, a2, a3 : std_logic := '0';
    signal tick : integer range 0 to WIN - 1 := 0;
    signal got : std_logic := '0';                         -- a snapshot answered this window
    signal g1, g2, q1, q2 : std_logic := '1';
    signal want, active, sending : std_logic := '0';
    signal pos : integer range 0 to 70 := 0;
    signal p_pk : unsigned(15 downto 0); signal p_n : unsigned(7 downto 0);
    signal p_b : bytes_t; signal p_r, p_g, p_q, p_got : std_logic;
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');

    function hx(x : unsigned(3 downto 0)) return std_logic_vector is
    begin
        if x < 10 then return std_logic_vector(resize(x, 8) + 48);
        else return std_logic_vector(resize(x, 8) + 55); end if;
    end function;
    function ch(c : character) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(character'pos(c), 8));
    end function;
begin
    uart_tx <= sh(0);

    -- ---------------------------------------------------------------- BCLK domain
    process (bclk)
        variable nn : unsigned(7 downto 0);
        variable rl : std_logic;
    begin
        if rising_edge(bclk) then
            f <= to_X01(frame_n); v <= to_X01(vld_n); r <= to_X01(rdy_n); b <= to_X01(bd);
            fp <= f;
            rq1 <= req; rq2 <= rq1;
            nn := n; rl := rdy_low;
            if fp = '1' and f = '0' then                    -- a packet begins (its first byte
                pk <= pk + 1; nn := (others => '0'); rl := '0';   -- may come in this same cycle)
            end if;
            if f = '0' then
                if v = '0' then
                    if nn < 8 then cur(to_integer(nn)) <= b; end if;
                    if nn /= 255 then nn := nn + 1; end if;
                end if;
                if r = '0' then rl := '1'; end if;
            end if;
            n <= nn; rdy_low <= rl;
            if fp = '0' and f = '1' and rq2 /= ack then    -- a packet ended and a snapshot is asked for
                s_pk <= pk; s_n <= n; s_b <= cur; s_r <= rdy_low;
                ack <= rq2;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------- 27 MHz domain
    process (clk)
    begin
        if rising_edge(clk) then
            a1 <= ack; a2 <= a1; a3 <= a2;
            g1 <= to_X01(gnt1_n); g2 <= g1; q1 <= to_X01(req1_n); q2 <= q1;
            if a2 /= a3 then got <= '1'; end if;
            if tick = WIN - 1 then
                tick <= 0;
                p_pk <= s_pk; p_n <= s_n; p_b <= s_b; p_r <= s_r; p_got <= got;
                p_g <= g2; p_q <= q2;
                want <= '1';
                got <= '0';
                req <= not req;                             -- ask for the next window's snapshot
            else
                tick <= tick + 1;
            end if;
            if active = '1' then want <= '0'; end if;
        end if;
    end process;

    -- "SNIFF P=hhhh N=hh B=hh hh hh hh hh hh hh hh RDY=x GNT1=x REQ1=x" CR LF
    process (clk)
        constant T : string := "SNIFF P=0000 N=00 B=00 00 00 00 00 00 00 00 RDY=y GNT1=0 REQ1=0";
        variable c : std_logic_vector(7 downto 0);
        variable last : boolean;
        variable k : integer;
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
                    c := ch(T(pos));
                    case pos is
                        when 9  => c := hx(p_pk(15 downto 12));
                        when 10 => c := hx(p_pk(11 downto 8));
                        when 11 => c := hx(p_pk(7 downto 4));
                        when 12 => c := hx(p_pk(3 downto 0));
                        when 16 => c := hx(p_n(7 downto 4));
                        when 17 => c := hx(p_n(3 downto 0));
                        when 49 => if p_got = '0' then c := ch('-'); elsif p_r = '1' then c := ch('y'); else c := ch('n'); end if;
                        when 56 => if p_g = '1' then c := ch('1'); else c := ch('0'); end if;
                        when 63 => if p_q = '1' then c := ch('1'); else c := ch('0'); end if;
                        when others =>
                            if pos >= 21 and pos <= 44 then         -- the 8 bytes, "hh " each
                                k := (pos - 21) / 3;
                                if p_got = '0' or k >= to_integer(p_n) then
                                    if (pos - 21) mod 3 /= 2 then c := ch('.'); end if;
                                elsif (pos - 21) mod 3 = 0 then
                                    c := hx(unsigned(p_b(k)(7 downto 4)));
                                elsif (pos - 21) mod 3 = 1 then
                                    c := hx(unsigned(p_b(k)(3 downto 0)));
                                end if;
                            end if;
                    end case;
                elsif pos = T'length + 1 then
                    c := x"0D";
                else
                    c := x"0A"; last := true;
                end if;
                sh <= '1' & c & '0'; bitc <= 0; divc <= 0; sending <= '1';
                if last then active <= '0'; else pos <= pos + 1; end if;
            end if;
        end if;
    end process;
end rtl;
