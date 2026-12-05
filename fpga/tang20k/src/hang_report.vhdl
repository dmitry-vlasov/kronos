library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- hang_report -- print the CPU's state on the console, on demand, with no help
-- from the CPU (2026-11-29: the card at 54 MHz HANGS SILENTLY -- no trap, no
-- message, its serial shell dead -- and nothing in software can look).
--
-- The same Ctrl-] (1Dh) that makes disk_report print its DSK line, sniffed here
-- with our own receiver, prints one more line once disk_report is done (hold):
--
--     \r\nHNG <NW live words> | <NW frozen words>\r\n
--
-- each word 8 hex digits and a space. The top decides what the words are and
-- when the frozen copy is taken (the first time the CPU looks hung); the frozen
-- words read 0 until then. The transmit handshake is disk_report's: offer the
-- byte whenever the transmitter looks free and the CPU is not touching the
-- console, advance only on tx_ack.
entity hang_report is
    generic (BAUD_DIV : integer := 536;
             NW       : positive := 8);
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;
        rxd      : in  std_logic;                      -- the console RX pin
        hold     : in  std_logic;                      -- disk_report is printing
        live     : in  std_logic_vector(NW * 32 - 1 downto 0);
        frz      : in  std_logic_vector(NW * 32 - 1 downto 0);
        tx_ready : in  std_logic;
        tx_ack   : in  std_logic;
        cpu_busy : in  std_logic;
        tx_byte  : out std_logic_vector(7 downto 0);
        tx_stb   : out std_logic;
        busy     : out std_logic);
end hang_report;

architecture rtl of hang_report is
    -- the sniffer (as disk_report's)
    signal r1, r2   : std_logic := '1';
    signal rbusy    : std_logic := '0';
    signal rcnt     : integer range 0 to BAUD_DIV := 0;
    signal rbit     : integer range 0 to 9 := 0;
    signal rsh      : std_logic_vector(7 downto 0) := (others => '0');
    signal trig     : std_logic := '0';
    signal pend     : std_logic := '0';
    signal wait2    : integer range 0 to 3 := 0;

    -- the printer: P_HDR prints hdr_n header characters, P_WORD the words of
    -- one bank (8 digits + space each), P_SEP "| ", P_END CR LF
    type ps_t is (P_IDLE, P_HDR, P_WORD, P_SEP, P_END);
    signal ps    : ps_t := P_IDLE;
    signal cnt   : integer range 0 to 15 := 0;     -- the character within a word / a fixed string
    signal w     : integer range 0 to NW - 1 := 0; -- the word
    signal bank  : std_logic := '0';               -- 0 = live, 1 = frozen
    type words_t is array (0 to NW - 1) of std_logic_vector(31 downto 0);
    signal s_live, s_frz : words_t := (others => (others => '0'));

    function hex(v : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable n : integer := to_integer(unsigned(v));
    begin
        if n < 10 then return std_logic_vector(to_unsigned(48 + n, 8));
        else           return std_logic_vector(to_unsigned(55 + n, 8)); end if;
    end function;

    function ch(c : character) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(character'pos(c), 8));
    end function;
begin
    busy <= '0' when ps = P_IDLE else '1';

    -- ---------------------------------------------------------------- sniffer
    process (clk)
    begin
        if rising_edge(clk) then
            r1 <= rxd; r2 <= r1; trig <= '0';
            if reset = '1' then
                rbusy <= '0';
            elsif rbusy = '0' then
                if r2 = '0' then
                    rbusy <= '1'; rcnt <= BAUD_DIV / 2; rbit <= 0;
                end if;
            elsif rcnt /= 0 then
                rcnt <= rcnt - 1;
            else
                rcnt <= BAUD_DIV - 1;
                if rbit = 0 then
                    if r2 = '1' then rbusy <= '0'; end if;
                    rbit <= 1;
                elsif rbit <= 8 then
                    rsh <= r2 & rsh(7 downto 1);
                    rbit <= rbit + 1;
                else
                    rbusy <= '0';
                    if rsh = x"1D" then trig <= '1'; end if;
                end if;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------- printer
    process (clk)
        variable b    : std_logic_vector(7 downto 0);
        variable word : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk) then
            tx_stb <= '0';
            if reset = '1' then
                ps <= P_IDLE; pend <= '0'; wait2 <= 0;
            elsif ps = P_IDLE then
                -- disk_report starts on the same byte: give its busy two clocks
                -- to rise, then wait for it to finish
                if trig = '1' then pend <= '1'; wait2 <= 3; end if;
                if pend = '1' then
                    if wait2 /= 0 then
                        wait2 <= wait2 - 1;
                    elsif hold = '0' then
                        for k in 0 to NW - 1 loop          -- word 0 = the top 32 bits
                            s_live(k) <= live(32 * (NW - k) - 1 downto 32 * (NW - k - 1));
                            s_frz(k)  <= frz(32 * (NW - k) - 1 downto 32 * (NW - k - 1));
                        end loop;
                        pend <= '0'; ps <= P_HDR; cnt <= 0;
                    end if;
                end if;
            else
                b := ch(' ');
                case ps is
                    when P_HDR =>
                        case cnt is
                            when 0 => b := ch(CR); when 1 => b := ch(LF);
                            when 2 => b := ch('H'); when 3 => b := ch('N'); when 4 => b := ch('G');
                            when others => b := ch(' ');
                        end case;
                    when P_WORD =>
                        if bank = '0' then word := s_live(w); else word := s_frz(w); end if;
                        case cnt is
                            when 0 => b := hex(word(31 downto 28)); when 1 => b := hex(word(27 downto 24));
                            when 2 => b := hex(word(23 downto 20)); when 3 => b := hex(word(19 downto 16));
                            when 4 => b := hex(word(15 downto 12)); when 5 => b := hex(word(11 downto 8));
                            when 6 => b := hex(word(7 downto 4));   when 7 => b := hex(word(3 downto 0));
                            when others => b := ch(' ');
                        end case;
                    when P_SEP =>
                        if cnt = 0 then b := ch('|'); else b := ch(' '); end if;
                    when others =>                      -- P_END
                        if cnt = 0 then b := ch(CR); else b := ch(LF); end if;
                end case;
                tx_byte <= b;
                if tx_ready = '1' and cpu_busy = '0' then tx_stb <= '1'; end if;
                if tx_ack = '1' then
                    case ps is
                        when P_HDR =>
                            if cnt = 5 then ps <= P_WORD; cnt <= 0; w <= 0; bank <= '0';
                            else cnt <= cnt + 1; end if;
                        when P_WORD =>
                            if cnt /= 8 then
                                cnt <= cnt + 1;
                            elsif w /= NW - 1 then
                                cnt <= 0; w <= w + 1;
                            elsif bank = '0' then
                                ps <= P_SEP; cnt <= 0;
                            else
                                ps <= P_END; cnt <= 0;
                            end if;
                        when P_SEP =>
                            if cnt = 1 then ps <= P_WORD; cnt <= 0; w <= 0; bank <= '1';
                            else cnt <= cnt + 1; end if;
                        when others =>
                            if cnt = 1 then ps <= P_IDLE; else cnt <= cnt + 1; end if;
                    end case;
                end if;
            end if;
        end if;
    end process;
end architecture rtl;
