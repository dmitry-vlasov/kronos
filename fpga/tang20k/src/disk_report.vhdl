library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- disk_report -- print the disk path's state on the console, on demand, with no
-- help from the CPU (for the 20K's hang after rx3 transfers: the OS stays alive,
-- one task waits on the disk for ever, and nothing in software can look).
--
-- A Ctrl-] (1Dh) arriving on the console's RX pin -- sniffed here with our own
-- receiver, the OS gets the byte as well and ignores it -- snapshots the inputs
-- and prints one line, through dl11's transmit injection:
--
--     \r\nDSK c=SS r=SS b=B e=E w=WW i=II o=OOOO f=FFFF l=LLLLLLLL\r\n
--
-- all hex: c = sd_disk_controller's state (st_t'pos), r = sd_reader's state
-- (state_t'pos), b = busy, e = the reader's error, w = watchdog firings,
-- i = reader re-inits after a failed read, o = ops started, f = ops ended in
-- error, l = the last LBA given to the reader.
--
-- The transmit handshake is perf_report's (see its header): offer the byte
-- whenever the transmitter looks free and the CPU is not touching the console,
-- advance only on tx_ack.
entity disk_report is
    generic (BAUD_DIV : integer := 536);
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;
        rxd      : in  std_logic;                      -- the console RX pin
        st       : in  std_logic_vector(4 downto 0);
        rst      : in  std_logic_vector(4 downto 0);
        busy     : in  std_logic;
        err      : in  std_logic;
        wdn      : in  std_logic_vector(7 downto 0);
        rrs      : in  std_logic_vector(7 downto 0);
        ops      : in  std_logic_vector(15 downto 0);
        fail     : in  std_logic_vector(15 downto 0);
        lba      : in  std_logic_vector(31 downto 0);
        tx_ready : in  std_logic;
        tx_ack   : in  std_logic;
        cpu_busy : in  std_logic;
        tx_byte  : out std_logic_vector(7 downto 0);
        tx_stb   : out std_logic;
        printing : out std_logic);                     -- (hang_report waits for it)
end disk_report;

architecture rtl of disk_report is
    constant LAST : integer := 61;
    signal idx : integer range 0 to LAST + 1 := LAST + 1;      -- idle

    -- the sniffer
    signal r1, r2   : std_logic := '1';
    signal rbusy    : std_logic := '0';
    signal rcnt     : integer range 0 to BAUD_DIV := 0;
    signal rbit     : integer range 0 to 9 := 0;
    signal rsh      : std_logic_vector(7 downto 0) := (others => '0');
    signal trig     : std_logic := '0';

    -- the snapshot
    signal s_st, s_rst : std_logic_vector(7 downto 0) := (others => '0');
    signal s_b, s_e    : std_logic_vector(3 downto 0) := (others => '0');
    signal s_wdn, s_rrs: std_logic_vector(7 downto 0) := (others => '0');
    signal s_ops, s_fail : std_logic_vector(15 downto 0) := (others => '0');
    signal s_lba       : std_logic_vector(31 downto 0) := (others => '0');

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
    printing <= '1' when idx <= LAST else '0';

    -- ---------------------------------------------------------------- sniffer
    process (clk)
    begin
        if rising_edge(clk) then
            r1 <= rxd; r2 <= r1; trig <= '0';
            if reset = '1' then
                rbusy <= '0';
            elsif rbusy = '0' then
                if r2 = '0' then                       -- start bit edge
                    rbusy <= '1'; rcnt <= BAUD_DIV / 2; rbit <= 0;
                end if;
            elsif rcnt /= 0 then
                rcnt <= rcnt - 1;
            else
                rcnt <= BAUD_DIV - 1;
                if rbit = 0 then
                    if r2 = '1' then rbusy <= '0'; end if;   -- a glitch, not a start bit
                    rbit <= 1;
                elsif rbit <= 8 then
                    rsh <= r2 & rsh(7 downto 1);       -- LSB first
                    rbit <= rbit + 1;
                else                                   -- the stop bit
                    rbusy <= '0';
                    if rsh = x"1D" then trig <= '1'; end if;
                end if;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------- printer
    process (clk)
        variable b : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            tx_stb <= '0';
            if reset = '1' then
                idx <= LAST + 1;
            elsif idx > LAST then
                if trig = '1' then
                    s_st  <= "000" & st;  s_rst <= "000" & rst;
                    s_b   <= "000" & busy; s_e  <= "000" & err;
                    s_wdn <= wdn; s_rrs <= rrs; s_ops <= ops; s_fail <= fail; s_lba <= lba;
                    idx <= 0;
                end if;
            else
                if tx_ack = '1' then idx <= idx + 1; end if;
                case idx is
                    when  0 => b := ch(CR);   when  1 => b := ch(LF);
                    when  2 => b := ch('D');  when  3 => b := ch('S');  when  4 => b := ch('K');
                    when  5 => b := ch(' ');  when  6 => b := ch('c');  when  7 => b := ch('=');
                    when  8 => b := hex(s_st(7 downto 4));   when  9 => b := hex(s_st(3 downto 0));
                    when 10 => b := ch(' ');  when 11 => b := ch('r');  when 12 => b := ch('=');
                    when 13 => b := hex(s_rst(7 downto 4));  when 14 => b := hex(s_rst(3 downto 0));
                    when 15 => b := ch(' ');  when 16 => b := ch('b');  when 17 => b := ch('=');
                    when 18 => b := hex(s_b);
                    when 19 => b := ch(' ');  when 20 => b := ch('e');  when 21 => b := ch('=');
                    when 22 => b := hex(s_e);
                    when 23 => b := ch(' ');  when 24 => b := ch('w');  when 25 => b := ch('=');
                    when 26 => b := hex(s_wdn(7 downto 4));  when 27 => b := hex(s_wdn(3 downto 0));
                    when 28 => b := ch(' ');  when 29 => b := ch('i');  when 30 => b := ch('=');
                    when 31 => b := hex(s_rrs(7 downto 4));  when 32 => b := hex(s_rrs(3 downto 0));
                    when 33 => b := ch(' ');  when 34 => b := ch('o');  when 35 => b := ch('=');
                    when 36 => b := hex(s_ops(15 downto 12)); when 37 => b := hex(s_ops(11 downto 8));
                    when 38 => b := hex(s_ops(7 downto 4));   when 39 => b := hex(s_ops(3 downto 0));
                    when 40 => b := ch(' ');  when 41 => b := ch('f');  when 42 => b := ch('=');
                    when 43 => b := hex(s_fail(15 downto 12)); when 44 => b := hex(s_fail(11 downto 8));
                    when 45 => b := hex(s_fail(7 downto 4));   when 46 => b := hex(s_fail(3 downto 0));
                    when 47 => b := ch(' ');  when 48 => b := ch('l');  when 49 => b := ch('=');
                    when 50 => b := hex(s_lba(31 downto 28)); when 51 => b := hex(s_lba(27 downto 24));
                    when 52 => b := hex(s_lba(23 downto 20)); when 53 => b := hex(s_lba(19 downto 16));
                    when 54 => b := hex(s_lba(15 downto 12)); when 55 => b := hex(s_lba(11 downto 8));
                    when 56 => b := hex(s_lba(7 downto 4));   when 57 => b := hex(s_lba(3 downto 0));
                    when 58 => b := ch(CR);   when 59 => b := ch(LF);
                    when 60 => b := ch(CR);
                    when others => b := ch(LF);
                end case;
                tx_byte <= b;
                if tx_ready = '1' and cpu_busy = '0' then tx_stb <= '1'; end if;
            end if;
        end if;
    end process;
end architecture rtl;
