library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- vid_probe_20k -- the 20K half of the video-return-path probe (doc/GPU.md, step 2b).
--
-- It drives the video bundle of BUS.md 9a exactly as the GPU will: PCLK, HS, VS and
-- VD[7:0], 1024x768@60 with the VESA totals 1344 x 806 (the console's timing), from
-- a 64.8 MHz pixel clock made by the rPLL (27 MHz x 12/5, -0.3 % of 65 MHz, which
-- the panel's scaler cannot notice: it takes 1344 samples per line whatever the
-- rate). PCLK leaves the chip on CLKOUTP, the same clock shifted 202.5 degrees (eye centre measured 2026-11-22), so
-- its rising edge lands in the MIDDLE of every data bit at the host, which samples
-- on it -- the sdram20k trick (source-synchronous, centre-aligned).
--
-- The picture is the worst case for the eleven wires across the slot, in four
-- horizontal bands of 192 rows, and every band is a SELF-PREDICTING sequence: the
-- receiver computes each pixel from the previous one, so it needs no pixel-exact
-- alignment, only to know which band a row is in:
--   band 0  rows   0..191  00 FF 00 FF ..    all eight lines reverse every pixel
--   band 1  rows 192..383  55 AA 55 AA ..    the same, neighbours in antiphase
--   band 2  rows 384..575  01 02 04 .. 80 01 one line at a time, the others quiet
--   band 3  rows 576..767  an 8-bit LFSR seeded from the row number: noise
-- VD is 0 during blanking. One bit error shows at the receiver as exactly two
-- mismatches: the pixel itself and the one predicted from it.
--
-- A probe, not a bus node: it has no kbus_alive and must never go into the flash;
-- it drives none of the bus pads and needs no OS. SRAM load only. Heartbeat:
-- "VT <frames, hex>" on the module's UART (115200) every 64 frames. PA_EN is held
-- low so the module's own I2S amplifier stays mute whatever its pins carry.

entity vid_probe_20k is
    port (
        clk_27mhz : in  std_logic;
        pclk      : out std_logic;                      -- centre-aligned pixel clock
        hs        : out std_logic;                      -- negative sync
        vs        : out std_logic;                      -- negative sync
        vd        : out std_logic_vector(7 downto 0);   -- palette index
        pa_en     : out std_logic;                      -- the module's amplifier: off
        uart_txd  : out std_logic);
end vid_probe_20k;

architecture rtl of vid_probe_20k is
    -- 1024x768@60, VESA totals (vga_probe.vhdl tells why the totals matter)
    constant H_VIS_S : integer := 3;
    constant H_VIS_E : integer := 3 + 1024;
    constant H_SYN_S : integer := 1051;
    constant H_SYN_E : integer := 1187;
    constant H_TOT   : integer := 1344;
    constant V_VIS_E : integer := 768;
    constant V_SYN_S : integer := 771;
    constant V_SYN_E : integer := 777;
    constant V_TOT   : integer := 806;

    component rPLL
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
    end component;

    signal vclk, pclk_pad, lock : std_logic;
    signal fx    : unsigned(10 downto 0) := (others => '0');
    signal vy    : unsigned(9 downto 0)  := (others => '0');
    signal frame : unsigned(15 downto 0) := (others => '0');

    -- stage 1: this pixel's syncs, window, band, seed
    signal hs1, vs1     : std_logic := '1';
    signal act1, first1 : std_logic := '0';
    signal band1        : unsigned(1 downto 0) := "00";
    signal seed1        : std_logic_vector(7 downto 0) := x"01";
    -- stage 2: the sequence, aligned with the syncs
    signal hs2, vs2     : std_logic := '1';
    signal seq, vd2     : std_logic_vector(7 downto 0) := (others => '0');

    -- heartbeat, 27 MHz domain
    signal hb_tog   : std_logic := '0';
    signal hb_s     : std_logic_vector(2 downto 0) := "000";
    signal hb_pos   : integer range 0 to 9 := 9;          -- 9 = idle
    signal hb_frame : unsigned(15 downto 0) := (others => '0');
    signal tx_stb, tx_busy : std_logic := '0';
    signal tx_data  : std_logic_vector(7 downto 0) := (others => '0');

    function lfsr8(s : std_logic_vector(7 downto 0)) return std_logic_vector is
    begin   -- x^8 + x^6 + x^5 + x^4 + 1, maximal: 255 states, 0 excluded
        return s(6 downto 0) & (s(7) xor s(5) xor s(4) xor s(3));
    end function;

    function hexc(n : unsigned(3 downto 0)) return std_logic_vector is
    begin
        if n < 10 then return std_logic_vector(to_unsigned(48 + to_integer(n), 8));
        else return std_logic_vector(to_unsigned(55 + to_integer(n), 8)); end if;
    end function;
begin
    -- 27 MHz x 12 / 5 = 64.8 MHz; VCO = 64.8 x 16 = 1037 MHz (500..1250). CLKOUT clocks the
    -- raster, CLKOUTP (PSDA "1000" = 180 degrees) is the PCLK pad.
    pll : rPLL
        generic map (FCLKIN => "27", DEVICE => "GW2AR-18C",
                     IDIV_SEL => 4, FBDIV_SEL => 11, ODIV_SEL => 16,
                     PSDA_SEL => "1001", DUTYDA_SEL => "1000")   -- 202.5 deg: the eye centre measured on the carrier (GPU.md 3)
        port map (CLKIN => clk_27mhz, CLKFB => '0',
                  IDSEL => "000000", FBDSEL => "000000", ODSEL => "000000",
                  RESET => '0', RESET_P => '0',
                  PSDA => "0000", FDLY => "0000", DUTYDA => "0000",
                  LOCK => lock, CLKOUT => vclk,
                  CLKOUTD => open, CLKOUTP => pclk_pad, CLKOUTD3 => open);
    pclk  <= pclk_pad;
    pa_en <= '0';

    process (vclk)
        variable nxt : std_logic_vector(7 downto 0);
    begin
        if rising_edge(vclk) then
            -- the raster
            if fx = H_TOT - 1 then
                fx <= (others => '0');
                if vy = V_TOT - 1 then
                    vy <= (others => '0');
                    frame <= frame + 1;
                    if frame(5 downto 0) = "111111" then hb_tog <= not hb_tog; end if;
                else
                    vy <= vy + 1;
                end if;
            else
                fx <= fx + 1;
            end if;

            -- stage 1
            if fx >= H_SYN_S and fx < H_SYN_E then hs1 <= '0'; else hs1 <= '1'; end if;
            if vy >= V_SYN_S and vy < V_SYN_E then vs1 <= '0'; else vs1 <= '1'; end if;
            if fx >= H_VIS_S and fx < H_VIS_E and vy < V_VIS_E then act1 <= '1'; else act1 <= '0'; end if;
            if fx = H_VIS_S then first1 <= '1'; else first1 <= '0'; end if;
            if    vy < 192 then band1 <= "00";
            elsif vy < 384 then band1 <= "01";
            elsif vy < 576 then band1 <= "10";
            else                band1 <= "11"; end if;
            if vy(7 downto 0) = 0 then seed1 <= x"01";
            else seed1 <= std_logic_vector(vy(7 downto 0)); end if;

            -- stage 2
            hs2 <= hs1; vs2 <= vs1;
            if act1 = '1' then
                if first1 = '1' then
                    case band1 is
                        when "00"   => nxt := x"00";
                        when "01"   => nxt := x"55";
                        when "10"   => nxt := x"01";
                        when others => nxt := seed1;
                    end case;
                else
                    case band1 is
                        when "00" | "01" => nxt := not seq;
                        when "10"        => nxt := seq(6 downto 0) & seq(7);
                        when others      => nxt := lfsr8(seq);
                    end case;
                end if;
                seq <= nxt; vd2 <= nxt;
            else
                vd2 <= (others => '0');
            end if;
        end if;
    end process;

    hs  <= hs2;
    vs  <= vs2;
    vd  <= vd2;

    -- heartbeat: "VT hhhh" CR LF every 64 frames (frame is stable for 64 frames
    -- after the toggle, so the domain crossing needs only the toggle synchroniser)
    utx : entity work.probe_uart_tx
        generic map (CLK_HZ => 27000000, BAUD => 115200)
        port map (clk => clk_27mhz, data => tx_data, stb => tx_stb, busy => tx_busy, txd => uart_txd);

    process (clk_27mhz)
    begin
        if rising_edge(clk_27mhz) then
            hb_s <= hb_s(1 downto 0) & hb_tog;
            tx_stb <= '0';
            if hb_pos = 9 then
                if hb_s(2) /= hb_s(1) then hb_frame <= frame; hb_pos <= 0; end if;
            elsif tx_busy = '0' and tx_stb = '0' then
                case hb_pos is
                    when 0      => tx_data <= x"56";                     -- V
                    when 1      => tx_data <= x"54";                     -- T
                    when 2      => tx_data <= x"20";
                    when 3      => tx_data <= hexc(hb_frame(15 downto 12));
                    when 4      => tx_data <= hexc(hb_frame(11 downto 8));
                    when 5      => tx_data <= hexc(hb_frame(7 downto 4));
                    when 6      => tx_data <= hexc(hb_frame(3 downto 0));
                    when 7      => tx_data <= x"0D";
                    when others => tx_data <= x"0A";
                end case;
                tx_stb <= '1';
                hb_pos <= hb_pos + 1;
            end if;
        end if;
    end process;
end rtl;
