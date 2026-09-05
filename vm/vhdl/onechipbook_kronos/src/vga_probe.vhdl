library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- VGA test-pattern bitstream for the OneChipBook (Cyclone EP1C12 / Quartus 11).
--
-- WHY THIS EXISTS: the VGA console showed horizontal, line-scan-like noise on
-- 2026-09-05. Flashing the previous bitstream back showed the SAME noise, so the
-- FPGA design was already exonerated -- but "exonerated" is not "diagnosed", and
-- the text console is far too complicated to reason about a picture with (a CPU,
-- SDRAM, a cache, a text RAM, a font ROM and a scroll engine all feeding it).
--
-- This project takes every one of those away. It is a pixel counter and a
-- pattern generator, nothing else: no CPU, no SDRAM, no memory of any kind.
-- The video TIMING is character-for-character the same as vga_console's, so the
-- monitor sees exactly the signal it normally does.
--
-- THE DECISIVE TEST IS PATTERN 0 (all switches open) -- a full black screen.
-- Every RGB pin then sits STATIC at 0 and nothing in the FPGA switches on them.
-- Noise still visible there cannot be coming from the video logic: look at the
-- cable and its ground, the monitor, and the 3.3 V rail (the ESP-01S in P15 is
-- a 2.4 GHz transmitter drawing ~300 mA in bursts, and the RGB ladder is
-- referenced to that rail). Pattern 1 is the same test at the other DC extreme.
--
-- Then walk up: 3 (1-pixel checkerboard) is the worst case for simultaneous
-- switching -- 18 outputs reversing every pixel at 64.43 MHz -- and 4 alternates
-- whole SCAN LINES, which is the pattern that makes a line-rate fault obvious.
-- If 0 and 1 are clean and 3 or 4 is not, the fault IS in the video output path
-- (drive strength, ground bounce, the ladder), not in the cable.
--
-- DIP switches, closed = 0 (they have weak pull-ups, so all-open = pattern 0):
--   0  black          all 18 pins static low   <- start here
--   1  white          all 18 pins static high
--   2  colour bars    8 vertical bars
--   3  checkerboard   1x1 pixels, maximum switching
--   4  line stripes   alternate scan lines black/white
--   5  cell grid      the 8x14 text-cell lattice, white on black
--   6  grey ramp      left to right, all 64 levels per channel
--   7  ruler          one white column every 64 pixels
--
--   LED1 blinks at the frame rate (proof the pixel clock runs), LED2..4 show
--   the pattern number, LED9 is the PLL lock.
--
-- Build and flash:  bash tools/flash.sh vga_probe
-- Put the workstation back with: bash tools/flash.sh kronos_onechip --no-build

entity vga_probe is
    port (
        clk       : in  std_logic;                     -- PIN_28, 21.47727 MHz
        rst_n     : in  std_logic;                     -- PIN_153
        sw        : in  std_logic_vector(7 downto 0);  -- PIN_53..60, closed = '0'
        led       : out std_logic_vector(8 downto 0);
        vga_hsync : out std_logic;
        vga_vsync : out std_logic;
        vga_r     : out std_logic_vector(5 downto 0);
        vga_g     : out std_logic_vector(5 downto 0);
        vga_b     : out std_logic_vector(5 downto 0));
end vga_probe;

architecture rtl of vga_probe is

    -- 1024x768@60, both syncs negative, VESA-EXACT TOTALS.
    --
    -- vga_console shipped with H_TOT = 1328 (a 8-pixel front porch instead of
    -- 24) and V_TOT = 808. That is what made the built-in panel band: its scaler
    -- locks a sampling PLL to hsync and then produces what the STANDARD says a
    -- 1024x768 line holds -- 1344 samples. Fed 1328, it slips 16 pixels of phase
    -- every line, which across the 1024 visible pixels accumulates to
    -- 1024*16/1344 = 12.2 beat bands, and drags the sampling instant through the
    -- pixel so fine detail (text!) is sometimes sampled right on its edges.
    --
    -- The 64.43 MHz pixel clock (x3 of the 21.477 MHz oscillator, versus the
    -- standard 65 MHz) is NOT the problem and needs no fixing: the scaler derives
    -- its sample rate from hsync x 1344, so as long as OUR total is 1344 too,
    -- every sample lands on the centre of one of our pixels. Only the ratios
    -- matter. The cost is refresh: 47.94 kHz / 59.48 Hz instead of 48.52 / 60.05.
    constant H_VIS_S : integer := 3;
    constant H_VIS_E : integer := 3 + 1024;         -- 1027
    constant H_SYN_S : integer := 1051;             -- front porch 24 (VESA)
    constant H_SYN_E : integer := 1187;             -- sync 136 (VESA)
    constant H_TOT   : integer := 1344;             -- back porch 160 (VESA)
    constant V_VIS_E : integer := 768;
    constant V_SYN_S : integer := 771;              -- front porch 3 (VESA)
    constant V_SYN_E : integer := 777;              -- sync 6 (VESA)
    constant V_TOT   : integer := 806;              -- back porch 29 (VESA)

    constant CELL_W  : integer := 8;
    constant CELL_H  : integer := 14;

    signal pclk    : std_logic;
    signal locked  : std_logic;
    signal reset   : std_logic := '1';
    signal rst_s   : std_logic_vector(2 downto 0) := (others => '0');

    signal fx      : std_logic_vector(10 downto 0) := (others => '0');
    signal vy      : std_logic_vector(10 downto 0) := (others => '0');
    signal hs, vs  : std_logic := '1';
    signal active  : std_logic := '0';
    signal px      : std_logic_vector(10 downto 0);    -- visible x
    signal frame   : std_logic_vector(5 downto 0) := (others => '0');

    signal pat_s   : std_logic_vector(2 downto 0) := (others => '0');
    signal pat     : integer range 0 to 7 := 0;
    -- the text-cell row counter, so pattern 5 needs no `mod 14` divider
    signal cell_y  : integer range 0 to CELL_H - 1 := 0;

    signal r_i, g_i, b_i : std_logic_vector(5 downto 0) := (others => '0');

begin

    -- The pixel clock is the same x3 of the 21.477 MHz oscillator the console
    -- uses (64.43 MHz), from the same entity, so the monitor cannot tell this
    -- bitstream and the workstation apart by timing.
    vpll : entity work.video_pll
        generic map (USE_PLL => true)
        port map (inclk => clk, pclk => pclk, locked => locked);

    process (pclk)
    begin
        if rising_edge(pclk) then
            rst_s <= rst_s(1 downto 0) & rst_n;
            reset <= not rst_s(2);
            pat_s <= not sw(2 downto 0);        -- closed = '0' = selected
        end if;
    end process;

    pat <= conv_integer(pat_s);
    px  <= fx - H_VIS_S;

    -- ---------------------------------------------------------- pixel counters
    process (pclk)
    begin
        if rising_edge(pclk) then
            if reset = '1' then
                fx <= (others => '0'); vy <= (others => '0');
            elsif fx = H_TOT - 1 then
                fx <= (others => '0');
                if vy = V_TOT - 1 then
                    vy <= (others => '0');
                    frame <= frame + 1;
                else
                    vy <= vy + 1;
                end if;
            else
                fx <= fx + 1;
            end if;

            -- text-cell row, advanced with vy and re-zeroed each frame
            if reset = '1' then
                cell_y <= 0;
            elsif fx = H_TOT - 1 then
                if vy = V_TOT - 1 then
                    cell_y <= 0;
                elsif cell_y = CELL_H - 1 then
                    cell_y <= 0;
                else
                    cell_y <= cell_y + 1;
                end if;
            end if;

            if fx >= H_SYN_S and fx < H_SYN_E then hs <= '0'; else hs <= '1'; end if;
            if vy >= V_SYN_S and vy < V_SYN_E then vs <= '0'; else vs <= '1'; end if;
            if fx >= H_VIS_S and fx < H_VIS_E and vy < V_VIS_E then
                active <= '1';
            else
                active <= '0';
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------- pattern
    -- Registered, so the RGB pins are driven straight off flip-flops and the
    -- DAC never sees a combinational glitch. One pixel of pipeline delay is
    -- irrelevant to a test pattern.
    process (pclk)
        variable rr, gg, bb : std_logic_vector(5 downto 0);
    begin
        if rising_edge(pclk) then
            rr := (others => '0'); gg := (others => '0'); bb := (others => '0');
            if active = '1' then
                case pat is
                    when 0 =>                                   -- black
                        null;
                    when 1 =>                                   -- white
                        rr := (others => '1'); gg := (others => '1'); bb := (others => '1');
                    when 2 =>                                   -- colour bars
                        if px(9) = '1' then rr := (others => '1'); end if;
                        if px(8) = '1' then gg := (others => '1'); end if;
                        if px(7) = '1' then bb := (others => '1'); end if;
                    when 3 =>                                   -- 1x1 checkerboard
                        if (px(0) xor vy(0)) = '1' then
                            rr := (others => '1'); gg := (others => '1'); bb := (others => '1');
                        end if;
                    when 4 =>                                   -- alternate scan lines
                        if vy(0) = '1' then
                            rr := (others => '1'); gg := (others => '1'); bb := (others => '1');
                        end if;
                    when 5 =>                                   -- text-cell lattice
                        if px(2 downto 0) = "000" or cell_y = 0 then
                            rr := (others => '1'); gg := (others => '1'); bb := (others => '1');
                        end if;
                    when 6 =>                                   -- grey ramp
                        rr := px(9 downto 4); gg := px(9 downto 4); bb := px(9 downto 4);
                    when others =>                              -- ruler
                        if px(5 downto 0) = "000000" then
                            rr := (others => '1'); gg := (others => '1'); bb := (others => '1');
                        end if;
                end case;
            end if;
            r_i <= rr; g_i <= gg; b_i <= bb;
        end if;
    end process;

    vga_hsync <= hs;
    vga_vsync <= vs;
    vga_r     <= r_i;
    vga_g     <= g_i;
    vga_b     <= b_i;

    led(0) <= frame(0);            -- ~30 Hz blink: the pixel clock is running
    led(3 downto 1) <= pat_s;
    led(7 downto 4) <= (others => '0');
    led(8) <= locked;

end rtl;
