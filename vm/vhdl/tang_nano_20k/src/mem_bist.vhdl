library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- mem_bist -- a hardware RAM test for the 20K's SDRAM, no CPU involved (built
-- with `build.sh MEMTEST=1`; for the 20K's E-stack traps and loader hangs,
-- ROADMAP direction 4 q. 6: is the memory itself returning wrong words?).
--
-- Owns the Wishbone port of sdram20k once `ready` rises and runs passes for
-- ever. One pass = four phases over N_WORDS words:
--   0  write P(a, s)        sequential addresses (row hits)
--   1  read P(a, s), then write P(a, s+1) at the same address
--                           SCRAMBLED order a = i * M1 mod N (a row miss and
--                           a bank switch almost every access, a read
--                           followed by a write -- the CPU's pattern)
--   2  read P(a, s+1)       sequential
--   3  read P(a, s+1)       scrambled with another multiplier
-- P(a, s) = (a(10:0) & a(20:0)) xor K(s): the address is in the data, so a
-- word read from the wrong place is caught, and K flips between passes so
-- every bit is tested both ways. After each pass it prints, through the
-- console's transmit injection (disk_report's handshake):
--
--     \r\nMT p=PPPP e=EEEEEEEE f=F a=AAAAAA x=XXXXXXXX g=GGGGGGGG\r\n
--
-- p = pass number, e = total wrong words so far (all passes), and for the
-- FIRST wrong word of this pass: f = its phase, a = word address, x = expected,
-- g = what came back (all zero when the pass was clean).
-- TIGHT (the default) issues the next request in the very cycle the ack is
-- seen, stb staying high, as the CPU's cache does; false leaves two idle
-- cycles between accesses (the first version of this tester, which passed).
entity mem_bist is
    generic (N_BITS : integer := 21;                   -- 2**N_BITS words tested
             TIGHT  : boolean := true);
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;
        ready    : in  std_logic;                      -- sdram20k initialised
        wb_adr   : out std_logic_vector(20 downto 0);
        wb_dat_o : out std_logic_vector(31 downto 0);  -- to the memory
        wb_dat_i : in  std_logic_vector(31 downto 0);  -- from the memory
        wb_we    : out std_logic;
        wb_stb   : out std_logic;
        wb_ack   : in  std_logic;
        tx_ready : in  std_logic;
        tx_ack   : in  std_logic;
        tx_byte  : out std_logic_vector(7 downto 0);
        tx_stb   : out std_logic);
end mem_bist;

architecture rtl of mem_bist is
    constant N    : integer := 2 ** N_BITS;
    constant M1   : unsigned(N_BITS - 1 downto 0) := to_unsigned(16#9E3B5# mod N, N_BITS);
    constant M2   : unsigned(N_BITS - 1 downto 0) := to_unsigned(16#5A2D3# mod N, N_BITS);

    type st_t is (S_IDLE, S_ISSUE, S_WAIT, S_NEXT, S_PRINT);
    signal st     : st_t := S_IDLE;
    signal phase  : integer range 0 to 3 := 0;
    signal i      : unsigned(N_BITS - 1 downto 0) := (others => '0');
    signal a      : unsigned(N_BITS - 1 downto 0) := (others => '0');
    signal a_nxt  : unsigned(N_BITS - 1 downto 0) := (others => '0');  -- addr(phase, i+1)
    signal we_r   : std_logic := '0';
    signal rw_wr  : std_logic := '0';      -- phase 1: the write after the read
    signal key    : std_logic_vector(31 downto 0) := (others => '0');
    signal pass   : unsigned(15 downto 0) := (others => '0');
    signal errs   : unsigned(31 downto 0) := (others => '0');
    signal seen   : std_logic := '0';      -- a wrong word in this pass
    signal f_ph   : std_logic_vector(3 downto 0) := (others => '0');
    signal f_adr  : std_logic_vector(23 downto 0) := (others => '0');
    signal f_exp, f_got : std_logic_vector(31 downto 0) := (others => '0');

    constant LAST : integer := 61;
    signal idx    : integer range 0 to LAST + 1 := LAST + 1;

    function pat(ad : unsigned; k : std_logic_vector(31 downto 0)) return std_logic_vector is
        variable w : std_logic_vector(20 downto 0) := (others => '0');
        variable v : std_logic_vector(31 downto 0);
    begin
        w(ad'length - 1 downto 0) := std_logic_vector(ad);
        v := w(10 downto 0) & w;
        return v xor k;
    end function;

    function hex(v : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable d : integer := to_integer(unsigned(v));
    begin
        if d < 10 then return std_logic_vector(to_unsigned(48 + d, 8));
        else           return std_logic_vector(to_unsigned(55 + d, 8)); end if;
    end function;

    function ch(c : character) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(character'pos(c), 8));
    end function;

    -- the key of the next pass: rotate and xor a constant, so the passes see
    -- ever different data (phase 1 already tests each key's complement)
    function next_key(k : std_logic_vector(31 downto 0)) return std_logic_vector is
    begin
        return (k(30 downto 0) & k(31)) xor x"9E3779B9";
    end function;

    -- the address of step i in phase p
    function addr(p : integer; ii : unsigned) return unsigned is
    begin
        case p is
            when 1      => return resize(ii * M1, N_BITS);
            when 3      => return resize(ii * M2, N_BITS);
            when others => return ii;
        end case;
    end function;
begin
    wb_adr <= std_logic_vector(resize(a, 21));
    wb_we  <= we_r;

    process (clk)
        variable expk : std_logic_vector(31 downto 0);
        variable b    : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            tx_stb <= '0';
            a_nxt <= addr(phase, i + 1);
            if reset = '1' then
                st <= S_IDLE; wb_stb <= '0'; we_r <= '0'; idx <= LAST + 1;
                pass <= (others => '0'); errs <= (others => '0'); key <= x"00000000";
            else
                case st is
                    when S_IDLE =>
                        if ready = '1' then
                            phase <= 0; i <= (others => '0'); a <= (others => '0');
                            rw_wr <= '0'; seen <= '0';
                            f_ph <= (others => '0'); f_adr <= (others => '0');
                            f_exp <= (others => '0'); f_got <= (others => '0');
                            st <= S_ISSUE;
                        end if;

                    when S_ISSUE =>
                        if phase = 0 then
                            we_r <= '1'; wb_dat_o <= pat(a, key);
                        elsif phase = 1 and rw_wr = '1' then
                            we_r <= '1'; wb_dat_o <= pat(a, not key);
                        else
                            we_r <= '0';
                        end if;
                        wb_stb <= '1'; st <= S_WAIT;

                    when S_WAIT =>
                        if wb_ack = '1' then
                            wb_stb <= '0'; we_r <= '0';
                            if phase = 1 and rw_wr = '0' then expk := key;
                            else                             expk := not key; end if;
                            if we_r = '0' and wb_dat_i /= pat(a, expk) then
                                errs <= errs + 1;
                                if seen = '0' then
                                    seen  <= '1';
                                    f_ph  <= std_logic_vector(to_unsigned(phase, 4));
                                    f_adr <= std_logic_vector(resize(a, 24));
                                    f_exp <= pat(a, expk); f_got <= wb_dat_i;
                                end if;
                            end if;
                            if phase = 1 and rw_wr = '0' then
                                rw_wr <= '1';                    -- now the write
                                if TIGHT then
                                    we_r <= '1'; wb_dat_o <= pat(a, not key);
                                    wb_stb <= '1'; st <= S_WAIT;
                                else
                                    st <= S_ISSUE;
                                end if;
                            elsif TIGHT and i /= N - 1 then
                                rw_wr <= '0'; i <= i + 1; a <= a_nxt;
                                if phase = 0 then
                                    we_r <= '1'; wb_dat_o <= pat(a_nxt, key);
                                else
                                    we_r <= '0';
                                end if;
                                wb_stb <= '1'; st <= S_WAIT;
                            else
                                rw_wr <= '0'; st <= S_NEXT;
                            end if;
                        end if;

                    when S_NEXT =>
                        if i = N - 1 then
                            i <= (others => '0'); a <= (others => '0');
                            if phase = 3 then
                                idx <= 0; st <= S_PRINT;
                            else
                                phase <= phase + 1; st <= S_ISSUE;
                            end if;
                        else
                            i <= i + 1; a <= addr(phase, i + 1); st <= S_ISSUE;
                        end if;

                    when S_PRINT =>
                        if idx > LAST then
                            pass <= pass + 1; key <= next_key(key);
                            st <= S_IDLE;
                        else
                            if tx_ack = '1' then idx <= idx + 1; end if;
                            case idx is
                                when  0 => b := ch(CR);  when 1 => b := ch(LF);
                                when  2 => b := ch('M'); when 3 => b := ch('T'); when 4 => b := ch(' ');
                                when  5 => b := ch('p'); when 6 => b := ch('=');
                                when  7 => b := hex(std_logic_vector(pass(15 downto 12)));
                                when  8 => b := hex(std_logic_vector(pass(11 downto 8)));
                                when  9 => b := hex(std_logic_vector(pass(7 downto 4)));
                                when 10 => b := hex(std_logic_vector(pass(3 downto 0)));
                                when 11 => b := ch(' '); when 12 => b := ch('e'); when 13 => b := ch('=');
                                when 14 => b := hex(std_logic_vector(errs(31 downto 28)));
                                when 15 => b := hex(std_logic_vector(errs(27 downto 24)));
                                when 16 => b := hex(std_logic_vector(errs(23 downto 20)));
                                when 17 => b := hex(std_logic_vector(errs(19 downto 16)));
                                when 18 => b := hex(std_logic_vector(errs(15 downto 12)));
                                when 19 => b := hex(std_logic_vector(errs(11 downto 8)));
                                when 20 => b := hex(std_logic_vector(errs(7 downto 4)));
                                when 21 => b := hex(std_logic_vector(errs(3 downto 0)));
                                when 22 => b := ch(' '); when 23 => b := ch('f'); when 24 => b := ch('=');
                                when 25 => b := hex(f_ph);
                                when 26 => b := ch(' '); when 27 => b := ch('a'); when 28 => b := ch('=');
                                when 29 => b := hex(f_adr(23 downto 20)); when 30 => b := hex(f_adr(19 downto 16));
                                when 31 => b := hex(f_adr(15 downto 12)); when 32 => b := hex(f_adr(11 downto 8));
                                when 33 => b := hex(f_adr(7 downto 4));   when 34 => b := hex(f_adr(3 downto 0));
                                when 35 => b := ch(' '); when 36 => b := ch('x'); when 37 => b := ch('=');
                                when 38 => b := hex(f_exp(31 downto 28)); when 39 => b := hex(f_exp(27 downto 24));
                                when 40 => b := hex(f_exp(23 downto 20)); when 41 => b := hex(f_exp(19 downto 16));
                                when 42 => b := hex(f_exp(15 downto 12)); when 43 => b := hex(f_exp(11 downto 8));
                                when 44 => b := hex(f_exp(7 downto 4));   when 45 => b := hex(f_exp(3 downto 0));
                                when 46 => b := ch(' '); when 47 => b := ch('g'); when 48 => b := ch('=');
                                when 49 => b := hex(f_got(31 downto 28)); when 50 => b := hex(f_got(27 downto 24));
                                when 51 => b := hex(f_got(23 downto 20)); when 52 => b := hex(f_got(19 downto 16));
                                when 53 => b := hex(f_got(15 downto 12)); when 54 => b := hex(f_got(11 downto 8));
                                when 55 => b := hex(f_got(7 downto 4));   when 56 => b := hex(f_got(3 downto 0));
                                when 57 => b := ch(CR);  when 58 => b := ch(LF);
                                when 59 => b := ch(CR);  when 60 => b := ch(LF);
                                when others => b := ch(' ');
                            end case;
                            tx_byte <= b;
                            if tx_ready = '1' then tx_stb <= '1'; end if;
                        end if;
                end case;
            end if;
        end if;
    end process;
end architecture rtl;
