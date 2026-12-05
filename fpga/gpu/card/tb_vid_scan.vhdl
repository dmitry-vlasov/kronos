-- tb_vid_scan -- the scanout engine on the real SDRAM controller and the strict
-- SDRAM model: a DOOM-size image (320x200 at 1B8000h, 80 words per row) and the
-- first rows of a full-resolution one (1024x768 at 1C0000h) are written through
-- the CPU port; the engine is programmed through its registers; the pixel
-- stream is checked against the exact rational scaling on chosen lines; a flip
-- through FB_NEXT takes effect at the next frame; mode 0 passes the console.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_vid_scan is
end tb_vid_scan;

architecture sim of tb_vid_scan is
    constant PERIOD : time := 32407 ps;                 -- 30.857 MHz
    constant PCLK_T : time := 15432 ps;                 -- 64.8 MHz
    signal clk, dclk, pclk : std_logic := '0';
    signal reset : std_logic := '1';
    signal finished : boolean := false;
    -- the CPU port of the controller
    signal adr : std_logic_vector(20 downto 0) := (others => '0');
    signal di, dout : std_logic_vector(31 downto 0) := (others => '0');
    signal we, stb, ack, ready : std_logic := '0';
    -- the line port
    signal ln_req, ln_ack, ln_vld, ln_done : std_logic;
    signal ln_adr : std_logic_vector(20 downto 0);
    signal ln_len : std_logic_vector(7 downto 0);
    signal ln_dat : std_logic_vector(31 downto 0);
    -- the device
    signal cke, csn, rasn, casn, wen : std_logic;
    signal dqm : std_logic_vector(3 downto 0);
    signal a : std_logic_vector(10 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(31 downto 0);
    -- registers
    signal reg_adr : std_logic_vector(5 downto 0) := (others => '0');
    signal reg_di, reg_do : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_stb, reg_we : std_logic := '0';
    signal irq, win_open : std_logic;
    -- the IGD480's memory-mapped registers (igd_regs on the dut's second port)
    signal ig_adr : std_logic_vector(7 downto 0) := (others => '0');
    signal ig_di, ig_do : std_logic_vector(31 downto 0) := (others => '0');
    signal ig_stb, ig_we, ig_vbl, ig_swe, ig_chg : std_logic := '0';
    signal ig_sdat, ig_sq : std_logic_vector(31 downto 0);
    -- pixels
    signal con_vd : std_logic_vector(7 downto 0) := x"A5";
    signal hs, vs : std_logic;
    signal vd : std_logic_vector(7 downto 0);
    signal fails : integer := 0;

    procedure wr(signal adr_s : out std_logic_vector(5 downto 0); signal d : out std_logic_vector(31 downto 0);
                 signal st, w : out std_logic; areg : integer; v : integer) is
    begin
        wait until rising_edge(clk);
        adr_s <= std_logic_vector(to_unsigned(areg, 6)); d <= std_logic_vector(to_unsigned(v, 32)); st <= '1'; w <= '1';
        wait until rising_edge(clk);
        st <= '0'; w <= '0';
    end procedure;
    procedure wrm(signal adr_s : out std_logic_vector(7 downto 0); signal d : out std_logic_vector(31 downto 0);
                  signal st, w : out std_logic; areg : integer; v : integer) is
    begin
        wait until rising_edge(clk);
        adr_s <= std_logic_vector(to_unsigned(areg, 8)); d <= std_logic_vector(to_unsigned(v, 32)); st <= '1'; w <= '1';
        wait until rising_edge(clk);
        st <= '0'; w <= '0';
    end procedure;
    -- the image: pixel (x, y) of image i has value (x + 3*y + 17*i) mod 256; four per word, byte 0 low
    function pix(i, x, y : integer) return integer is
    begin
        return (x + 3 * y + 17 * i) mod 256;
    end function;
    -- the IGD480 test picture: colour index of plane pixel (row r, column c)
    function pix4(r, c : integer) return integer is
    begin
        return ((c / 16) + (r / 8) + 3 * (c mod 3) + r * c) mod 16;
    end function;
    -- plane p, row r, word w: bit b = bit p of the index of pixel 32w+b (LSB first)
    function plane_word(p, r, w : integer) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0);
    begin
        for b in 0 to 31 loop
            if (pix4(r, 32 * w + b) / (2 ** p)) mod 2 = 1 then v(b) := '1'; else v(b) := '0'; end if;
        end loop;
        return v;
    end function;
    function word(i, x4, y : integer) return std_logic_vector is
        variable w : std_logic_vector(31 downto 0);
    begin
        for b in 0 to 3 loop
            w(8 * b + 7 downto 8 * b) := std_logic_vector(to_unsigned(pix(i, 4 * x4 + b, y), 8));
        end loop;
        return w;
    end function;
begin
    clk  <= not clk after PERIOD / 2 when not finished else '0';
    dclk <= not clk;
    pclk <= not pclk after PCLK_T / 2 when not finished else '0';

    ctl : entity work.sdram20k
        generic map (CLK_HZ => 30857142, T_INIT_US => 2)
        port map (clk => clk, reset => reset,
                  wb_adr => adr, wb_dat_i => di, wb_dat_o => dout, wb_we => we, wb_stb => stb, wb_cyc => stb,
                  wb_ack => ack, ready => ready, stat_req => open, stat_hit => open,
                  ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
                  ln_dat => ln_dat, ln_vld => ln_vld, ln_done => ln_done,
                  sd_cke => cke, sd_cs_n => csn, sd_ras_n => rasn, sd_cas_n => casn, sd_we_n => wen,
                  sd_dqm => dqm, sd_a => a, sd_ba => ba, sd_dq => dq);
    dev : entity work.sdram20k_model
        generic map (T_POWER => 2 us)
        port map (clk => dclk, cke => cke, cs_n => csn, ras_n => rasn, cas_n => casn, we_n => wen,
                  dqm => dqm, a => a, ba => ba, dq => dq);

    dut : entity work.vid_scan
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_di, reg_dat_o => reg_do, reg_stb => reg_stb, reg_we => reg_we,
                  irq => irq, win_open => win_open,
                  igd_we => ig_swe, igd_dat => ig_sdat, igd_shift_o => ig_sq, vblank => ig_vbl,
                  ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
                  ln_dat => ln_dat, ln_vld => ln_vld, ln_done => ln_done,
                  pclk => pclk, prst => reset, con_hs => '1', con_vs => '1', con_vd => con_vd,
                  hs => hs, vs => vs, vd => vd);

    igd : entity work.igd_regs
        port map (clk => clk, reset => reset, adr => ig_adr, dat_i => ig_di, dat_o => ig_do, stb => ig_stb, we => ig_we,
                  vblank => ig_vbl, shift_q => ig_sq, shift_d => ig_sdat, shift_we => ig_swe, pal_changed => ig_chg);

    main : process
        variable hs_p, vs_p : std_logic := '1';
        variable cyc, k, vs_falls, x, y : integer := 0;
        variable nbad : integer := 0;
        variable bad, good : integer := 0;
        variable sx, sy, img : integer;
        variable ok : boolean;
        variable fr0, fr1 : integer;
        constant VIS_OFS : integer := 1344 - 1051 + 3;
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        -- watch one whole frame of the output: count pixels that match image img at
        -- (sw x sh) scaling on every visible line, report mismatches
        procedure frame_check(img : integer; sw, sh : integer; tag : string) is
            variable lines_seen : integer := 0;
        begin
            bad := 0; good := 0; hs_p := '1'; vs_p := '1'; vs_falls := 0; k := 0; cyc := 0;
            loop
                wait until rising_edge(pclk);
                cyc := cyc + 1;
                if hs = '0' and hs_p = '1' then cyc := 0; k := k + 1; end if;
                if vs = '0' and vs_p = '1' then k := 0; vs_falls := vs_falls + 1; exit when vs_falls = 2; end if;
                if vs_falls = 1 and k >= 35 and k < 35 + 768 then
                    y := k - 35; x := cyc - VIS_OFS;
                    if x >= 0 and x < 1024 then
                        sx := (x * sw) / 1024; sy := (y * sh) / 768;
                        if to_integer(unsigned(vd)) = pix(img, sx, sy) then good := good + 1;
                        else
                            bad := bad + 1;
                            if bad <= 5 then report "  mismatch " & tag & " x=" & integer'image(x) & " y=" & integer'image(y)
                                 & " got " & integer'image(to_integer(unsigned(vd))) & " want " & integer'image(pix(img, sx, sy)) severity note; end if;
                        end if;
                    end if;
                end if;
                hs_p := hs; vs_p := vs;
            end loop;
            check(bad = 0 and good = 1024 * 768, tag & ": " & integer'image(good) & " pixels right, " & integer'image(bad) & " wrong");
        end procedure;
        -- the IGD480 frame: 480x360 at (srow, scol) of the planes, doubled, centred, black around
        procedure igd_check(srow, scol : integer; tag : string) is
            variable want, pr, pc : integer;
        begin
            bad := 0; good := 0; hs_p := '1'; vs_p := '1'; vs_falls := 0; k := 0; cyc := 0;
            loop
                wait until rising_edge(pclk);
                cyc := cyc + 1;
                if hs = '0' and hs_p = '1' then cyc := 0; k := k + 1; end if;
                if vs = '0' and vs_p = '1' then k := 0; vs_falls := vs_falls + 1; exit when vs_falls = 2; end if;
                if vs_falls = 1 and k >= 35 and k < 35 + 768 then
                    y := k - 35; x := cyc - VIS_OFS;
                    if x >= 0 and x < 1024 then
                        if x >= 32 and x < 992 and y >= 24 and y < 744 then
                            pr := (srow + 1 + (y - 24) / 2) mod 512; pc := (scol + (x - 32) / 2) mod 512;
                            want := pix4(pr, pc);
                        else
                            want := 0;
                        end if;
                        if to_integer(unsigned(vd)) = want then good := good + 1;
                        else
                            bad := bad + 1;
                            if bad <= 5 then report "  mismatch " & tag & " x=" & integer'image(x) & " y=" & integer'image(y)
                                 & " got " & integer'image(to_integer(unsigned(vd))) & " want " & integer'image(want) severity note; end if;
                        end if;
                    end if;
                end if;
                hs_p := hs; vs_p := vs;
            end loop;
            check(bad = 0 and good = 1024 * 768, tag & ": " & integer'image(good) & " pixels right, " & integer'image(bad) & " wrong");
        end procedure;
    begin
        wait for 3 * PERIOD; reset <= '0';
        wait until rising_edge(clk) and ready = '1';
        -- images: 0 = DOOM at 1B8000h (80 words x 200), 1 = DOOM at 1BC000h, 2 = full at 1C0000h (256 x 768)
        for y in 0 to 199 loop
            for x4 in 0 to 79 loop
                adr <= std_logic_vector(to_unsigned(16#1B8000# + y * 80 + x4, 21)); di <= word(0, x4, y); we <= '1'; stb <= '1';
                wait until rising_edge(clk) and ack = '1';
                adr <= std_logic_vector(to_unsigned(16#1BC000# + y * 80 + x4, 21)); di <= word(1, x4, y);
                wait until rising_edge(clk) and ack = '1';
            end loop;
        end loop;
        for y in 0 to 767 loop
            for x4 in 0 to 255 loop
                adr <= std_logic_vector(to_unsigned(16#1C0000# + y * 256 + x4, 21)); di <= word(2, x4, y); we <= '1'; stb <= '1';
                wait until rising_edge(clk) and ack = '1';
            end loop;
        end loop;
        -- the IGD480 planes at 1B0000h (the spare region; plane p at + p * 2000h), 512 rows x 16 words
        for pl in 0 to 3 loop
            for r in 0 to 511 loop
                for w in 0 to 15 loop
                    adr <= std_logic_vector(to_unsigned(16#1B0000# + pl * 16#2000# + r * 16 + w, 21));
                    di <= plane_word(pl, r, w); we <= '1'; stb <= '1';
                    wait until rising_edge(clk) and ack = '1';
                end loop;
            end loop;
        end loop;
        stb <= '0'; we <= '0';
        report "images written at " & time'image(now) severity note;

        -- mode 0: the console passes through (its syncs are constants in this bench)
        wait for 2 ms;
        check(vd = x"A5" or vd = x"00", "mode 0 shows the console's pixels");
        -- DOOM mode on image 0
        wr(reg_adr, reg_di, reg_stb, reg_we, 1, 16#1B8000#);
        wr(reg_adr, reg_di, reg_stb, reg_we, 3, 80);
        wr(reg_adr, reg_di, reg_stb, reg_we, 4, 320);
        wr(reg_adr, reg_di, reg_stb, reg_we, 5, 200);
        wr(reg_adr, reg_di, reg_stb, reg_we, 0, 1);
        wr(reg_adr, reg_di, reg_stb, reg_we, 7, 1);
        reg_adr <= "000110"; wait for 2 * PERIOD;
        fr0 := to_integer(unsigned(reg_do(31 downto 16)));
        -- let the mode take effect (it is sampled in vertical blanking), then check a frame
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        frame_check(0, 320, 200, "DOOM 320x200 scaled 16/5 x 96/25");
        reg_adr <= "000110"; wait for 2 * PERIOD;
        fr1 := to_integer(unsigned(reg_do(31 downto 16)));
        check(fr1 - fr0 >= 3 and fr1 - fr0 <= 5, "frame counter advanced (" & integer'image(fr1 - fr0) & ")");
        check(reg_do(2) = '0', "no underrun");
        -- flip to image 1 through FB_NEXT: pending until vblank, then shown
        wr(reg_adr, reg_di, reg_stb, reg_we, 2, 16#1BC000#);
        reg_adr <= "000110"; wait for 2 * PERIOD;
        check(reg_do(1) = '1', "flip pending after an FB_NEXT write");
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        frame_check(1, 320, 200, "after the flip: image 1");
        reg_adr <= "000110"; wait for 2 * PERIOD;
        check(reg_do(1) = '0', "flip no longer pending");
        -- full resolution on image 2
        wr(reg_adr, reg_di, reg_stb, reg_we, 1, 16#1C0000#);
        wr(reg_adr, reg_di, reg_stb, reg_we, 3, 256);
        wr(reg_adr, reg_di, reg_stb, reg_we, 4, 1024);
        wr(reg_adr, reg_di, reg_stb, reg_we, 5, 768);
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        frame_check(2, 1024, 768, "full 1024x768");
        reg_adr <= "000110"; wait for 2 * PERIOD;
        check(reg_do(2) = '0', "no underrun at full resolution");
        -- back to the console
        wr(reg_adr, reg_di, reg_stb, reg_we, 0, 0);
        wait for 40 ms;
        check(vd = x"A5" or vd = x"00", "mode 0 again");
        wait for 1 us;
        -- the IGD480 mode: planes at 1B0000h, the window at row 151, column 16 (the driver's start),
        -- then at row 0, column 0, then panned to row 300, column 496 (wrapping in both)
        wr(reg_adr, reg_di, reg_stb, reg_we, 9, 16#1B0000#);
        wr(reg_adr, reg_di, reg_stb, reg_we, 10, 151 * 2 ** 19 + 16 * 2 ** 10);
        wr(reg_adr, reg_di, reg_stb, reg_we, 0, 2);
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        igd_check(151, 16, "IGD480 at row 151, column 16");
        check(reg_do(2) = '0', "no underrun in the IGD480 mode");
        reg_adr <= "001010"; wait for 2 * PERIOD;
        check(reg_do(31 downto 19) = std_logic_vector(to_unsigned(151, 13)), "IGD_SHIFT reads back its row");
        -- the driver's path: SHIFT written at memory word 1F0000h, through igd_regs
        wrm(ig_adr, ig_di, ig_stb, ig_we, 0, 0);
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        igd_check(0, 0, "IGD480 at row 0, column 0 (SHIFT written through igd_regs)");
        ig_adr <= x"00"; wait for 2 * PERIOD;
        check(unsigned(ig_do(31 downto 1)) = 0, "SHIFT reads back 0 through igd_regs");
        wr(reg_adr, reg_di, reg_stb, reg_we, 10, 300 * 2 ** 19 + 496 * 2 ** 10);
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait until rising_edge(pclk) and vs = '0';
        igd_check(300, 496, "IGD480 at row 300, column 496 (wrapping)");
        reg_adr <= "000110"; wait for 2 * PERIOD;
        check(reg_do(2) = '0', "no underrun while panning");
        -- igd_regs: SHIFT reads back what the I/O register holds; LOCK; the 16 PALET words and PALSTAT
        ig_adr <= x"00"; wait for 2 * PERIOD;
        check(unsigned(ig_do(31 downto 1)) = to_unsigned((300 * 2 ** 19 + 496 * 2 ** 10) / 2, 31), "SHIFT reads back the panned position through igd_regs");
        wrm(ig_adr, ig_di, ig_stb, ig_we, 16#0F#, 1);
        ig_adr <= x"0F"; wait for 2 * PERIOD;
        check(ig_do = x"00000001", "LOCK holds what the driver wrote");
        wrm(ig_adr, ig_di, ig_stb, ig_we, 16#21#, 0);
        ig_adr <= x"21"; wait for 2 * PERIOD;
        check(ig_do(0) = '0' and ig_chg = '0', "PALSTAT clear before the palette");
        for i in 0 to 15 loop wrm(ig_adr, ig_di, ig_stb, ig_we, 16 + i, i * 16#111# + 5); end loop;
        nbad := 0;
        for i in 0 to 15 loop
            ig_adr <= std_logic_vector(to_unsigned(16 + i, 8)); wait for 2 * PERIOD;
            if ig_do /= std_logic_vector(to_unsigned(i * 16#111# + 5, 32)) then nbad := nbad + 1; end if;
        end loop;
        check(nbad = 0, "the 16 PALET words read back");
        ig_adr <= x"21"; wait for 2 * PERIOD;
        check(ig_do(0) = '1' and ig_chg = '1', "PALSTAT: the palette changed");
        wrm(ig_adr, ig_di, ig_stb, ig_we, 16#21#, 0);
        ig_adr <= x"21"; wait for 2 * PERIOD;
        check(ig_do(0) = '0' and ig_chg = '0', "PALSTAT cleared by a write");
        wrm(ig_adr, ig_di, ig_stb, ig_we, 16#17#, 16#ABC#);
        ig_adr <= x"21"; wait for 2 * PERIOD;
        check(ig_do(0) = '1', "PALSTAT set again by one PALET write");
        ig_adr <= x"05"; wait for 2 * PERIOD;
        check(ig_do = x"00000000", "an unused word of the block reads 0");
        -- pause (20h) and SHIFT bit 0 = the WHOLE vertical blanking: set in the sync, still set
        -- 400 us after the sync ended (29 blank lines = 600 us remain), clear 1 ms after it
        wait until vs = '1'; wait until rising_edge(pclk) and vs = '0'; wait for 1 us;
        ig_adr <= x"20"; wait for 2 * PERIOD;
        check(ig_do(0) = '1', "pause bit 0 set during the vertical sync");
        ig_adr <= x"00"; wait for 2 * PERIOD;
        check(ig_do(0) = '1', "SHIFT bit 0 set during the vertical sync");
        reg_adr <= "001011"; wait for 2 * PERIOD;
        check(reg_do(0) = '1', "IGD_PAUSE (I/O 0Bh) agrees");
        wait until vs = '1'; wait for 400 us;
        ig_adr <= x"20"; wait for 2 * PERIOD;
        check(ig_do(0) = '1', "pause still set 400 us after the sync ended (the blanking is 38 lines, the sync 6)");
        wait for 600 us;
        check(ig_do(0) = '0', "pause clear 1 ms after the sync (visible lines)");
        wr(reg_adr, reg_di, reg_stb, reg_we, 0, 0);
        wait for 20 ms;
        check(vd = x"A5" or vd = x"00", "mode 0 after the IGD480");
        if fails = 0 then report "ALL PASS" severity note; else report integer'image(fails) & " FAILED" severity note; end if;
        finished <= true; stop;
    end process;
end sim;
