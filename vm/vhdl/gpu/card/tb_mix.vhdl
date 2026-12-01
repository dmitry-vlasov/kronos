-- tb_mix -- the card's 8-voice mixer (gpu_aud source 3, GPU.md 8 step 2e (2)).
-- gpu_aud reads its voices through the two real line-port arbiters (ln_arb) as
-- on the card: a fake scanout ahead (a burst at every line), the voices, a
-- fake blitter behind (bursts all the time); a memory model answers the port
-- with a byte pattern. The samples are taken off the video bus as the host would
-- (marker, check) and written to mix_out.txt, one "L R" a line, for
-- mix_model.py, which computes every line from the same registers and compares.
-- Phases:
--   1 eight voices (one-shot, loop, odd start bytes, steps 0.23..3.99, the
--     clamp of a too-large step) + the stream FIFO, 700 lines -> mix_out.txt
--   2 checks by register: no late mix, the one-shots that ended are off, the
--     loops and the long ones on, VCTL read back
--   3 stress: the scanout hogs the port for 30 lines -> late mixes counted,
--     then it recovers (no late mix again, nothing hangs)
--   4 an ended voice restarted at a new place plays exactly its length
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity tb_mix is
end tb_mix;

architecture sim of tb_mix is
    constant CLK_T  : time := 19608 ps;                 -- 51.0 MHz
    constant PCLK_T : time := 15432 ps;                 -- 64.8 MHz
    constant LINE_P : natural := 1344;                  -- pclks a line, as on the card
    constant HS_P   : natural := 136;
    constant OFF    : natural := 8;
    constant AB     : natural := 22;
    signal clk, pclk : std_logic := '0';
    signal finished : boolean := false;
    signal reset : std_logic := '1';
    signal hs : std_logic := '1';
    signal vd_i, vd_o : std_logic_vector(7 downto 0) := x"33";
    signal r_adr : std_logic_vector(4 downto 0) := (others => '0');
    signal r_di, r_do : std_logic_vector(31 downto 0) := (others => '0');
    signal r_stb, r_we : std_logic := '0';
    -- the line port: scanout (s), voices (a), blitter (b), inner (ab), memory (m)
    signal s_req, s_ack, s_vld, s_done : std_logic := '0';
    signal s_adr : std_logic_vector(AB-1 downto 0) := (others => '0');
    signal s_len : std_logic_vector(7 downto 0) := x"3F";
    signal a_req, a_ack, a_vld, a_done : std_logic;
    signal a_adr : std_logic_vector(AB-1 downto 0);
    signal a_len : std_logic_vector(7 downto 0);
    signal b_req, b_ack, b_vld, b_done : std_logic := '0';
    signal b_adr : std_logic_vector(AB-1 downto 0) := (others => '0');
    signal b_len : std_logic_vector(7 downto 0) := x"0F";
    signal ab_req, ab_ack, ab_vld, ab_done : std_logic;
    signal ab_adr : std_logic_vector(AB-1 downto 0);
    signal ab_len : std_logic_vector(7 downto 0);
    signal m_req, m_ack, m_vld, m_done : std_logic := '0';
    signal m_adr : std_logic_vector(AB-1 downto 0);
    signal m_len : std_logic_vector(7 downto 0);
    signal m_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal hog : boolean := false;                      -- phase 3: the scanout never lets go
    signal hs_c : std_logic_vector(2 downto 0) := "111";
    signal recording : boolean := false;
    signal nrec : integer := 0;
    signal fails : integer := 0;

    -- the memory's byte at byte address a (mix_model.py has the same)
    function mbyte(a : natural) return natural is
    begin
        return (a * 37 + (a / 256) * 11 + 5) mod 256;
    end function;
    function mword(w : natural) return std_logic_vector is
        variable r : std_logic_vector(31 downto 0);
    begin
        for i in 0 to 3 loop
            r(8*i+7 downto 8*i) := std_logic_vector(to_unsigned(mbyte(4*w + i), 8));
        end loop;
        return r;
    end function;
begin
    clk  <= not clk after CLK_T / 2 when not finished else '0';
    pclk <= not pclk after PCLK_T / 2 when not finished else '0';

    -- the raster: HS low for HS_P of every LINE_P pclks
    process (pclk)
        variable c : natural := 0;
    begin
        if rising_edge(pclk) then
            if c = LINE_P - 1 then c := 0; else c := c + 1; end if;
            if c < HS_P then hs <= '0'; else hs <= '1'; end if;
            vd_i <= std_logic_vector(to_unsigned(c mod 256, 8));
        end if;
    end process;

    dut : entity work.gpu_aud
        generic map (OFF => OFF, ADDR_BITS => AB)
        port map (clk => clk, reset => reset,
                  reg_adr => r_adr, reg_dat_i => r_di, reg_dat_o => r_do, reg_stb => r_stb, reg_we => r_we,
                  ln_req => a_req, ln_adr => a_adr, ln_len => a_len, ln_ack => a_ack, ln_dat => m_dat, ln_vld => a_vld,
                  pclk => pclk, hs_i => hs, vd_i => vd_i, vd_o => vd_o);

    outer : entity work.ln_arb
        generic map (ADDR_BITS => AB)
        port map (clk => clk, reset => reset,
                  a_req => s_req, a_adr => s_adr, a_len => s_len, a_ack => s_ack, a_vld => s_vld, a_done => s_done,
                  b_req => ab_req, b_adr => ab_adr, b_len => ab_len, b_ack => ab_ack, b_vld => ab_vld, b_done => ab_done,
                  m_req => m_req, m_adr => m_adr, m_len => m_len, m_ack => m_ack, m_vld => m_vld, m_done => m_done);
    inner : entity work.ln_arb
        generic map (ADDR_BITS => AB)
        port map (clk => clk, reset => reset,
                  a_req => a_req, a_adr => a_adr, a_len => a_len, a_ack => a_ack, a_vld => a_vld, a_done => a_done,
                  b_req => b_req, b_adr => b_adr, b_len => b_len, b_ack => b_ack, b_vld => b_vld, b_done => b_done,
                  m_req => ab_req, m_adr => ab_adr, m_len => ab_len, m_ack => ab_ack, m_vld => ab_vld, m_done => ab_done);

    -- the memory: a run starts 4 clocks after the request (ack), words follow 2
    -- clocks later one a clock, done with the last (sdram20k's line port shape)
    process (clk)
        variable st : natural := 0;
        variable cnt, left : natural := 0;
        variable cur : natural := 0;
    begin
        if rising_edge(clk) then
            m_ack <= '0'; m_vld <= '0'; m_done <= '0';
            case st is
                when 0 => if m_req = '1' then st := 1; cnt := 0; end if;
                when 1 => cnt := cnt + 1;
                          if cnt = 4 then m_ack <= '1'; cur := to_integer(unsigned(m_adr));
                                          left := to_integer(unsigned(m_len)); st := 2; cnt := 0; end if;
                when 2 => cnt := cnt + 1; if cnt = 2 then st := 3; end if;
                when 3 => m_vld <= '1'; m_dat <= mword(cur); cur := cur + 1;
                          if left = 0 then m_done <= '1'; st := 4; else left := left - 1; end if;
                when others => st := 0;                 -- one idle clock between runs
            end case;
        end if;
    end process;

    -- the fake scanout, its worst mode (1024 x 768): two 128-word bursts at every
    -- HS fall; while hogging, 128-word bursts back to back
    process (clk)
        variable busy : boolean := false;
        variable second : boolean := false;
    begin
        if rising_edge(clk) then
            hs_c <= hs_c(1 downto 0) & hs;
            if s_ack = '1' then s_req <= '0'; end if;
            if s_done = '1' then busy := false; end if;
            if not busy and ((hs_c(2) = '1' and hs_c(1) = '0') or hog or second) then
                s_req <= '1'; busy := true; s_adr <= std_logic_vector(to_unsigned(16#100000#, AB));
                s_len <= x"7F"; second := not second and not hog;
            end if;
        end if;
    end process;

    -- the fake blitter: a 16-word burst, 20 clocks of rest, again
    process (clk)
        variable busy : boolean := false;
        variable rest : natural := 0;
    begin
        if rising_edge(clk) then
            if b_ack = '1' then b_req <= '0'; end if;
            if b_done = '1' then busy := false; rest := 20; end if;
            if rest > 0 then rest := rest - 1;
            elsif not busy and reset = '0' then b_req <= '1'; busy := true; b_adr <= std_logic_vector(to_unsigned(16#120000#, AB)); end if;
        end if;
    end process;

    -- the host's view: the payload on vd_o in the sync pulse -> mix_out.txt
    process (pclk)
        file f : text open write_mode is "mix_out.txt";
        variable l : line;
        variable k : natural := 99;
        variable hp : std_logic := '1';
        variable by : std_logic_vector(47 downto 0);
        variable c : std_logic_vector(7 downto 0);
    begin
        if rising_edge(pclk) then
            if hp = '1' and hs = '0' then k := 0; elsif k < 99 then k := k + 1; end if;
            hp := hs;
            if k >= OFF and k <= OFF + 5 then by(8*(k-OFF)+7 downto 8*(k-OFF)) := vd_o; end if;
            if k = OFF + 6 and recording then
                c := x"5A" xor by(15 downto 8) xor by(23 downto 16) xor by(31 downto 24) xor by(39 downto 32);
                if by(7 downto 0) /= x"A5" then
                    write(l, string'("NONE")); writeline(f, l);      -- no audio in this line
                elsif by(47 downto 40) = c then
                    write(l, to_integer(signed(by(23 downto 8)))); write(l, string'(" "));
                    write(l, to_integer(signed(by(39 downto 24)))); writeline(f, l);
                else
                    write(l, string'("BAD")); writeline(f, l);
                end if;
                nrec <= nrec + 1;
            end if;
        end if;
    end process;

    process
        procedure wr(a : natural; d : natural) is
        begin
            wait until rising_edge(clk);
            r_adr <= std_logic_vector(to_unsigned(a, 5)); r_di <= std_logic_vector(to_unsigned(d, 32));
            r_we <= '1'; r_stb <= '1';
            wait until rising_edge(clk);
            r_stb <= '0'; r_we <= '0';
        end procedure;
        procedure rd(a : natural; v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            r_adr <= std_logic_vector(to_unsigned(a, 5));
            wait until rising_edge(clk); wait until rising_edge(clk);
            v := r_do;
        end procedure;
        procedure voice(n, start, len, step, vl, vr, ctl : natural) is
        begin
            wr(8, n); wr(9, start); wr(10, start + len); wr(11, step); wr(12, vl + 256 * vr); wr(13, ctl);
        end procedure;
        procedure check(ok : boolean; msg : string) is
        begin
            if ok then report "PASS " & msg; else report "FAIL " & msg; fails <= fails + 1; end if;
        end procedure;
        procedure lines(n : natural) is
        begin
            for i in 1 to n loop wait until falling_edge(hs); end loop;
        end procedure;
        variable v, p0, p1 : std_logic_vector(31 downto 0);
    begin
        wait for 200 ns; wait until rising_edge(clk); reset <= '0';
        -- the voices: number, start, length, step, left, right, ctl (1 on, 3 loop)
        -- (mix_model.py has the same table)
        voice(0, 16#1000#, 100, 16#3A5C#, 90, 0, 1);        -- 11,025 Hz, ends at line ~439
        voice(1, 16#2003#, 200, 16#10000#, 100, 200, 1);    -- an odd start byte, ends at line 200
        voice(2, 16#3001#, 49, 16#18000#, 128, 128, 3);     -- a loop, 1.5 bytes a line (wraps at x.5)
        voice(3, 16#4000#, 1000, 16#8000#, 100, 100, 1);
        voice(4, 16#5002#, 333, 16#2B11#, 60, 30, 1);       -- 8 kHz
        voice(5, 16#6001#, 91, 16#C000#, 0, 255, 3);        -- a loop, right only (wraps at x.5)
        voice(6, 16#7000#, 120, 16#3FFFF#, 60, 10, 1);      -- the largest step: ends at line ~30
        voice(7, 16#8000#, 500, 16#50000#, 77, 77, 1);      -- too large: clamped to 3FFFFh
        wr(4, 16#10000#);                                   -- the FIFO at one a line
        for i in 0 to 9 loop                                -- left i*1000+500, right -i*700
            wait until rising_edge(clk);
            r_adr <= "00010"; r_we <= '1'; r_stb <= '1';
            r_di <= std_logic_vector(to_unsigned((65536 - i * 700) mod 65536, 16)) & std_logic_vector(to_unsigned(i * 1000 + 500, 16));
            wait until rising_edge(clk); r_stb <= '0'; r_we <= '0';
        end loop;
        wait until rising_edge(hs);
        lines(1);
        recording <= true;
        wr(0, 3);                                           -- the mixer is the source
        lines(700);
        recording <= false;
        -- phase 2
        rd(6, v);
        check(unsigned(v(31 downto 16)) = 0, "phase 2: no late mix in 700 lines (" & integer'image(to_integer(unsigned(v(31 downto 16)))) & ")");
        check(v(7 downto 0) = "00111100", "phase 2: voices 2-5 on (two loops, two long), 0, 1, 6, 7 ended (" & integer'image(to_integer(unsigned(v(7 downto 0)))) & ")");
        wr(8, 2); rd(13, v);
        check(v(1 downto 0) = "11", "phase 2: VCTL reads voice 2 back as on + loop");
        wr(8, 7); rd(13, v);
        check(v(1 downto 0) = "00", "phase 2: VCTL reads voice 7 back as ended, no loop");
        -- phase 3: the scanout hogs the port
        hog <= true; lines(30); hog <= false;
        rd(6, v);
        check(unsigned(v(31 downto 16)) >= 20, "phase 3: late mixes counted while starved (" & integer'image(to_integer(unsigned(v(31 downto 16)))) & ")");
        lines(5); wr(6, 0); lines(20); rd(6, v);
        check(unsigned(v(31 downto 16)) = 0, "phase 3: no late mix after the hog");
        -- phase 4: voice 0 restarted with 12 bytes at one a line: on after 6 lines, off after 15
        wr(8, 0); wr(9, 16#9001#); wr(10, 16#9001# + 12); wr(11, 16#10000#); wr(13, 1);
        lines(6); rd(6, p0); lines(9); rd(6, p1);
        check(p0(0) = '1' and p1(0) = '0', "phase 4: a restarted voice plays its 12 lines and stops (" & std_logic'image(p0(0)) & std_logic'image(p1(0)) & ")");
        rd(6, v);
        check(unsigned(v(31 downto 16)) = 0, "phase 4: no late mix");
        report "records " & integer'image(nrec);
        if fails = 0 then report "ALL PASS (run mix_model.py for the samples)"; else report "FAILURES: " & integer'image(fails); end if;
        finished <= true;
        wait;
    end process;
end sim;
