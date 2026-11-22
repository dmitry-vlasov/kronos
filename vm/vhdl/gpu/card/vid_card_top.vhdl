-- vid_card_top -- the 20K as a bare console card (step 2c's first silicon test).
--
-- No Kronos, no bus: the rPLL makes the 64.8 MHz pixel clock (and PCLK at the
-- measured eye centre, 202.5 degrees, GPU.md 3), vid_console renders whatever
-- arrives on CON_TX, and a heartbeat "VC hhhh" goes out on the module's own
-- UART once per 64 frames so the USB console shows it is alive. SRAM only: load
-- it with openFPGALoader; the Kronos bitstream with the console inside follows
-- once the host side is proven (build.sh of tang_nano_20k, WITH_VIDEO).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vid_card_top is
    port (
        clk_27mhz : in  std_logic;
        pclk      : out std_logic;                      -- centre-aligned pixel clock
        hs        : out std_logic;
        vs        : out std_logic;
        vd        : out std_logic_vector(7 downto 0);   -- palette index
        con_rx    : in  std_logic;                      -- CON_TX from the host
        pa_en     : out std_logic;                      -- the module's amplifier: off
        uart_txd  : out std_logic);
end vid_card_top;

architecture rtl of vid_card_top is
    component rPLL
        generic (
            FCLKIN : string := "100.0"; DEVICE : string := "GW2AR-18C";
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
            CLKIN, CLKFB, RESET, RESET_P : in std_logic;
            FBDSEL, IDSEL, ODSEL : in std_logic_vector(5 downto 0);
            PSDA, DUTYDA, FDLY : in std_logic_vector(3 downto 0);
            LOCK, CLKOUT, CLKOUTD, CLKOUTP, CLKOUTD3 : out std_logic);
    end component;
    signal vclk, lock : std_logic;
    signal rst_s : std_logic_vector(3 downto 0) := (others => '1');
    signal reset : std_logic;
    signal frame : std_logic;
    signal frames : unsigned(15 downto 0) := (others => '0');
    signal hb_pend : std_logic := '0';
    -- heartbeat text "VC hhhh\r\n"
    signal tx_data : std_logic_vector(7 downto 0);
    signal tx_stb, tx_busy : std_logic := '0';
    signal pos : integer range 0 to 9 := 9;
    function hexc(n : unsigned(3 downto 0)) return std_logic_vector is
        variable v : integer;
    begin
        v := to_integer(n);
        if v < 10 then return std_logic_vector(to_unsigned(48 + v, 8));
        else return std_logic_vector(to_unsigned(55 + v, 8)); end if;
    end function;
begin
    -- 27 MHz x 12 / 5 = 64.8 MHz; CLKOUTP = the same clock 202.5 degrees later = PCLK
    pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW2AR-18C",
                     IDIV_SEL => 4, FBDIV_SEL => 11, ODIV_SEL => 16,
                     PSDA_SEL => "1001", DUTYDA_SEL => "1000")
        port map (CLKIN => clk_27mhz, CLKFB => '0', RESET => '0', RESET_P => '0',
                  FBDSEL => (others => '0'), IDSEL => (others => '0'), ODSEL => (others => '0'),
                  PSDA => (others => '0'), DUTYDA => (others => '0'), FDLY => (others => '0'),
                  LOCK => lock, CLKOUT => vclk, CLKOUTD => open, CLKOUTP => pclk, CLKOUTD3 => open);

    process (vclk)
    begin
        if rising_edge(vclk) then
            rst_s <= rst_s(2 downto 0) & (not lock);
        end if;
    end process;
    reset <= rst_s(3);

    con : entity work.vid_console
        port map (pclk => vclk, reset => reset, rxd => con_rx, hs => hs, vs => vs, vd => vd, frame => frame);

    pa_en <= '0';

    -- heartbeat: the frame count in hex, once per 64 frames, on the module's UART
    utx : entity work.probe_uart_tx
        generic map (CLK_HZ => 64800000, BAUD => 115200)
        port map (clk => vclk, data => tx_data, stb => tx_stb, busy => tx_busy, txd => uart_txd);
    process (vclk)
    begin
        if rising_edge(vclk) then
            tx_stb <= '0';
            if frame = '1' then
                frames <= frames + 1;
                if frames(5 downto 0) = "111111" then hb_pend <= '1'; end if;
            end if;
            if hb_pend = '1' and pos = 9 and tx_busy = '0' then
                hb_pend <= '0'; pos <= 0;
            elsif pos < 9 and tx_busy = '0' and tx_stb = '0' then
                case pos is
                    when 0 => tx_data <= x"56";                    -- V
                    when 1 => tx_data <= x"43";                    -- C
                    when 2 => tx_data <= x"20";
                    when 3 => tx_data <= hexc(frames(15 downto 12));
                    when 4 => tx_data <= hexc(frames(11 downto 8));
                    when 5 => tx_data <= hexc(frames(7 downto 4));
                    when 6 => tx_data <= hexc(frames(3 downto 0));
                    when 7 => tx_data <= x"0D";
                    when others => tx_data <= x"0A";
                end case;
                tx_stb <= '1'; pos <= pos + 1;
            end if;
        end if;
    end process;
end rtl;
