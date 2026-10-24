-- wirecheck_20k -- proves the carrier's wiring between the OneChipBook's internal
-- slot and the Tang Nano 20K, with no bus logic involved: the host runs its
-- expansion_beacon bitstream (every slot line sends its own Cyclone pin number,
-- "Pddd\r\n" at 2400 8N1), the 20K listens on all 15 bus pins at once and
-- prints, once a second on its UART (115200), what each pin hears against what
-- the wiring table of doc/BUS.md section 5b says it should hear:
--
--   77:144 ok 76:178 ok 48:175 ok ... 41:122 ok 42:123 ok 86:--- ok | ALL OK
--
--   ddd   the beacon frame decoded on that pin     ---  no edge at all, line high (idle)
--   LOW   no edge, line low (shorted, or a dead driver)   ???  edges but no valid frame
--   (a stuck-low line also raises framing errors inside the receiver; only edges count)
--   ok / !!  as expected / not. 86 (RST#) is the beacon's own reset input and
--   must read "---". The series 47 R do not disturb the beacon.
-- The 20K's buttons face the carrier, so there is no reset but power-on; the LEDs
-- face it too, so the UART line is the only output.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity wirecheck_20k is
    generic (
        CLK_HZ      : positive := 27000000;
        BAUD        : positive := 115200;
        PERIOD_CLKS : positive := 27000000);          -- one report per second
    port (
        clk     : in  std_logic;
        w       : in  std_logic_vector(14 downto 0);  -- the bus pins, order as PINS below
        uart_tx : out std_logic);
end wirecheck_20k;

architecture rtl of wirecheck_20k is
    constant NL : integer := 15;
    type int_arr is array (0 to NL - 1) of integer;
    -- 20K pin, and the Cyclone pin the beacon must be heard from (0 = must be idle)
    constant PINS   : int_arr := (77, 76, 48, 74, 73, 72, 71, 27, 28, 29, 30, 31, 41, 42, 86);
    constant EXPECT : int_arr := (144, 178, 175, 176, 162, 163, 164, 165, 166, 167, 168, 169, 122, 123, 0);

    type bcd_arr is array (0 to NL - 1) of std_logic_vector(11 downto 0);
    signal digits : bcd_arr;
    signal good, bad, edge, level : std_logic_vector(NL - 1 downto 0);
    signal clear : std_logic := '0';

    -- the snapshot the reporter prints: 3 characters of value, 1 bit of verdict
    type ch_arr is array (0 to NL - 1) of std_logic_vector(23 downto 0);
    signal snap_val : ch_arr := (others => (others => '0'));
    signal snap_ok  : std_logic_vector(NL - 1 downto 0) := (others => '0');
    signal wrong_n  : integer range 0 to NL := 0;

    signal tick : integer range 0 to PERIOD_CLKS - 1 := 0;
    signal want : std_logic := '0';                   -- a report is pending

    -- the UART transmitter
    constant DIV : positive := CLK_HZ / BAUD;
    signal divc : integer range 0 to DIV - 1 := 0;
    signal bitc : integer range 0 to 9 := 0;
    signal sh   : std_logic_vector(9 downto 0) := (others => '1');
    signal sending : std_logic := '0';
    -- the formatter: 10 characters per line, then "| " + verdict + CR LF
    signal li   : integer range 0 to NL := 0;          -- NL = the tail
    signal sub  : integer range 0 to 11 := 0;
    signal active : std_logic := '0';

    function dig(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(48 + n, 8));
    end function;
    function bcd3(v : std_logic_vector(11 downto 0)) return std_logic_vector is
    begin
        return (x"3" & v(11 downto 8)) & (x"3" & v(7 downto 4)) & (x"3" & v(3 downto 0));
    end function;
    function exp_bcd(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n / 100, 4)) & std_logic_vector(to_unsigned((n / 10) mod 10, 4))
               & std_logic_vector(to_unsigned(n mod 10, 4));
    end function;
begin
    uart_tx <= sh(0);

    g_rx : for i in 0 to NL - 1 generate
        rx : entity work.beacon_rx
            generic map (BIT_CLKS => CLK_HZ / 2400)
            port map (clk => clk, rst => '0', rx => w(i), clear => clear,
                      digits => digits(i), good => good(i), bad => bad(i), edge => edge(i), level => level(i));
    end generate;

    -- once a period: judge every line, clear the flags, ask for a report
    process (clk)
        variable n : integer range 0 to NL;
    begin
        if rising_edge(clk) then
            clear <= '0';
            if tick = PERIOD_CLKS - 1 then
                tick <= 0;
                n := 0;
                for i in 0 to NL - 1 loop
                    if good(i) = '1' then
                        snap_val(i) <= bcd3(digits(i));
                        if EXPECT(i) /= 0 and digits(i) = exp_bcd(EXPECT(i)) then
                            snap_ok(i) <= '1';
                        else
                            snap_ok(i) <= '0'; n := n + 1;
                        end if;
                    elsif edge(i) = '1' then                            -- it moved, but said nothing valid
                        snap_val(i) <= x"3F3F3F";                       -- ???
                        snap_ok(i) <= '0'; n := n + 1;
                    elsif level(i) = '1' then
                        snap_val(i) <= x"2D2D2D";                       -- ---
                        if EXPECT(i) = 0 then
                            snap_ok(i) <= '1';
                        else
                            snap_ok(i) <= '0'; n := n + 1;
                        end if;
                    else
                        snap_val(i) <= x"4C4F57";                       -- LOW
                        snap_ok(i) <= '0'; n := n + 1;
                    end if;
                end loop;
                wrong_n <= n;
                clear <= '1';
                want  <= '1';
            else
                tick <= tick + 1;
            end if;
            if active = '1' then
                want <= '0';
            end if;
        end if;
    end process;

    -- the reporter: N lines of 10 characters, then "| ALL OK" or "| nn WRONG", CR LF
    process (clk)
        variable ch   : std_logic_vector(7 downto 0);
        variable last : boolean;
    begin
        if rising_edge(clk) then
            if sending = '1' then
                if divc = DIV - 1 then
                    divc <= 0;
                    sh <= '1' & sh(9 downto 1);
                    if bitc = 9 then
                        sending <= '0';
                    else
                        bitc <= bitc + 1;
                    end if;
                else
                    divc <= divc + 1;
                end if;
            elsif active = '0' then
                if want = '1' then
                    active <= '1'; li <= 0; sub <= 0;
                end if;
            else
                last := false;
                if li < NL then
                    case sub is
                        when 0 => ch := dig(PINS(li) / 10);
                        when 1 => ch := dig(PINS(li) mod 10);
                        when 2 => ch := x"3A";                              -- :
                        when 3 => ch := snap_val(li)(23 downto 16);
                        when 4 => ch := snap_val(li)(15 downto 8);
                        when 5 => ch := snap_val(li)(7 downto 0);
                        when 6 => ch := x"20";
                        when 7 => if snap_ok(li) = '1' then ch := x"6F"; else ch := x"21"; end if;   -- o / !
                        when 8 => if snap_ok(li) = '1' then ch := x"6B"; else ch := x"21"; end if;   -- k / !
                        when others => ch := x"20";
                    end case;
                elsif wrong_n = 0 then                                      -- "| ALL OK" CR LF
                    case sub is
                        when 0 => ch := x"7C";
                        when 1 => ch := x"20";
                        when 2 => ch := x"41";
                        when 3 => ch := x"4C";
                        when 4 => ch := x"4C";
                        when 5 => ch := x"20";
                        when 6 => ch := x"4F";
                        when 7 => ch := x"4B";
                        when 8 => ch := x"0D";
                        when others => ch := x"0A"; last := true;
                    end case;
                else                                                        -- "| nn WRONG" CR LF
                    case sub is
                        when 0 => ch := x"7C";
                        when 1 => ch := x"20";
                        when 2 => ch := dig(wrong_n / 10);
                        when 3 => ch := dig(wrong_n mod 10);
                        when 4 => ch := x"20";
                        when 5 => ch := x"57";
                        when 6 => ch := x"52";
                        when 7 => ch := x"4F";
                        when 8 => ch := x"4E";
                        when 9 => ch := x"47";
                        when 10 => ch := x"0D";
                        when others => ch := x"0A"; last := true;
                    end case;
                end if;
                sh <= '1' & ch & '0';
                bitc <= 0; divc <= 0; sending <= '1';
                if last then
                    active <= '0';
                elsif li < NL and sub = 9 then
                    sub <= 0; li <= li + 1;
                else
                    sub <= sub + 1;
                end if;
            end if;
        end if;
    end process;
end rtl;
