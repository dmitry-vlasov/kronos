library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use std.textio.all;

-- Testbench for vga_console. Two independent checks:
--   1. TIMING -- measures the real line/frame periods and sync widths off the
--      pins and compares them against the VGA 640x480@60 spec. A monitor locks
--      on sync width + line rate, so those are what must be right.
--   2. RENDERING -- reconstructs the pixel stream back into ASCII art and
--      prints it, so the actual glyphs can be READ in the log. This is the only
--      way to be sure the text RAM, the circular scroll window, the font ROM
--      and the 2-stage fetch pipeline all line up; a timing-only check would
--      happily pass with a blank or one-pixel-skewed screen.
-- The tb derives its position from the sync pins alone (counting clocks since
-- hsync, lines since vsync), so vga_console needs no debug ports.

entity tb_vga_console is
end tb_vga_console;

architecture sim of tb_vga_console is
    constant PERIOD : time := 46561 ps;      -- 21.47727 MHz

    signal clk    : std_logic := '0';
    signal reset  : std_logic := '1';
    signal ch     : std_logic_vector(7 downto 0) := (others => '0');
    signal ch_stb : std_logic := '0';
    signal hsync, vsync : std_logic;
    signal r, g, b : std_logic_vector(5 downto 0);
    signal done   : boolean := false;
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    dut : entity work.vga_console
        port map (clk => clk, reset => reset, ch => ch, ch_stb => ch_stb,
                  hsync => hsync, vsync => vsync, r => r, g => g, b => b);

    -- feed a console string, including a newline and a wrap-inducing run
    stim : process
        procedure put(s : string) is
        begin
            for i in s'range loop
                wait until rising_edge(clk);
                ch <= conv_std_logic_vector(character'pos(s(i)), 8);
                ch_stb <= '1';
                wait until rising_edge(clk);
                ch_stb <= '0';
                -- the writer needs a cycle between bytes; real console bytes
                -- are ~175 us apart at 57600 baud
                wait until rising_edge(clk);
            end loop;
        end procedure;
    begin
        wait for PERIOD * 20;
        reset <= '0';
        wait for PERIOD * 2100;          -- let the INIT blank finish (2048 writes)
        put("Kronos");
        put(string'(1 => character'val(10)));   -- LF
        -- exactly COLS wide, so column 63 is occupied: this is what proves the
        -- visible window reaches the last pixel of the last character
        put("MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM");
        -- ESC[3;5H must MOVE the cursor, not print "[3;5H"; then "OK" lands at
        -- row 3 col 5. ESC[K and an ignored ESC[@ must also leave no litter.
        put(string'(1 => character'val(27)));
        put("[3;5H");
        put("OK");
        put(string'(1 => character'val(27)));
        put("[@");
        put(string'(1 => character'val(27)));
        put("[K");
        wait;
    end process;

    -- ---------------------------------------------------------------- checks
    check : process
        variable t_hs, t_hs_prev, t_vs, t_vs_prev : time := 0 ns;
        variable hs_lo : time := 0 ns;
        variable line_p, frame_p, hs_w : time := 0 ns;
        variable c    : integer := 0;    -- clocks since hsync fell
        variable L    : integer := 0;    -- lines since vsync fell
        variable vy, fx : integer;
        variable art  : string(1 to 520);
        variable ln   : line;
        variable measured : boolean := false;
    begin
        -- ---- measure timing over a couple of frames
        wait until falling_edge(hsync);
        t_hs_prev := now;
        wait until rising_edge(hsync);
        hs_w := now - t_hs_prev;
        wait until falling_edge(hsync);
        line_p := now - t_hs_prev;

        wait until falling_edge(vsync);
        t_vs_prev := now;
        wait until falling_edge(vsync);
        frame_p := now - t_vs_prev;

        report "VGA TIMING  line=" & time'image(line_p) &
               "  hsync_width=" & time'image(hs_w) &
               "  frame=" & time'image(frame_p) severity note;
        -- NB: compute vfreq from microseconds -- 1e12 overflows VHDL's 32-bit integer
        report "VGA RATES   hfreq=" & integer'image(1000000000 / (line_p / 1 ns)) &
               " Hz (spec 31469)   vfreq_mHz=" &
               integer'image(1000000000 / (frame_p / 1 us)) &
               " (spec 59940)" severity note;

        assert line_p > 31600 ns and line_p < 31900 ns
            report "FAIL: line period out of VGA range" severity failure;
        assert hs_w > 3700 ns and hs_w < 3950 ns
            report "FAIL: hsync width out of VGA range" severity failure;
        assert frame_p > 16500 us and frame_p < 16850 us
            report "FAIL: frame period out of VGA range" severity failure;

        -- ---- reconstruct the first text row (16 scanlines) as ASCII art.
        -- hsync falls at fx=530 and vsync falls at vy=490, so counting from
        -- those edges gives absolute position: fx = c-152, vy = L-35.
        wait until falling_edge(vsync);
        L := 0;
        loop
            wait until falling_edge(hsync);
            L := L + 1;
            vy := L - 35;
            exit when vy >= 64;
            if vy >= 0 then
                art := (others => ' ');
                c := 0;
                -- Sample MID-pixel, on the falling edge: hsync falls just after
                -- the edge where fx became 530, so the first falling edge after
                -- it sits inside pixel 530, and pixel n is fx = 530+n-682.
                -- Sampling on the rising edge instead reads the value from the
                -- pixel BEFORE the edge and reports the image a pixel skewed.
                for k in 0 to 700 loop
                    wait until falling_edge(clk);
                    fx := c - 152;
                    if fx >= 0 and fx < 520 then
                        if r(0) = '1' then art(fx + 1) := '#'; else art(fx + 1) := '.'; end if;
                    end if;
                    c := c + 1;
                    exit when fx >= 520;
                end loop;
                if vy < 16 then
                    write(ln, string'("ART |") & art(1 to 160));       -- "Kronos"
                elsif vy >= 48 then
                    next;
                elsif vy >= 32 then
                    -- ESC[3;5H is 1-BASED, so it targets screen row 2 (vy 32..47)
                    -- and column 4; "OK" must appear there, with no litter
                    write(ln, string'("ROW2|") & art(1 to 120));
                else
                    -- right edge: columns 60..63 sit at fx 483..514, so anything
                    -- lit at 515+ would mean the window runs past its 512 pixels
                    write(ln, string'("EDGE|") & art(481 to 520));
                end if;
                writeline(std.textio.output, ln);
            end if;
        end loop;

        report "*** PASS: VGA timing within spec and text rendered ***" severity note;
        done <= true;
        wait;
    end process;
end architecture sim;
