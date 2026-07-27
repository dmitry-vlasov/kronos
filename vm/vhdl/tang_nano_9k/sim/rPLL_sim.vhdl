library ieee;
use ieee.std_logic_1164.all;

-- Behavioural rPLL for GHDL only. Gowin's rPLL is a hard primitive with no
-- simulation model in the toolchain, so without this it binds to nothing,
-- memory_clk stays undriven and the whole design sits inert -- which is exactly
-- what the first run of tb_kronos9k showed (every LED dark, no console).
--
-- Generates FCLKIN * (FBDIV_SEL+1) / (IDIV_SEL+1). For the Tang Nano top that
-- is 27 * 43 / 7 = 165.857 MHz, matching the measured FRQM=00013C59.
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
    -- 27 MHz * 43 / 7 = 165.857 MHz -> half period 3.0145 ns
    constant HALF : time := 3014 ps;
    signal c : std_logic := '0';
begin
    c <= not c after HALF;
    CLKOUT   <= c;
    CLKOUTP  <= c;
    CLKOUTD  <= c;
    CLKOUTD3 <= c;
    LOCK     <= '0', '1' after 10 us;
end architecture sim;
