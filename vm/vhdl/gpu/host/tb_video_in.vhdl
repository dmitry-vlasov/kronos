-- tb_video_in -- the card's console block -> a modelled slot -> the host's video_in.
-- Checks: with the card running, the host's outputs carry the console's raster
-- (1344 x 806) and its ink comes out white through the default palette; a palette
-- write through the registers recolours the ink; VSTATUS counts frames; when the
-- card's clock stops the host notices within PRESENT_MS and the fallback raster
-- takes over (syncs keep running at the host's own rate).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_video_in is
end tb_video_in;

architecture sim of tb_video_in is
    constant PCLK_T : time := 15432 ps;                 -- the card: 64.8 MHz
    constant FCLK_T : time := 15521 ps;                 -- the host's video PLL: 64.43 MHz
    constant CLK_T  : time := 46560 ps;                 -- the host system clock
    constant BIT_T  : time := 17361 ns;                 -- 57600 baud
    signal pclk_c, fclk, clk : std_logic := '0';
    signal card_on : boolean := true;
    signal reset : std_logic := '1';
    signal rxd : std_logic := '1';
    signal hs_c, vs_c, frame_c : std_logic;
    signal vd_c : std_logic_vector(7 downto 0);
    -- the slot: a little wire delay, PCLK centre-aligned by the card (202.5 deg ~ 8.7 ns)
    signal pclk_h, hs_h, vs_h : std_logic;
    signal vd_h : std_logic_vector(7 downto 0);
    signal reg_adr : std_logic_vector(1 downto 0) := "00";
    signal reg_dat_i, reg_dat_o : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_stb, reg_we : std_logic := '0';
    signal hsync, vsync, present, vblank, vid_irq : std_logic;
    signal r, g, b : std_logic_vector(5 downto 0);
    signal fails : integer := 0;
    signal finished : boolean := false;
    procedure send(signal line : out std_logic; by : std_logic_vector(7 downto 0)) is
    begin
        line <= '0'; wait for BIT_T;
        for i in 0 to 7 loop line <= by(i); wait for BIT_T; end loop;
        line <= '1'; wait for 2 * BIT_T;
    end procedure;
    procedure wr(signal adr : out std_logic_vector(1 downto 0); signal dat : out std_logic_vector(31 downto 0);
                 signal stb, we : out std_logic; a : integer; d : integer) is
    begin
        wait until rising_edge(clk);
        adr <= std_logic_vector(to_unsigned(a, 2)); dat <= std_logic_vector(to_unsigned(d, 32)); stb <= '1'; we <= '1';
        wait until rising_edge(clk);
        stb <= '0'; we <= '0';
    end procedure;
begin
    pclk_c <= not pclk_c after PCLK_T / 2 when card_on and not finished else '0';
    fclk <= not fclk after FCLK_T / 2 when not finished else '0';
    clk  <= not clk after CLK_T / 2 when not finished else '0';

    card : entity work.vid_console
        port map (pclk => pclk_c, reset => reset, rxd => rxd, hs => hs_c, vs => vs_c, vd => vd_c, frame => frame_c);

    pclk_h <= transport pclk_c after 8700 ps + 2000 ps;      -- CLKOUTP phase + wire
    hs_h   <= transport hs_c after 2300 ps;
    vs_h   <= transport vs_c after 2100 ps;
    vd_h   <= transport vd_c after 1900 ps;

    host : entity work.video_in
        generic map (CLK_HZ => 21477270, PRESENT_MS => 40)
        port map (clk => clk, reset => reset, pclk => pclk_h, hs_i => hs_h, vs_i => vs_h, vd_i => vd_h, fclk => fclk,
                  reg_adr => reg_adr, reg_dat_i => reg_dat_i, reg_dat_o => reg_dat_o, reg_stb => reg_stb, reg_we => reg_we,
                  hsync => hsync, vsync => vsync, r => r, g => g, b => b, present => present, vblank => vblank, irq => vid_irq);

    main : process
        variable hs_p, vs_p : std_logic := '1';
        variable cyc, line_len, lines, k, vs_falls : integer := 0;
        variable white, red, other : integer := 0;
        variable ok : boolean;
        variable t0 : time;
        variable fr0, fr1 : integer;
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
    begin
        wait for 20 * CLK_T; reset <= '0';
        wait for 1 ms;
        send(rxd, x"41"); send(rxd, x"42");                 -- "AB"
        -- the host should see frames and declare the card present
        wait for 40 ms;
        check(present = '1', "card present");
        reg_adr <= "10"; wait for 2 * CLK_T;
        fr0 := to_integer(unsigned(reg_dat_o(15 downto 8)));
        check(reg_dat_o(0) = '1' and reg_dat_o(16) = '1', "VSTATUS: present bit and signature");
        -- one frame of the host's outputs, measured on pclk-domain outputs
        hs_p := '1'; vs_p := '1'; vs_falls := 0; cyc := 0; k := 0; white := 0; red := 0; other := 0;
        loop
            wait until rising_edge(pclk_h);
            cyc := cyc + 1;
            if hsync = '0' and hs_p = '1' then line_len := cyc; cyc := 0; k := k + 1; end if;
            if vsync = '0' and vs_p = '1' then
                lines := k; k := 0; vs_falls := vs_falls + 1;
                exit when vs_falls = 2;
            end if;
            if vs_falls = 1 then
                if r = "111111" and g = "111111" and b = "111111" then white := white + 1;
                elsif r = "000000" and g = "000000" and b = "000000" then null;
                else other := other + 1; end if;
            end if;
            hs_p := hsync; vs_p := vsync;
        end loop;
        check(line_len = 1344, "host output: line = 1344 pclk (" & integer'image(line_len) & ")");
        check(lines = 806, "host output: frame = 806 lines (" & integer'image(lines) & ")");
        check(white >= 20 and white <= 200, "console ink comes out white through the default palette (" & integer'image(white) & " px)");
        check(other = 0, "nothing but black and white (" & integer'image(other) & " other px)");
        reg_adr <= "10"; wait for 2 * CLK_T;
        fr1 := to_integer(unsigned(reg_dat_o(15 downto 8)));
        check(((fr1 - fr0) mod 256) >= 1 and ((fr1 - fr0) mod 256) <= 3, "VSTATUS frame counter advanced by " & integer'image((fr1 - fr0) mod 256));
        -- VIRQ: off at power-on; enabled, the next frame raises it; acknowledged, it
        -- drops until the next frame; disabled, it drops and stays down
        reg_adr <= "11"; wait for 2 * CLK_T;
        check(reg_dat_o(1 downto 0) = "00" and vid_irq = '0', "VIRQ off at power-on, the line down");
        wr(reg_adr, reg_dat_i, reg_stb, reg_we, 3, 1 + 4);          -- enable, clear the count
        wait until vblank = '1'; wait for 3 * CLK_T;
        reg_adr <= "11"; wait for 2 * CLK_T;
        k := to_integer(unsigned(reg_dat_o(31 downto 16)));
        check(reg_dat_o(1 downto 0) = "11" and vid_irq = '1' and k = 1, "VIRQ enabled: pending, the line up, count 1 after a frame (" & integer'image(k) & ")");
        wr(reg_adr, reg_dat_i, reg_stb, reg_we, 3, 1 + 2);          -- acknowledge
        wait for 4 * CLK_T;
        reg_adr <= "11"; wait for 2 * CLK_T;
        check(reg_dat_o(1 downto 0) = "01" and vid_irq = '0', "acknowledged: the line drops, still enabled");
        wait until vblank = '1'; wait for 3 * CLK_T;
        reg_adr <= "11"; wait for 2 * CLK_T;
        check(reg_dat_o(1) = '1' and vid_irq = '1' and to_integer(unsigned(reg_dat_o(31 downto 16))) = 2, "the next frame raises it again, count 2");
        wr(reg_adr, reg_dat_i, reg_stb, reg_we, 3, 0);              -- disable
        wait for 4 * CLK_T;
        check(vid_irq = '0', "disabled: the line drops at once");
        wait until vblank = '1'; wait for 3 * CLK_T;
        reg_adr <= "11"; wait for 2 * CLK_T;
        check(reg_dat_o(1 downto 0) = "00" and vid_irq = '0' and to_integer(unsigned(reg_dat_o(31 downto 16))) = 2, "disabled: the next frame changes nothing");
        -- recolour index 255 to pure red through the registers
        wr(reg_adr, reg_dat_i, reg_stb, reg_we, 0, 255);
        wr(reg_adr, reg_dat_i, reg_stb, reg_we, 1, 63 * 4096);    -- rrrrrr = 63, g = b = 0
        reg_adr <= "00"; wait for 2 * CLK_T;
        check(to_integer(unsigned(reg_dat_o(7 downto 0))) = 0, "PAL_ADDR wrapped to 0 after writing index 255");
        hs_p := '1'; vs_p := '1'; vs_falls := 0; white := 0; red := 0; other := 0;
        loop
            wait until rising_edge(pclk_h);
            if vsync = '0' and vs_p = '1' then vs_falls := vs_falls + 1; exit when vs_falls = 3; end if;
            if vs_falls = 2 then
                if r = "111111" and g = "000000" and b = "000000" then red := red + 1;
                elsif r = "111111" and g = "111111" and b = "111111" then white := white + 1; end if;
            end if;
            vs_p := vsync;
        end loop;
        check(red >= 20 and red <= 200 and white = 0, "after the palette write the ink is red (" & integer'image(red) & " px), no white left");
        -- the card dies: its clock stops
        card_on <= false;
        t0 := now;
        wait until present = '0' for 80 ms;
        check(present = '0', "card absence detected");
        check(now - t0 > 39 ms and now - t0 < 46 ms, "...after about PRESENT_MS (" & time'image(now - t0) & ")");
        -- the fallback raster runs on fclk: count hsync falls in 1 ms = ~48
        k := 0; hs_p := '1';
        t0 := now;
        while now - t0 < 1 ms loop
            wait until rising_edge(fclk);
            if hsync = '0' and hs_p = '1' then k := k + 1; end if;
            hs_p := hsync;
        end loop;
        check(k >= 46 and k <= 50, "fallback syncs run (" & integer'image(k) & " lines per ms)");
        reg_adr <= "10"; wait for 2 * CLK_T;
        check(reg_dat_o(0) = '0', "VSTATUS says absent");
        wait for 1 us;
        if fails = 0 then report "ALL PASS" severity note; else report integer'image(fails) & " FAILED" severity note; end if;
        finished <= true; stop;
    end process;
end sim;
