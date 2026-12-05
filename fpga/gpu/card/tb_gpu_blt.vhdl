-- tb_gpu_blt -- the blitter on the real sdram20k and the strict SDRAM model, behind
-- the two arbiters (gpu_arb), with a scanout stand-in reading rows on the line
-- port and a DMA stand-in writing on the write port all the while. Checks fills
-- and copies at every byte alignment, the transparent copy, scrolls both ways
-- (the row order), an in-row overlap (memmove), the range checks, the counters,
-- and that the stand-ins' data stays right and their waits short.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_gpu_blt is
end tb_gpu_blt;

architecture sim of tb_gpu_blt is
    constant PERIOD : time := 32407 ps;                  -- 30.857 MHz
    constant AB : integer := 21;
    signal clk, dclk : std_logic := '0';
    signal reset : std_logic := '1';
    signal finished : boolean := false;
    signal stop_stubs : boolean := false;
    signal rows_ready : boolean := false;               -- IMG_A rows 0..3 are written
    -- the CPU port
    signal adr : std_logic_vector(AB-1 downto 0) := (others => '0');
    signal di, dout : std_logic_vector(31 downto 0) := (others => '0');
    signal we, stb, ack, ready : std_logic := '0';
    -- the controller's line port and write port
    signal ln_req, ln_ack, ln_vld, ln_done : std_logic;
    signal ln_adr : std_logic_vector(AB-1 downto 0);
    signal ln_len : std_logic_vector(7 downto 0);
    signal ln_dat : std_logic_vector(31 downto 0);
    signal wr_req, wr_vld, wr_ack, wr_rdy, wr_done : std_logic;
    signal wr_adr : std_logic_vector(AB-1 downto 0);
    signal wr_len : std_logic_vector(7 downto 0);
    signal wr_dat : std_logic_vector(31 downto 0);
    signal wr_msk : std_logic_vector(3 downto 0);
    -- the requesters
    signal s_req, s_ack, s_vld, s_done : std_logic := '0';          -- the scanout stand-in
    signal s_adr : std_logic_vector(AB-1 downto 0) := (others => '0');
    signal s_len : std_logic_vector(7 downto 0) := (others => '0');
    signal b_ln_req, b_ln_ack, b_ln_vld, b_ln_done : std_logic;
    signal b_ln_adr : std_logic_vector(AB-1 downto 0);
    signal b_ln_len : std_logic_vector(7 downto 0);
    signal d_req, d_vld, d_ack, d_rdy, d_done : std_logic := '0';   -- the DMA stand-in
    signal d_adr : std_logic_vector(AB-1 downto 0) := (others => '0');
    signal d_len : std_logic_vector(7 downto 0) := (others => '0');
    signal d_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal b_wr_req, b_wr_vld, b_wr_ack, b_wr_rdy, b_wr_done : std_logic;
    signal b_wr_adr : std_logic_vector(AB-1 downto 0);
    signal b_wr_len : std_logic_vector(7 downto 0);
    signal b_wr_dat : std_logic_vector(31 downto 0);
    signal b_wr_msk : std_logic_vector(3 downto 0);
    -- the device
    signal cke, csn, rasn, casn, wen : std_logic;
    signal dqm : std_logic_vector(3 downto 0);
    signal a : std_logic_vector(10 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(31 downto 0);
    -- registers
    signal reg_adr : std_logic_vector(3 downto 0) := (others => '0');
    -- the bench's own copy of the font, for the expected glyph pixels
    signal tf_addr : std_logic_vector(11 downto 0) := (others => '0');
    signal tf_data : std_logic_vector(7 downto 0);
    signal reg_di, reg_do : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_stb, reg_we : std_logic := '0';
    signal blt_busy : std_logic;
    -- bookkeeping
    signal fails : integer := 0;
    signal scan_bad, scan_bursts, scan_maxwait : integer := 0;
    signal scan_last_bad : time := 0 ns;
    signal dma_rounds : integer := 0;

    constant IMG_A : integer := 16#1B8000#;             -- words; 80 a row, 200 rows
    constant IMG_B : integer := 16#1BC000#;
    constant DSTUB : integer := 16#1BBF00#;             -- the DMA stand-in's 16 words
    constant SCR   : integer := 16#1C0000#;             -- scratch, rows of 256 words
    function pix(x, y : integer) return integer is
    begin
        return (x + 3 * y) mod 256;
    end function;
    function word(x4, y : integer) return std_logic_vector is
        variable w : std_logic_vector(31 downto 0);
    begin
        for b in 0 to 3 loop
            w(8 * b + 7 downto 8 * b) := std_logic_vector(to_unsigned(pix(4 * x4 + b, y), 8));
        end loop;
        return w;
    end function;
    -- the transparent test's source: holes (0) where (x + y) mod 3 = 0
    function tpix(x, y : integer) return integer is
    begin
        if (x + y) mod 3 = 0 then return 0; else return 1 + (x + 7 * y) mod 200; end if;
    end function;
    function tword(x4, y : integer) return std_logic_vector is
        variable w : std_logic_vector(31 downto 0);
    begin
        for b in 0 to 3 loop
            w(8 * b + 7 downto 8 * b) := std_logic_vector(to_unsigned(tpix(4 * x4 + b, y), 8));
        end loop;
        return w;
    end function;
    function u32(v : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(v, 32));
    end function;
    function bytes4(b0 : integer) return std_logic_vector is   -- bytes b0, b0+1, b0+2, b0+3
        variable w : std_logic_vector(31 downto 0);
    begin
        for b in 0 to 3 loop
            w(8 * b + 7 downto 8 * b) := std_logic_vector(to_unsigned((b0 + b) mod 256, 8));
        end loop;
        return w;
    end function;
begin
    clk  <= not clk after PERIOD / 2 when not finished else '0';
    dclk <= not clk;

    ctl : entity work.sdram20k
        generic map (CLK_HZ => 30857142, T_INIT_US => 2)
        port map (clk => clk, reset => reset,
                  wb_adr => adr, wb_dat_i => di, wb_dat_o => dout, wb_we => we, wb_stb => stb, wb_cyc => stb,
                  wb_ack => ack, ready => ready, stat_req => open, stat_hit => open,
                  ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
                  ln_dat => ln_dat, ln_vld => ln_vld, ln_done => ln_done,
                  wr_req => wr_req, wr_adr => wr_adr, wr_len => wr_len, wr_dat => wr_dat, wr_vld => wr_vld,
                  wr_msk => wr_msk, wr_ack => wr_ack, wr_rdy => wr_rdy, wr_done => wr_done,
                  sd_cke => cke, sd_cs_n => csn, sd_ras_n => rasn, sd_cas_n => casn, sd_we_n => wen,
                  sd_dqm => dqm, sd_a => a, sd_ba => ba, sd_dq => dq);
    dev : entity work.sdram20k_model
        generic map (T_POWER => 2 us)
        port map (clk => dclk, cke => cke, cs_n => csn, ras_n => rasn, cas_n => casn, we_n => wen,
                  dqm => dqm, a => a, ba => ba, dq => dq);
    lna : entity work.ln_arb
        generic map (ADDR_BITS => AB)
        port map (clk => clk, reset => reset,
                  a_req => s_req, a_adr => s_adr, a_len => s_len, a_ack => s_ack, a_vld => s_vld, a_done => s_done,
                  b_req => b_ln_req, b_adr => b_ln_adr, b_len => b_ln_len, b_ack => b_ln_ack, b_vld => b_ln_vld, b_done => b_ln_done,
                  m_req => ln_req, m_adr => ln_adr, m_len => ln_len, m_ack => ln_ack, m_vld => ln_vld, m_done => ln_done);
    wra : entity work.wr_arb
        generic map (ADDR_BITS => AB)
        port map (clk => clk, reset => reset,
                  a_req => d_req, a_adr => d_adr, a_len => d_len, a_dat => d_dat, a_msk => "1111", a_vld => d_vld,
                  a_ack => d_ack, a_rdy => d_rdy, a_done => d_done,
                  b_req => b_wr_req, b_adr => b_wr_adr, b_len => b_wr_len, b_dat => b_wr_dat, b_msk => b_wr_msk, b_vld => b_wr_vld,
                  b_ack => b_wr_ack, b_rdy => b_wr_rdy, b_done => b_wr_done,
                  m_req => wr_req, m_adr => wr_adr, m_len => wr_len, m_dat => wr_dat, m_msk => wr_msk, m_vld => wr_vld,
                  m_ack => wr_ack, m_rdy => wr_rdy, m_done => wr_done);
    dut : entity work.gpu_blt
        generic map (ADDR_BITS => AB, RD_LAT => 1)
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_di, reg_dat_o => reg_do, reg_stb => reg_stb, reg_we => reg_we,
                  ln_req => b_ln_req, ln_adr => b_ln_adr, ln_len => b_ln_len, ln_ack => b_ln_ack,
                  ln_dat => ln_dat, ln_vld => b_ln_vld, ln_done => b_ln_done,
                  wr_req => b_wr_req, wr_adr => b_wr_adr, wr_len => b_wr_len, wr_dat => b_wr_dat, wr_msk => b_wr_msk,
                  wr_vld => b_wr_vld, wr_ack => b_wr_ack, wr_rdy => b_wr_rdy, wr_done => b_wr_done, busy => blt_busy);
    tfont : entity work.font_rom
        port map (clk => clk, addr => tf_addr, data => tf_data);

    -- the scanout stand-in: every 6 us, words 0..255 of IMG_A (its rows 0..3) in
    -- two bursts, checked; the longest wait for the port is recorded
    scan : process
        variable n, wt : integer;
    begin
        wait until rows_ready;
        while not stop_stubs loop
            wait for 6 us;
            for b in 0 to 1 loop
                wait until rising_edge(clk);
                s_adr <= std_logic_vector(to_unsigned(IMG_A + 128 * b, AB)); s_len <= x"7F"; s_req <= '1';
                wt := 0;
                loop
                    wait until rising_edge(clk);
                    wt := wt + 1;
                    exit when s_ack = '1';
                end loop;
                s_req <= '0';
                if wt > scan_maxwait then scan_maxwait <= wt; end if;
                n := 0;
                loop
                    wait until rising_edge(clk);
                    if s_vld = '1' then
                        if ln_dat /= word((128 * b + n) mod 80, (128 * b + n) / 80) then
                            scan_bad <= scan_bad + 1;
                            if scan_bad < 12 then
                                report "  stand-in mismatch at " & time'image(now) & " burst " & integer'image(b) & " word " & integer'image(n)
                                     & " got " & to_hstring(ln_dat) & " want " & to_hstring(word((128 * b + n) mod 80, (128 * b + n) / 80))
                                     & " blt_busy=" & std_logic'image(blt_busy) & " cpu_stb=" & std_logic'image(stb) & " cpu_we=" & std_logic'image(we) severity note;
                            end if;
                            scan_last_bad <= now;
                        end if;
                        n := n + 1;
                    end if;
                    exit when s_done = '1';
                end loop;
                if n /= 128 then
                    scan_bad <= scan_bad + 1;
                    report "  stand-in: burst with " & integer'image(n) & " words at " & time'image(now) severity note;
                end if;
                scan_bursts <= scan_bursts + 1;
            end loop;
        end loop;
        wait;
    end process;

    -- the DMA stand-in: every 37 us, 16 words of a round-numbered pattern at DSTUB
    dmastub : process
        variable i : integer;
    begin
        wait until ready = '1';
        wait for 30 us;
        while not stop_stubs loop
            wait for 37 us;
            wait until rising_edge(clk);
            d_adr <= std_logic_vector(to_unsigned(DSTUB, AB)); d_len <= x"0F"; d_req <= '1';
            wait until rising_edge(clk) and d_ack = '1';
            d_req <= '0';
            i := 0;
            d_dat <= u32(16#25A50000# + dma_rounds * 16); d_vld <= '1';
            loop
                wait until rising_edge(clk);
                if d_rdy = '1' then
                    i := i + 1;
                    d_dat <= u32(16#25A50000# + dma_rounds * 16 + i);
                end if;
                exit when d_done = '1';
            end loop;
            d_vld <= '0';
            dma_rounds <= dma_rounds + 1;
        end loop;
        wait;
    end process;

    main : process
        variable v : std_logic_vector(31 downto 0);
        variable bad, nops, cyc, want, gclk : integer := 0;
        variable rej : boolean;
        type brow_t is array (0 to 39) of integer;
        variable mrow : brow_t;
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        procedure cpuw(wa : integer; d : std_logic_vector(31 downto 0)) is
        begin
            adr <= std_logic_vector(to_unsigned(wa, AB)); di <= d; we <= '1'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            stb <= '0'; we <= '0';
            wait until rising_edge(clk);
        end procedure;
        procedure cpur(wa : integer; variable d : out std_logic_vector(31 downto 0)) is
        begin
            adr <= std_logic_vector(to_unsigned(wa, AB)); we <= '0'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            d := dout;
            stb <= '0';
            wait until rising_edge(clk);
        end procedure;
        procedure regw(r : integer; v : std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(r, 4)); reg_di <= v; reg_stb <= '1'; reg_we <= '1';
            wait until rising_edge(clk);
            reg_stb <= '0'; reg_we <= '0';
        end procedure;
        procedure regr(r : integer; variable v : out std_logic_vector(31 downto 0)) is
        begin
            reg_adr <= std_logic_vector(to_unsigned(r, 4));
            wait until rising_edge(clk); wait until rising_edge(clk);
            v := reg_do;
        end procedure;
        -- program and start an operation, wait for it; rej = it was rejected
        procedure blt(op, dst, src, w, h, dstride, sstride, colour : integer; variable rej : out boolean) is
            variable guard : integer := 0;
        begin
            regw(0, u32(dst)); regw(1, u32(src)); regw(2, u32(w)); regw(3, u32(h));
            regw(4, u32(dstride)); regw(5, u32(sstride)); regw(6, u32(colour));
            regw(7, x"80000000" or u32(op));
            reg_adr <= "0111";
            loop
                wait until rising_edge(clk);
                guard := guard + 1;
                exit when reg_do(31) = '0' and guard > 3;
                exit when guard > 3_000_000;
            end loop;
            rej := reg_do(30) = '1';
            if guard > 3_000_000 then report "FAIL: the blitter never finished" severity note; fails <= fails + 1; end if;
        end procedure;
        procedure chkw(wa : integer; want : std_logic_vector(31 downto 0); tag : string; variable bad : inout integer) is
            variable v : std_logic_vector(31 downto 0);
        begin
            cpur(wa, v);
            if v /= want then
                bad := bad + 1;
                if bad <= 5 then report "  " & tag & ": word " & integer'image(wa) & " got " & to_hstring(v) & " want " & to_hstring(want) severity note; end if;
            end if;
        end procedure;
        procedure chkb(ba : integer; want : integer; tag : string; variable bad : inout integer) is
            variable v : std_logic_vector(31 downto 0);
            variable got : integer;
        begin
            cpur(ba / 4, v);
            got := to_integer(unsigned(v(8 * (ba mod 4) + 7 downto 8 * (ba mod 4))));
            if got /= want then
                bad := bad + 1;
                if bad <= 5 then report "  " & tag & ": byte " & integer'image(ba) & " got " & integer'image(got) & " want " & integer'image(want) severity note; end if;
            end if;
        end procedure;
        procedure doblt(op, dst, src, w, h, dstride, sstride, colour : integer) is   -- an operation that must be accepted
            variable r : boolean;
        begin
            blt(op, dst, src, w, h, dstride, sstride, colour, r);
            if r then report "FAIL: operation rejected unexpectedly" severity note; fails <= fails + 1;
            else nops := nops + 1; end if;
        end procedure;
        -- a glyph at BLT_DST (set by the caller): TXT_CHAR, then wait; gclk = clocks to not busy
        procedure glyph(ch, fg, bg : integer; tbg : boolean; variable rej : out boolean) is
            variable w : std_logic_vector(31 downto 0);
            variable guard : integer := 0;
        begin
            w := u32(ch + fg * 256 + bg * 65536);
            if tbg then w(24) := '1'; end if;
            regw(8, w);
            reg_adr <= "0111";
            loop
                wait until rising_edge(clk);
                guard := guard + 1;
                exit when reg_do(31) = '0' and guard > 3;
                exit when guard > 100_000;
            end loop;
            rej := reg_do(30) = '1' or guard > 100_000;
            if not rej then nops := nops + 1; end if;
            gclk := guard;
        end procedure;
        procedure fontrow(ch, r : integer; variable fr : out std_logic_vector(7 downto 0)) is
        begin
            tf_addr <= std_logic_vector(to_unsigned((ch - 32) * 16 + r, 12));
            wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
            fr := tf_data;
        end procedure;
        -- the 8 x 14 pixels of a glyph at pixel address dba (stride 1024), and when
        -- edges, the byte before and after each row must be the background 'back'
        procedure chkglyph(dba, ch, fg, bg : integer; tbg, edges : boolean; back : integer; tag : string; variable bad : inout integer) is
            variable fr : std_logic_vector(7 downto 0);
            variable want : integer;
        begin
            for r in 0 to 13 loop
                fontrow(ch, r, fr);
                for i in -1 to 8 loop
                    if i < 0 or i > 7 then
                        if edges then chkb(dba + r * 1024 + i, back, tag, bad); end if;
                    else
                        if fr(7 - i) = '1' then want := fg;
                        elsif tbg then want := back;
                        else want := bg; end if;
                        chkb(dba + r * 1024 + i, want, tag, bad);
                    end if;
                end loop;
            end loop;
        end procedure;
    begin
        wait for 3 * PERIOD; reset <= '0';
        wait until rising_edge(clk) and ready = '1';
        -- the images: IMG_A = pix(x, y), IMG_B = 0; sentinels in the scratch rows used
        for y in 0 to 199 loop
            for x4 in 0 to 79 loop
                cpuw(IMG_A + y * 80 + x4, word(x4, y));
                cpuw(IMG_B + y * 80 + x4, x"00000000");
            end loop;
            if y = 3 then rows_ready <= true; end if;    -- the stand-in may start reading them
        end loop;
        for r in 0 to 11 loop for x in 0 to 19 loop cpuw(SCR + 256 * r + x, x"11111111"); end loop; end loop;
        for r in 20 to 67 loop for x in 0 to 9 loop cpuw(SCR + 256 * r + x, x"11111111"); end loop; end loop;
        for r in 0 to 3 loop for x in 0 to 9 loop cpuw(SCR + 256 * (70 + r) + x, tword(x, r)); end loop; end loop;
        for r in 75 to 78 loop for x in 0 to 11 loop cpuw(SCR + 256 * r + x, x"33333333"); end loop; end loop;
        for x in 0 to 9 loop cpuw(SCR + 256 * 80 + x, bytes4(4 * x)); end loop;
        for x in 0 to 511 loop cpuw(SCR + 256 * 100 + x, x"11111111"); end loop;
        for r in 110 to 175 loop for x in 0 to 11 loop cpuw(SCR + 256 * r + x, x"11111111"); end loop; end loop;
        for r in 180 to 193 loop for x in 0 to 11 loop cpuw(SCR + 256 * r + x, x"33333333"); end loop; end loop;
        for r in 200 to 213 loop for x in 0 to 11 loop cpuw(SCR + 256 * r + x, x"11111111"); end loop; end loop;
        cpuw(16#1A0000#, x"22222222"); cpuw(16#1F4000#, x"22222222"); cpuw(16#1F0000#, x"22222222");
        report "images written at " & time'image(now) severity note;

        -- 1. an aligned fill
        doblt(0, 4 * SCR, 0, 64, 8, 1024, 0, 16#5A#);
        bad := 0;
        for r in 0 to 7 loop
            for x in 0 to 15 loop chkw(SCR + 256 * r + x, x"5A5A5A5A", "fill", bad); end loop;
            chkw(SCR + 256 * r + 16, x"11111111", "fill edge", bad);
        end loop;
        check(bad = 0, "fill 64x8 aligned: " & integer'image(bad) & " wrong");
        -- 2. a fill at byte offset 1, 13 wide: the edges stay
        doblt(0, 4 * (SCR + 256 * 10) + 1, 0, 13, 2, 1024, 0, 16#7E#);
        bad := 0;
        for r in 10 to 11 loop
            for bb in 0 to 19 loop
                if bb >= 1 and bb <= 13 then chkb(4 * (SCR + 256 * r) + bb, 16#7E#, "ufill", bad);
                else chkb(4 * (SCR + 256 * r) + bb, 16#11#, "ufill edge", bad); end if;
            end loop;
        end loop;
        check(bad = 0, "fill 13x2 at byte offset 1: edges masked (" & integer'image(bad) & " wrong)");
        -- 3. the aligned copy of a DOOM frame
        doblt(1, 4 * IMG_B, 4 * IMG_A, 320, 200, 320, 320, 0);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        bad := 0;
        for y in 0 to 199 loop
            if y = 0 or y = 1 or y = 99 or y = 198 or y = 199 then
                for x4 in 0 to 79 loop chkw(IMG_B + y * 80 + x4, word(x4, y), "copy", bad); end loop;
            else
                chkw(IMG_B + y * 80, word(0, y), "copy", bad); chkw(IMG_B + y * 80 + 79, word(79, y), "copy", bad);
                chkw(IMG_B + y * 80 + 37, word(37, y), "copy", bad);
            end if;
        end loop;
        check(bad = 0, "copy 320x200 aligned: " & integer'image(bad) & " wrong, about " & integer'image(cyc) & " clocks");
        -- 4. copies at all 16 byte alignments, 21x3, from row 5 of IMG_A
        bad := 0;
        for ds in 0 to 3 loop
            for ss in 0 to 3 loop
                doblt(1, 4 * (SCR + 256 * (20 + 3 * (4 * ds + ss))) + ds, 4 * (IMG_A + 80 * 5) + ss, 21, 3, 1024, 320, 0);
                for r in 0 to 2 loop
                    for bb in 0 to 27 loop
                        if bb >= ds and bb < ds + 21 then
                            chkb(4 * (SCR + 256 * (20 + 3 * (4 * ds + ss) + r)) + bb, pix(ss + bb - ds, 5 + r), "shift " & integer'image(ds) & "/" & integer'image(ss), bad);
                        else
                            chkb(4 * (SCR + 256 * (20 + 3 * (4 * ds + ss) + r)) + bb, 16#11#, "shift edge " & integer'image(ds) & "/" & integer'image(ss), bad);
                        end if;
                    end loop;
                end loop;
            end loop;
        end loop;
        check(bad = 0, "copies at all 16 byte alignments (21x3): " & integer'image(bad) & " wrong");
        -- 5. the transparent copy (colour 0 = holes), shifted 2 -> 3
        doblt(2, 4 * (SCR + 256 * 75) + 3, 4 * (SCR + 256 * 70) + 2, 30, 4, 1024, 1024, 0);
        bad := 0;
        for r in 0 to 3 loop
            for bb in 0 to 39 loop
                if bb >= 3 and bb < 33 then
                    if tpix(bb - 1, r) = 0 then want := 16#33#; else want := tpix(bb - 1, r); end if;
                else
                    want := 16#33#;
                end if;
                chkb(4 * (SCR + 256 * (75 + r)) + bb, want, "transparent", bad);
            end loop;
        end loop;
        check(bad = 0, "transparent copy 30x4 (holes keep the destination): " & integer'image(bad) & " wrong");
        -- 6. scroll up: IMG_B rows 0..198 <- rows 1..199 (top-down order)
        doblt(1, 4 * IMG_B, 4 * (IMG_B + 80), 320, 199, 320, 320, 0);
        bad := 0;
        for y in 0 to 199 loop
            if y <= 1 or y = 100 or y >= 197 then
                for x4 in 0 to 79 loop
                    if y <= 198 then chkw(IMG_B + y * 80 + x4, word(x4, y + 1), "scroll up", bad);
                    else chkw(IMG_B + y * 80 + x4, word(x4, 199), "scroll up last", bad); end if;
                end loop;
            else
                chkw(IMG_B + y * 80, word(0, y + 1), "scroll up", bad); chkw(IMG_B + y * 80 + 79, word(79, y + 1), "scroll up", bad);
            end if;
        end loop;
        check(bad = 0, "scroll up 320x199 in place: " & integer'image(bad) & " wrong");
        -- 7. scroll down: rows 1..199 <- rows 0..198 (bottom-up order); row r = pix(x, r) again
        doblt(1, 4 * (IMG_B + 80), 4 * IMG_B, 320, 199, 320, 320, 0);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        bad := 0;
        for y in 0 to 199 loop
            if y <= 2 or y = 100 or y = 199 then
                for x4 in 0 to 79 loop
                    if y >= 1 then chkw(IMG_B + y * 80 + x4, word(x4, y), "scroll down", bad);
                    else chkw(IMG_B + x4, word(x4, 1), "scroll down row 0", bad); end if;
                end loop;
            else
                chkw(IMG_B + y * 80, word(0, y), "scroll down", bad); chkw(IMG_B + y * 80 + 79, word(79, y), "scroll down", bad);
            end if;
        end loop;
        check(bad = 0, "scroll down 320x199 in place (bottom-up): " & integer'image(bad) & " wrong, about " & integer'image(cyc) & " clocks");
        -- 8. in-row overlaps, both directions (memmove)
        for i in 0 to 39 loop mrow(i) := i; end loop;
        doblt(1, 4 * (SCR + 256 * 80) + 1, 4 * (SCR + 256 * 80), 36, 1, 1024, 1024, 0);
        for i in 36 downto 1 loop mrow(i) := mrow(i - 1); end loop;
        bad := 0;
        for i in 0 to 39 loop chkb(4 * (SCR + 256 * 80) + i, mrow(i), "memmove +1", bad); end loop;
        check(bad = 0, "in-row overlap, destination 1 byte up: " & integer'image(bad) & " wrong");
        doblt(1, 4 * (SCR + 256 * 80), 4 * (SCR + 256 * 80) + 2, 30, 1, 1024, 1024, 0);
        for i in 0 to 29 loop mrow(i) := mrow(i + 2); end loop;
        bad := 0;
        for i in 0 to 39 loop chkb(4 * (SCR + 256 * 80) + i, mrow(i), "memmove -2", bad); end loop;
        check(bad = 0, "in-row overlap, destination 2 bytes down: " & integer'image(bad) & " wrong");
        -- 9. the range checks
        blt(0, 4 * 16#1A0000#, 0, 8, 1, 1024, 0, 16#99#, rej);
        bad := 0; chkw(16#1A0000#, x"22222222", "below", bad);
        check(rej and bad = 0, "a fill below the GPU's memory is rejected, nothing written");
        blt(0, 4 * SCR, 0, 0, 1, 1024, 0, 0, rej);    check(rej, "W = 0 rejected");
        blt(0, 4 * SCR, 0, 2041, 1, 1024, 0, 0, rej); check(rej, "W = 2041 rejected");
        blt(0, 4 * SCR, 0, 8, 0, 1024, 0, 0, rej);    check(rej, "H = 0 rejected");
        blt(0, 4 * 16#1F3FFF# + 2, 0, 4, 1, 1024, 0, 16#99#, rej);
        bad := 0; chkw(16#1F4000#, x"22222222", "above", bad);
        check(rej and bad = 0, "a fill ending past the GPU's memory is rejected, nothing written");
        blt(1, 4 * SCR, 16#7FFFFE#, 8, 1, 1024, 1024, 0, rej);
        check(rej, "a copy whose source leaves the SDRAM is rejected");
        blt(0, 4 * 16#1F3F00#, 0, 1024, 2, 1024, 0, 16#44#, rej);
        bad := 0; chkw(16#1F3F00#, x"44444444", "partial row 0", bad); chkw(16#1F3FFF#, x"44444444", "partial row 0 end", bad);
        chkw(16#1F4000#, x"22222222", "partial row 1", bad);
        check(rej and bad = 0, "a second row outside the memory: rejected after the first row");
        doblt(0, 4 * (SCR + 256 * 100), 0, 2040, 1, 1024, 0, 16#66#);
        bad := 0; chkb(4 * (SCR + 256 * 100), 16#66#, "w2040", bad); chkb(4 * (SCR + 256 * 100) + 2039, 16#66#, "w2040", bad);
        chkb(4 * (SCR + 256 * 100) + 2040, 16#11#, "w2040 edge", bad);
        check(bad = 0, "W = 2040 accepted, its edge exact");
        -- 10. the counter of completed operations
        regr(7, v);
        check(to_integer(unsigned(v(15 downto 0))) = nops and v(31) = '0',
              "operations completed = " & integer'image(to_integer(unsigned(v(15 downto 0)))) & " (expected " & integer'image(nops) & "), not busy");
        -- 10b. the text drawer: 'A' aligned and at byte offsets 1..3, 'K' with a
        -- transparent background, a string by auto-advance, a glyph out of range
        regw(0, u32(4 * (SCR + 256 * 110) + 4)); regw(4, u32(1024));
        glyph(16#41#, 16#F0#, 16#0F#, false, rej);
        bad := 0; chkglyph(4 * (SCR + 256 * 110) + 4, 16#41#, 16#F0#, 16#0F#, false, true, 16#11#, "glyph A", bad);
        regr(0, v);
        check(not rej and bad = 0 and to_integer(unsigned(v)) = 4 * (SCR + 256 * 110) + 12,
              "glyph 'A' aligned: " & integer'image(bad) & " wrong, BLT_DST advanced by 8, about " & integer'image(gclk) & " clocks");
        bad := 0;
        for o in 1 to 3 loop
            regw(0, u32(4 * (SCR + 256 * (110 + 16 * o)) + 4 + o));
            glyph(16#41#, 16#F0#, 16#0F#, false, rej);
            if rej then bad := bad + 1000; end if;
            chkglyph(4 * (SCR + 256 * (110 + 16 * o)) + 4 + o, 16#41#, 16#F0#, 16#0F#, false, true, 16#11#, "glyph A +" & integer'image(o), bad);
        end loop;
        check(bad = 0, "glyph 'A' at byte offsets 1..3: " & integer'image(bad) & " wrong");
        regw(0, u32(4 * (SCR + 256 * 180) + 6));
        glyph(16#4B#, 16#E0#, 16#00#, true, rej);
        bad := 0; chkglyph(4 * (SCR + 256 * 180) + 6, 16#4B#, 16#E0#, 16#00#, true, true, 16#33#, "glyph K transparent", bad);
        check(not rej and bad = 0, "glyph 'K' with a transparent background at byte offset 2: " & integer'image(bad) & " wrong");
        regw(0, u32(4 * (SCR + 256 * 200) + 7));
        glyph(16#4B#, 16#FF#, 16#01#, false, rej);
        glyph(16#72#, 16#FF#, 16#01#, false, rej);
        glyph(16#6F#, 16#FF#, 16#01#, false, rej);
        glyph(16#6E#, 16#FF#, 16#01#, false, rej);
        bad := 0;
        chkglyph(4 * (SCR + 256 * 200) + 7, 16#4B#, 16#FF#, 16#01#, false, false, 0, "string K", bad);
        chkglyph(4 * (SCR + 256 * 200) + 15, 16#72#, 16#FF#, 16#01#, false, false, 0, "string r", bad);
        chkglyph(4 * (SCR + 256 * 200) + 23, 16#6F#, 16#FF#, 16#01#, false, false, 0, "string o", bad);
        chkglyph(4 * (SCR + 256 * 200) + 31, 16#6E#, 16#FF#, 16#01#, false, false, 0, "string n", bad);
        for r in 0 to 13 loop
            chkb(4 * (SCR + 256 * (200 + r)) + 6, 16#11#, "string left edge", bad);
            chkb(4 * (SCR + 256 * (200 + r)) + 39, 16#11#, "string right edge", bad);
        end loop;
        regr(0, v);
        check(bad = 0 and to_integer(unsigned(v)) = 4 * (SCR + 256 * 200) + 39,
              "the string 'Kron' by auto-advance at byte offset 3: " & integer'image(bad) & " wrong, BLT_DST at its end");
        regw(0, u32(4 * 16#1A0000#));
        glyph(16#41#, 1, 0, false, rej);
        bad := 0; chkw(16#1A0000#, x"22222222", "glyph below", bad);
        check(rej and bad = 0, "a glyph below the GPU's memory is rejected, nothing written");
        regr(7, v);
        check(to_integer(unsigned(v(15 downto 0))) = nops, "operations completed = " & integer'image(to_integer(unsigned(v(15 downto 0)))) & " after the glyphs (expected " & integer'image(nops) & ")");
        -- 11. the full-screen fill, timed
        doblt(0, 4 * SCR, 0, 1024, 768, 1024, 0, 16#77#);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        bad := 0;
        chkw(SCR, x"77777777", "big fill", bad); chkw(SCR + 256 * 383 + 100, x"77777777", "big fill", bad);
        chkw(SCR + 256 * 767 + 255, x"77777777", "big fill", bad); chkw(16#1F0000#, x"22222222", "big fill end", bad);
        check(bad = 0, "fill 1024x768: " & integer'image(bad) & " wrong, about " & integer'image(cyc) & " clocks (" & integer'image(cyc / 30857) & " ms)");
        -- the stand-ins
        stop_stubs <= true;
        wait for 100 us;
        check(scan_bad = 0 and scan_bursts > 200, "scanout stand-in: " & integer'image(scan_bursts) & " bursts, " & integer'image(scan_bad) & " wrong (last at " & time'image(scan_last_bad) & ")");
        check(scan_maxwait < 300, "scanout stand-in's longest wait for the port: " & integer'image(scan_maxwait) & " clocks");
        bad := 0;
        for i in 0 to 15 loop chkw(DSTUB + i, u32(16#25A50000# + (dma_rounds - 1) * 16 + i), "dma stand-in", bad); end loop;
        check(dma_rounds > 3 and bad = 0, "DMA stand-in: " & integer'image(dma_rounds) & " rounds, the last one intact (" & integer'image(bad) & " wrong)");
        -- 12. the same two operations with the SDRAM to themselves: the engine's own pace
        doblt(1, 4 * IMG_B, 4 * IMG_A, 320, 200, 320, 320, 0);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        report "PASS: copy 320x200 alone: about " & integer'image(cyc) & " clocks (" & integer'image(cyc * 1000 / 30857) & " us)" severity note;
        doblt(0, 4 * SCR, 0, 1024, 768, 1024, 0, 16#78#);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        report "PASS: fill 1024x768 alone: about " & integer'image(cyc) & " clocks (" & integer'image(cyc * 1000 / 30857) & " us)" severity note;
        doblt(1, 4 * SCR, 4 * (SCR + 1024 / 4 * 14), 1024, 754, 1024, 1024, 0);
        regr(7, v); cyc := to_integer(unsigned(v(29 downto 16))) * 1024;
        report "PASS: scroll 1024x754 alone (a console scroll by one text row): about " & integer'image(cyc) & " clocks (" & integer'image(cyc * 1000 / 30857) & " us)" severity note;
        wait for 1 us;
        if fails = 0 then report "ALL PASS" severity note; else report integer'image(fails) & " FAILED" severity note; end if;
        finished <= true; stop;
    end process;
end sim;
