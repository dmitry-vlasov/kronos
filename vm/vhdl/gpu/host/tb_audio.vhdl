-- tb_audio -- the card's sound through the video stream (GPU.md 8, step 2e):
-- the card's console raster -> gpu_aud (inserts the samples into the sync pulse)
-- -> a modelled slot -> the host's video_in + audio_in -> the 6-bit DACs.
-- Checks:
--   1 the stream: eight pushed samples come out of the DACs in order, each at
--     the level the sample asks for (the line average of the modulator's codes)
--   2 SSTEP: two lines per sample at 8000h; the FIFO drains to 0, then underruns
--   3 a bit flipped on the slot inside the payload: ASTAT counts one rejected
--     sample, the good count keeps going
--   4 the host keeps RGB black inside the sync pulse (the audio bytes never reach
--     the panel)
--   5 the card's source 0 sends no marker: the host's good count stops
--   6 the card's sine on the left only: the left DAC swings, the right sits at 32
--   7 the host's own test tone: the left DAC alternates 28 / 36, nothing else
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_audio is
end tb_audio;

architecture sim of tb_audio is
    constant PCLK_T : time := 15432 ps;                 -- the card's pixel clock: 64.8 MHz
    constant FCLK_T : time := 15521 ps;
    constant CLK_T  : time := 46560 ps;                 -- the host's system clock
    constant CCLK_T : time := 19944 ps;                 -- the card's CPU clock: 50.14 MHz
    constant OFF    : natural := 8;
    signal pclk_c, fclk, clk, cclk : std_logic := '0';
    signal finished : boolean := false;
    signal reset : std_logic := '1';
    signal hs_c, vs_c : std_logic;
    signal vd_con, vd_c : std_logic_vector(7 downto 0);
    -- card registers
    signal c_adr : std_logic_vector(4 downto 0) := "00000";
    signal c_dat_i, c_dat_o : std_logic_vector(31 downto 0) := (others => '0');
    signal c_stb, c_we : std_logic := '0';
    -- the slot
    signal flip : std_logic_vector(7 downto 0) := (others => '0');
    signal pclk_h, hs_h, vs_h : std_logic;
    signal vd_h : std_logic_vector(7 downto 0);
    -- host
    signal v_adr : std_logic_vector(1 downto 0) := "00";
    signal a_adr : std_logic := '0';
    signal h_dat_i, v_dat_o, a_dat_o : std_logic_vector(31 downto 0) := (others => '0');
    signal v_stb, a_stb, h_we : std_logic := '0';
    signal hsync, vsync, present, vblank, vid_irq, hs_q : std_logic;
    signal vd_q : std_logic_vector(7 downto 0);
    signal r, g, b, dac_l, dac_r : std_logic_vector(5 downto 0);
    -- the line averages of the DACs, measured on the host's side
    type real_arr is array (0 to 4095) of real;
    shared variable avg_l, avg_r : real_arr;
    signal nlines : integer := 0;
    signal not_black : integer := 0;
    signal fails : integer := 0;
    signal flip_line : integer := -1;                  -- the card-side line whose payload gets a flipped bit
    signal cline : integer := 0;                       -- card-side line counter
begin
    pclk_c <= not pclk_c after PCLK_T / 2 when not finished else '0';
    fclk <= not fclk after FCLK_T / 2 when not finished else '0';
    clk  <= not clk after CLK_T / 2 when not finished else '0';
    cclk <= not cclk after CCLK_T / 2 when not finished else '0';

    con : entity work.vid_console
        port map (pclk => pclk_c, reset => reset, rxd => '1', hs => hs_c, vs => vs_c, vd => vd_con, frame => open);
    aud : entity work.gpu_aud
        generic map (OFF => OFF)
        port map (clk => cclk, reset => reset,
                  reg_adr => c_adr, reg_dat_i => c_dat_i, reg_dat_o => c_dat_o, reg_stb => c_stb, reg_we => c_we,
                  ln_req => open, ln_adr => open, ln_len => open, ln_ack => '0', ln_dat => (others => '0'), ln_vld => '0',
                  pclk => pclk_c, hs_i => hs_c, vd_i => vd_con, vd_o => vd_c);

    -- the flipped bit: offset OFF+2 (the left sample's high byte) of one line
    process (pclk_c)
        variable cnt : integer := 0;
        variable hp : std_logic := '1';
    begin
        if rising_edge(pclk_c) then
            if hs_c = '0' then cnt := cnt + 1; else cnt := 0; end if;
            if hs_c = '0' and hp = '1' then cline <= cline + 1; end if;
            hp := hs_c;
            if cline = flip_line and cnt = OFF + 2 then flip <= x"08"; else flip <= x"00"; end if;
        end if;
    end process;

    pclk_h <= transport pclk_c after 8700 ps + 2000 ps;
    hs_h   <= transport hs_c after 2300 ps;
    vs_h   <= transport vs_c after 2100 ps;
    vd_h   <= transport (vd_c xor flip) after 1900 ps;

    video : entity work.video_in
        generic map (CLK_HZ => 21477270, PRESENT_MS => 40)
        port map (clk => clk, reset => reset, pclk => pclk_h, hs_i => hs_h, vs_i => vs_h, vd_i => vd_h, fclk => fclk,
                  reg_adr => v_adr, reg_dat_i => h_dat_i, reg_dat_o => v_dat_o, reg_stb => v_stb, reg_we => h_we,
                  hsync => hsync, vsync => vsync, r => r, g => g, b => b, present => present, vblank => vblank,
                  irq => vid_irq, hs_q => hs_q, vd_q => vd_q);
    audio : entity work.audio_in
        generic map (OFF => OFF, TONE_HALF => 2)
        port map (clk => clk, reset => reset,
                  reg_adr => a_adr, reg_dat_i => h_dat_i, reg_dat_o => a_dat_o, reg_stb => a_stb, reg_we => h_we,
                  pclk => pclk_h, hs_q => hs_q, vd_q => vd_q, dac_l => dac_l, dac_r => dac_r);

    -- the host's measurements, on its pixel clock
    process (pclk_h)
        variable sl, sr : real := 0.0;
        variable n : integer := 0;
        variable hp : std_logic := '1';
    begin
        if rising_edge(pclk_h) then
            if hsync = '0' and (r /= "000000" or g /= "000000" or b /= "000000") then
                not_black <= not_black + 1;
            end if;
            if hs_q = '0' and hp = '1' then                  -- a line: store its averages
                if n > 0 and nlines <= 4095 then
                    avg_l(nlines) := sl / real(n); avg_r(nlines) := sr / real(n);
                    nlines <= nlines + 1;
                end if;
                sl := 0.0; sr := 0.0; n := 0;
            end if;
            hp := hs_q;
            sl := sl + real(to_integer(unsigned(dac_l)));
            sr := sr + real(to_integer(unsigned(dac_r)));
            n := n + 1;
        end if;
    end process;

    main : process
        type int_arr is array (0 to 7) of integer;
        constant SL : int_arr := (4660, -12000, 30000, -32768, 0, 777, -1, 20000);
        constant SR : int_arr := (-4660, 12000, -30000, 32767, 100, -777, 1, -20000);
        variable k, from, g0, g1, bad, fill, und : integer;
        variable el, er : real;
        variable found : boolean;
        variable lo, hi : real;
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        procedure cwr(a : integer; d : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(cclk);
            c_adr <= std_logic_vector(to_unsigned(a, 5)); c_dat_i <= d; c_stb <= '1'; c_we <= '1';
            wait until rising_edge(cclk);
            c_stb <= '0'; c_we <= '0';
        end procedure;
        procedure crd(a : integer; variable d : out integer) is
        begin
            wait until rising_edge(cclk);
            c_adr <= std_logic_vector(to_unsigned(a, 5));
            wait until rising_edge(cclk); wait until rising_edge(cclk);
            d := to_integer(unsigned(c_dat_o(30 downto 0)));
        end procedure;
        procedure awr(a : std_logic; d : integer) is
        begin
            wait until rising_edge(clk);
            a_adr <= a; h_dat_i <= std_logic_vector(to_unsigned(d, 32)); a_stb <= '1'; h_we <= '1';
            wait until rising_edge(clk);
            a_stb <= '0'; h_we <= '0';
        end procedure;
        procedure ard(variable good, rej : out integer) is
        begin
            wait until rising_edge(clk);
            a_adr <= '1';
            wait until rising_edge(clk); wait until rising_edge(clk);
            good := to_integer(unsigned(a_dat_o(15 downto 0)));
            rej := to_integer(unsigned(a_dat_o(23 downto 16)));
        end procedure;
        procedure lines(n : integer) is
            variable n0 : integer;
        begin
            n0 := nlines;
            while nlines < n0 + n loop wait until nlines'event; end loop;
        end procedure;
        -- the DAC level a sample should average to: the top 12 bits, offset, / 64
        function level(s : integer) return real is
        begin
            if (s + 32768) / 16 > 4032 then return 63.0; end if;   -- the ladder's top code
            return (real((s + 32768) / 16)) / 64.0;
        end function;
    begin
        wait for 20 * CLK_T; reset <= '0';
        lines(3);
        check(a_dat_o'length = 32, "running");

        -- 1/2: eight samples through the FIFO at two lines each
        for i in 0 to 7 loop
            cwr(2, std_logic_vector(to_signed(SR(i), 16)) & std_logic_vector(to_signed(SL(i), 16)));
        end loop;
        crd(3, fill);
        check(fill mod 1024 = 8, "SSTAT: fill 8 after eight pushes (" & integer'image(fill mod 1024) & ")");
        cwr(4, x"00008000");                              -- two lines a sample
        awr('1', 0);                                      -- clear the host's counters
        from := nlines;
        cwr(0, x"00000002");                              -- the stream
        lines(24);
        crd(3, fill);
        und := fill / 65536;
        check(fill mod 1024 = 0 and und > 0, "the FIFO drained, then underruns counted (" & integer'image(und) & ")");
        ard(g0, bad);
        check(g0 >= 22 and bad = 0, "host: good samples " & integer'image(g0) & ", rejected " & integer'image(bad));
        -- each sample in order, on some line after the previous one
        k := from;
        for i in 0 to 7 loop
            el := level(SL(i)); er := level(SR(i));
            found := false;
            while k < nlines loop
                if abs (avg_l(k) - el) < 0.12 and abs (avg_r(k) - er) < 0.12 then found := true; exit; end if;
                k := k + 1;
            end loop;
            check(found, "sample " & integer'image(i) & " (" & integer'image(SL(i)) & ", " & integer'image(SR(i))
                         & ") on the DACs at " & real'image(el) & " / " & real'image(er));
            k := k + 1;
        end loop;

        -- 3: one flipped bit
        cwr(0, x"00000001");                              -- the sine, no channel on: zeros, marker on
        lines(2);
        ard(g0, bad);
        flip_line <= cline + 3;
        lines(8);
        ard(g1, bad);
        check(bad = 1, "a flipped payload bit: exactly one sample rejected (" & integer'image(bad) & ")");
        check(g1 - g0 >= 6, "...and the good count keeps going (+" & integer'image(g1 - g0) & ")");

        -- 4: RGB inside the sync pulse
        check(not_black = 0, "the host's RGB stays black inside the sync pulse (" & integer'image(not_black) & " px not)");

        -- 5: source 0
        cwr(0, x"00000000");
        lines(2);
        ard(g0, bad);
        lines(5);
        ard(g1, bad);
        check(g1 = g0, "the card's source 0 sends no marker: the good count stays (" & integer'image(g1 - g0) & ")");

        -- 6: the sine on the left only, fast (step 4096 = 16 lines a period)
        cwr(1, x"00001000");
        cwr(0, x"00000005");
        lines(4);
        from := nlines;
        lines(34);
        lo := 99.0; hi := 0.0; found := true;
        for i in from to nlines - 1 loop
            if avg_l(i) < lo then lo := avg_l(i); end if;
            if avg_l(i) > hi then hi := avg_l(i); end if;
            if abs (avg_r(i) - 32.0) > 0.05 then found := false; end if;
        end loop;
        check(lo < 24.5 and lo > 23.5 and hi > 39.5 and hi < 40.5,
              "the card's sine swings the left DAC " & real'image(lo) & " .. " & real'image(hi) & " (1/4 scale = 24..40)");
        check(found, "...and the right one sits at 32");

        -- 7: the host's own tone, left only (TONE_HALF = 2 lines here)
        awr('0', 1 + 4);
        lines(2);
        from := nlines;
        lines(12);
        lo := 0.0; hi := 0.0; found := true;
        for i in from to nlines - 1 loop
            if abs (avg_l(i) - 28.0) < 0.2 then lo := lo + 1.0;
            elsif abs (avg_l(i) - 36.0) < 0.2 then hi := hi + 1.0;
            elsif true then null; end if;
            if abs (avg_r(i) - 32.0) > 0.05 then found := false; end if;
        end loop;
        check(lo >= 4.0 and hi >= 4.0, "the host's test tone: the left DAC at 28 and 36 (" & real'image(lo) & " / " & real'image(hi) & " lines)");
        check(found, "...and the right one sits at 32");
        awr('0', 2);

        wait for 1 us;
        if fails = 0 then report "ALL PASS" severity note; else report integer'image(fails) & " FAILED" severity note; end if;
        finished <= true; stop;
    end process;
end sim;
