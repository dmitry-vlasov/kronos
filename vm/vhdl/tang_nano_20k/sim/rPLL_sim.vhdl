library ieee;
use ieee.std_logic_1164.all;

-- Behavioural rPLL for GHDL only (Gowin ships no simulation model for the hard
-- primitive). CLKOUT = FCLKIN * (FBDIV_SEL+1) / (IDIV_SEL+1), and CLKOUTP is
-- the same clock shifted by PSDA_SEL x 22.5 degrees -- the 20K top uses that
-- shift (180 degrees) as the SDRAM's clock, so it has to be real here. LOCK
-- rises after 10 us. FCLKIN must be a whole number of MHz ("27").
entity rPLL is
    generic (
        FCLKIN : string := "100.0"; DEVICE : string := "GW1N-4";
        DYN_IDIV_SEL : string := "false"; IDIV_SEL : integer := 0;
        DYN_FBDIV_SEL : string := "false"; FBDIV_SEL : integer := 0;
        DYN_ODIV_SEL : string := "false"; ODIV_SEL : integer := 8;
        PSDA_SEL : string := "0000"; DYN_DA_EN : string := "false";
        DUTYDA_SEL : string := "1000";
        CLKOUT_FT_DIR : bit := '1'; CLKOUTP_FT_DIR : bit := '1';
        CLKOUT_DLY_STEP : integer := 0; CLKOUTP_DLY_STEP : integer := 0;
        CLKOUTD3_SRC : string := "CLKOUT"; CLKFB_SEL : string := "internal";
        CLKOUT_BYPASS : string := "false"; CLKOUTP_BYPASS : string := "false";
        CLKOUTD_BYPASS : string := "false"; CLKOUTD_SRC : string := "CLKOUT";
        DYN_SDIV_SEL : integer := 2);
    port (
        CLKIN : in std_logic; CLKFB : in std_logic := '0';
        IDSEL, FBDSEL, ODSEL : in std_logic_vector(5 downto 0);
        RESET : in std_logic := '0'; RESET_P : in std_logic := '0';
        PSDA, FDLY, DUTYDA : in std_logic_vector(3 downto 0);
        LOCK, CLKOUT, CLKOUTD, CLKOUTP, CLKOUTD3 : out std_logic);
end rPLL;

architecture sim of rPLL is
    function mhz(s : string) return integer is
        variable v : integer := 0;
    begin
        for i in s'range loop
            exit when s(i) = '.';
            v := v * 10 + character'pos(s(i)) - character'pos('0');
        end loop;
        return v;
    end function;

    function bits4(s : string) return integer is
        variable v : integer := 0;
    begin
        for i in s'range loop
            v := v * 2;
            if s(i) = '1' then v := v + 1; end if;
        end loop;
        return v;
    end function;

    -- period in ps: 1e6 / (MHz * (FBDIV+1) / (IDIV+1))
    constant PERIOD_PS : integer :=
        (1000000 * (IDIV_SEL + 1)) / (mhz(FCLKIN) * (FBDIV_SEL + 1));
    constant HALF  : time := (PERIOD_PS / 2) * 1 ps;
    constant SHIFT : time := (PERIOD_PS * bits4(PSDA_SEL) / 16) * 1 ps;
    signal c : std_logic := '0';
begin
    c <= not c after HALF;
    CLKOUT   <= c;
    CLKOUTP  <= transport c after SHIFT;
    CLKOUTD  <= c;
    CLKOUTD3 <= c;
    LOCK     <= '0', '1' after 10 us;
end architecture sim;
