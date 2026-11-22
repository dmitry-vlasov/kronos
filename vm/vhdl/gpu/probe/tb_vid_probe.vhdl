library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

-- tb_vid_probe -- vid_probe_20k -> a modelled slot (2 ns of wire, a little skew per
-- line, fault injection) -> vid_probe_ocb. The checks use nothing inside the two
-- designs: the card's own pads give the frame and row for the fault injection, and
-- the host's UART REPORTS, decoded and parsed here exactly as the user will read
-- them on the console, give the counters. Three phases:
--   A  the second report (two frames compared): no mismatch, l=1344, f=806;
--   B  one bit flipped for exactly one pixel in row 300 (band 1): the next report
--      shows exactly two mismatches, in band 1 and nowhere else;
--   C  VD5 stuck low for one whole frame: every band counts thousands.
-- Run with run_probe_sim.sh (ghdl-llvm; ~130 ms of simulated time).
entity tb_vid_probe is
end tb_vid_probe;

architecture sim of tb_vid_probe is
    constant PCLK_T : time := 15432 ps;                 -- 64.8 MHz
    signal clk27, clk21 : std_logic := '0';
    signal finished     : boolean := false;
    -- the card's pads
    signal pclk_c, hs_c, vs_c, pa_en, tx_c : std_logic;
    signal vd_c  : std_logic_vector(7 downto 0);
    -- the slot's faults
    signal flip, stuck : std_logic_vector(7 downto 0) := (others => '0');
    -- the host's pins
    signal pclk_h, hs_h, vs_h, tx_h : std_logic;
    signal vd_h  : std_logic_vector(7 downto 0);
    signal led_h : std_logic_vector(8 downto 0);
    signal r, g, bl : std_logic_vector(5 downto 0);
    signal hsync, vsync : std_logic;
    -- the raster position, from the card's pads: l = HS rising edges since VS
    signal tb_l     : integer := 0;
    signal tb_frame : integer := 0;
    -- the last host report, parsed
    signal rep_count : integer := 0;
    signal rep_l, rep_f : integer := 0;
    signal rep_n, rep_e0, rep_e1, rep_e2, rep_e3 : integer := 0;
begin
    clk27 <= not clk27 after 18518 ps when not finished else '0';
    clk21 <= not clk21 after 23280 ps when not finished else '0';

    card : entity work.vid_probe_20k
        port map (clk_27mhz => clk27, pclk => pclk_c, hs => hs_c, vs => vs_c, vd => vd_c,
                  pa_en => pa_en, uart_txd => tx_c);

    -- the slot: pad, 100 R, contact, trace; the lines do not arrive together
    pclk_h <= transport pclk_c after 2000 ps;
    hs_h   <= transport hs_c   after 2300 ps;
    vs_h   <= transport vs_c   after 2100 ps;
    slot : for i in 0 to 7 generate
        vd_h(i) <= transport ((vd_c(i) xor flip(i)) and not stuck(i)) after (1800 + 150 * i) * 1 ps;
    end generate;

    host : entity work.vid_probe_ocb
        generic map (REPORT_CLKS => 21477270 / 40)        -- a report every 25 ms
        port map (clk => clk21, rst_n => '1', pclk => pclk_h, hs_i => hs_h, vs_i => vs_h,
                  vd_i => vd_h, vga_hsync => hsync, vga_vsync => vsync,
                  vga_r => r, vga_g => g, vga_b => bl, uart_txd => tx_h, led => led_h);

    raster : process (hs_c, vs_c)
    begin
        if rising_edge(vs_c) then
            tb_l <= 0; tb_frame <= tb_frame + 1;
        elsif rising_edge(hs_c) then
            tb_l <= tb_l + 1;
        end if;
    end process;

    -- the host's console line, decoded and parsed:
    -- VP l=0540 f=0326 n=XXXXXXXX e=XXXXXXXX XXXXXXXX XXXXXXXX XXXXXXXX
    host_rx : process
        constant BT : time := 1 sec / 57600;
        variable v : integer; variable l : string(1 to 80); variable k : integer := 0;
        function hexval(s : string) return integer is
            variable n : integer := 0;
        begin
            for i in s'range loop
                n := n * 16;
                if s(i) >= '0' and s(i) <= '9' then n := n + character'pos(s(i)) - character'pos('0');
                else n := n + character'pos(s(i)) - character'pos('A') + 10; end if;
            end loop;
            return n;
        end function;
    begin
        wait until falling_edge(tx_h);
        wait for BT / 2; v := 0;
        for i in 0 to 7 loop wait for BT; if tx_h = '1' then v := v + 2 ** i; end if; end loop;
        wait for BT / 2;
        if v = 10 then
            report "host: " & l(1 to k);
            if k = 65 and l(1 to 5) = "VP l=" then
                rep_l  <= hexval(l(6 to 9));   rep_f  <= hexval(l(13 to 16));
                rep_n  <= hexval(l(20 to 27)); rep_e0 <= hexval(l(31 to 38));
                rep_e1 <= hexval(l(40 to 47)); rep_e2 <= hexval(l(49 to 56));
                rep_e3 <= hexval(l(58 to 65)); rep_count <= rep_count + 1;
            else
                report "host: a line of unexpected shape" severity error;
            end if;
            k := 0;
        elsif v /= 13 and k < 80 then
            k := k + 1; l(k) := character'val(v);
        end if;
    end process;

    card_rx : process
        constant BT : time := 1 sec / 115200;
        variable v : integer; variable l : string(1 to 80); variable k : integer := 0;
    begin
        wait until falling_edge(tx_c);
        wait for BT / 2; v := 0;
        for i in 0 to 7 loop wait for BT; if tx_c = '1' then v := v + 2 ** i; end if; end loop;
        wait for BT / 2;
        if v = 10 then report "card: " & l(1 to k); k := 0;
        elsif v /= 13 and k < 80 then k := k + 1; l(k) := character'val(v); end if;
    end process;

    check : process
        variable nf : integer := 0;
        variable e1_before : integer;
        procedure expect(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg;
            else report "FAIL: " & msg severity error; nf := nf + 1; end if;
        end procedure;
        procedure next_report is
            variable c : integer;
        begin
            c := rep_count;
            wait until rep_count = c + 1;
        end procedure;
        impure function counts return string is
        begin
            return integer'image(rep_e0) & " " & integer'image(rep_e1) & " " &
                   integer'image(rep_e2) & " " & integer'image(rep_e3);
        end function;
    begin
        -- A: the host syncs at the first VS edge (in frame 0, ~13 ms); report 2 (50 ms)
        -- has frames 1 and 2 compared in full
        next_report; next_report;
        expect(rep_n > 1000000, "A: pixels were compared (n = " & integer'image(rep_n) & ")");
        expect(rep_e0 = 0 and rep_e1 = 0 and rep_e2 = 0 and rep_e3 = 0,
               "A: clean link, no mismatch in two frames (e = " & counts & ")");
        expect(rep_l = 1344, "A: 1344 PCLK per line measured (" & integer'image(rep_l) & ")");
        expect(rep_f = 806, "A: 806 lines per frame measured (" & integer'image(rep_f) & ")");
        -- B: one bit of one pixel in row 300 (band 1) of the next frame, for exactly
        -- one pixel period aligned to the card's clock (data changes on pclk's
        -- falling edge, the host samples on its rising edge)
        e1_before := rep_e1;
        wait until tb_l = 300 + 29;
        wait for (160 + 500) * PCLK_T;
        wait until falling_edge(pclk_c);
        flip(3) <= '1';
        wait until falling_edge(pclk_c);
        flip(3) <= '0';
        next_report;
        expect(rep_e1 - e1_before = 2,
               "B: one flipped bit = exactly two mismatches in band 1 (e = " & counts & ")");
        expect(rep_e0 = 0 and rep_e2 = 0 and rep_e3 = 0, "B: none in the other bands");
        -- C: VD5 held low through one whole frame, then two reports later everything
        -- has been counted
        wait until tb_l = 0;
        stuck(5) <= '1';
        wait until tb_l = 0;
        stuck(5) <= '0';
        next_report; next_report;
        expect(rep_e0 > 1000 and rep_e1 > 1000 and rep_e2 > 1000 and rep_e3 > 1000,
               "C: a stuck line counts in every band (e = " & counts & ")");
        if nf = 0 then report "ALL PASS"; else report integer'image(nf) & " FAILED" severity error; end if;
        finished <= true;
        -- the rPLL model's clock never stops, so end the run here
        stop;
        wait;
    end process;
end sim;
