library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- src/sdram20k.vhdl against the strict model, the device clocked 180 degrees
-- out of phase exactly as in the top level. A shadow array checks every read.
-- The access mix is what the Kronos cache produces plus the corners an
-- open-row controller can get wrong:
--   * back-to-back requests with stb HELD across the ack (dirty flush + refill)
--   * the same row again (row hit), another row in the same bank (PRE+ACT),
--     another bank (ACT with the first row left open)
--   * idle stretches long enough for refreshes to land between requests
--   * (2026-11-28) the WRITE PORT: runs of 1..128 words from arbitrary
--     offsets, some across a 256-word block, random byte masks, producer
--     pauses, wb accesses in between -- then the region read back through wb:
--     with BANK_XOR every port must map a word to the same place
-- Generics let run_sdram_checks.sh run the negative controls, both clocks and
-- the controller's old policy (AUTO_PRE / BANK_XOR false).
entity tb_sdram20k is
    generic (
        CLK_HZ_CTRL : integer := 30857142;  -- what the controller is TOLD
        CLK_PS      : integer := 32407;     -- the real clock (30.857 MHz; 46.286 = 21605)
        CAP_ADJ     : integer := 0;
        AUTO_PRE    : boolean := true;
        BANK_XOR    : boolean := true;
        AP_ADJ      : integer := 0;
        WRA_CTRL    : integer := 8;         -- the controller's T_WRA_NS (the model: 7.5 ns)
        RAS_CTRL    : integer := 42;        -- the controller's T_RAS_NS (the model: 42 ns)
        RCD_CTRL    : integer := 18;        -- the controller's T_RCD_NS (the model: 18 ns)
        BR_EARLY    : boolean := false;     -- the burst negative control
        N_OPS       : integer := 20000
    );
end tb_sdram20k;

architecture tb of tb_sdram20k is
    constant PERIOD : time := CLK_PS * 1 ps;
    signal clk, dclk : std_logic := '0';
    signal reset : std_logic := '1';
    signal adr : std_logic_vector(20 downto 0) := (others => '0');
    signal di, do : std_logic_vector(31 downto 0) := (others => '0');
    signal we, stb, ack, ready : std_logic := '0';
    signal blen : std_logic_vector(1 downto 0) := "00";
    signal sreq, shit : std_logic;
    -- the line port
    signal ln_req, ln_ack, ln_vld, ln_done : std_logic := '0';
    signal ln_adr : std_logic_vector(20 downto 0) := (others => '0');
    signal ln_len : std_logic_vector(7 downto 0) := (others => '0');
    signal ln_dat : std_logic_vector(31 downto 0);
    signal ln_count, ln_errors : natural := 0;        -- words received / wrong, by the collector
    signal ln_expect_base : natural := 0;             -- slot of the first expected word
    signal ln_collect : boolean := false;
    -- the write port
    signal wr_req, wr_vld, wr_ack, wr_rdy, wr_done : std_logic := '0';
    signal wr_adr : std_logic_vector(20 downto 0) := (others => '0');
    signal wr_len : std_logic_vector(7 downto 0) := (others => '0');
    signal wr_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal wr_msk : std_logic_vector(3 downto 0) := "1111";
    signal cke, csn, rasn, casn, wen : std_logic;
    signal dqm : std_logic_vector(3 downto 0);
    signal a : std_logic_vector(10 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(31 downto 0);
    signal done : boolean := false;
    signal n_req, n_hit : natural := 0;
begin
    clk  <= not clk after PERIOD / 2 when not done else '0';
    dclk <= not clk;                         -- CLKOUTP, 180 degrees

    ctl : entity work.sdram20k
        generic map (CLK_HZ => CLK_HZ_CTRL, CAP_ADJ => CAP_ADJ,
                     AUTO_PRE => AUTO_PRE, BANK_XOR => BANK_XOR, AP_ADJ => AP_ADJ,
                     T_WRA_NS => WRA_CTRL, T_RAS_NS => RAS_CTRL, T_RCD_NS => RCD_CTRL,
                     BR_EARLY => BR_EARLY)
        port map (clk => clk, reset => reset,
                  wb_adr => adr, wb_blen => blen, wb_dat_i => di, wb_dat_o => do, wb_we => we,
                  wb_stb => stb, wb_cyc => stb, wb_ack => ack, ready => ready,
                  stat_req => sreq, stat_hit => shit,
            ln_req => ln_req, ln_adr => ln_adr, ln_len => ln_len, ln_ack => ln_ack,
            ln_dat => ln_dat, ln_vld => ln_vld, ln_done => ln_done,
                  wr_req => wr_req, wr_adr => wr_adr, wr_len => wr_len, wr_dat => wr_dat,
                  wr_vld => wr_vld, wr_msk => wr_msk, wr_ack => wr_ack, wr_rdy => wr_rdy,
                  wr_done => wr_done,
                  sd_cke => cke, sd_cs_n => csn, sd_ras_n => rasn,
                  sd_cas_n => casn, sd_we_n => wen, sd_dqm => dqm,
                  sd_a => a, sd_ba => ba, sd_dq => dq);

    dev : entity work.sdram20k_model
        port map (clk => dclk, cke => cke, cs_n => csn, ras_n => rasn,
                  cas_n => casn, we_n => wen, dqm => dqm, a => a, ba => ba,
                  dq => dq);

    collect : process (clk)
        variable k : natural;
    begin
        if rising_edge(clk) then
            if not ln_collect then
                ln_count <= 0;
            elsif ln_vld = '1' then
                k := ln_expect_base + ln_count;
                if ln_dat /= std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 40503 + 12345) mod 65536, 16)) then
                    ln_errors <= ln_errors + 1;
                    if ln_errors < 8 then
                        report "LINE word " & integer'image(ln_count) & " of a run from slot " & integer'image(ln_expect_base)
                             & ": " & to_hstring(ln_dat) severity error;
                    end if;
                end if;
                ln_count <= ln_count + 1;
            end if;
        end if;
    end process;

    stats : process (clk)
    begin
        if rising_edge(clk) and sreq = '1' then
            n_req <= n_req + 1;
            if shit = '1' then n_hit <= n_hit + 1; end if;
        end if;
    end process;

    drive : process
        -- shadow of a 64K-word window spread over every bank and many rows:
        -- address = (k * 977 + base) mod 2M keeps hits AND misses frequent
        constant SH : integer := 4096;
        type sh_t is array (0 to SH - 1) of std_logic_vector(31 downto 0);
        variable shadow : sh_t := (others => (others => '0'));
        variable seed   : unsigned(31 downto 0) := x"12345678";
        variable r      : integer;
        variable slot   : integer;
        variable wadr   : unsigned(20 downto 0);
        variable errors : natural := 0;
        variable cycles : natural := 0;
        variable t0, t1 : time;
        constant LN_BASE : integer := 1024 * 13 * 200 + 512;    -- a region the slots never touch
        variable ln_start, ln_n, ln_total, ln_cycles, ln_errors_seen : natural := 0;
        -- the write port's region: rows 600-601, which neither the slots
        -- (multiples of 13) nor the line port's region use
        constant WP_BASE : integer := 600 * 1024 + 100;
        constant WP_N    : integer := 1024;
        type wp_t is array (0 to WP_N - 1) of std_logic_vector(31 downto 0);
        variable wps     : wp_t;
        variable wp_start, wp_len, wp_total, wp_words_err : natural := 0;
        variable br_start, br_n, br_total, br_errors : natural := 0;
        variable k : natural;
        variable wv      : std_logic_vector(31 downto 0);
        variable wm      : std_logic_vector(3 downto 0);

        impure function rnd return integer is
        begin
            seed := seed(30 downto 0) & (seed(31) xor seed(21) xor seed(1) xor seed(0));
            return to_integer(seed(15 downto 0));
        end function;

        function slot_adr(k : integer) return unsigned is
        begin
            -- slot -> address: 8 slots share a row, spread across 4 banks
            -- and 128 rows
            return to_unsigned((k mod 8) + ((k / 8) mod 4) * 256
                               + ((k / 32) mod 128) * 1024 * 13, 21);
        end function;
    begin
        wait for 3 * PERIOD;
        reset <= '0';
        wait until rising_edge(clk) and ready = '1';
        t0 := now;

        -- every slot written once so every read has a known answer
        for k in 0 to SH - 1 loop
            shadow(k) := std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 40503 + 17) mod 65536, 16));
        end loop;
        for k in 0 to SH - 1 loop
            adr <= std_logic_vector(slot_adr(k)); di <= shadow(k);
            we <= '1'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
        end loop;
        stb <= '0'; we <= '0';

        for n in 1 to N_OPS loop
            r := rnd;
            -- locality: half the time stay near the last slot
            if r mod 2 = 0 then
                slot := (slot + 1 + (r / 2) mod 3) mod SH;
            else
                slot := (r / 2) mod SH;
            end if;
            adr <= std_logic_vector(slot_adr(slot));
            if (r / 8) mod 3 = 0 then
                shadow(slot) := std_logic_vector(to_unsigned(rnd, 16) & to_unsigned(rnd, 16));
                di <= shadow(slot); we <= '1';
            else
                we <= '0';
            end if;
            stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            if we = '0' and do /= shadow(slot) then
                errors := errors + 1;
                if errors <= 10 then
                    report "MISMATCH slot " & integer'image(slot) & " adr "
                         & to_hstring(slot_adr(slot)) & ": read " & to_hstring(do)
                         & " expected " & to_hstring(shadow(slot)) severity error;
                end if;
            end if;
            -- stb stays HELD into the next request two times in three (the
            -- cache's back-to-back pattern); otherwise drop it for a while
            if (r / 64) mod 3 = 2 then
                stb <= '0'; we <= '0';
                for i in 1 to (r / 256) mod 40 loop
                    wait until rising_edge(clk);
                end loop;
            end if;
        end loop;
        stb <= '0';

        -- ---- the line port: a contiguous region of 1024 words (4 banks x 256,
        -- the pattern a scanout line sees), then runs of 1..128 words from
        -- arbitrary offsets, some crossing a bank boundary, some into rows
        -- another bank holds open, while the wb side keeps hammering between runs
        for k in 0 to 1023 loop
            adr <= std_logic_vector(to_unsigned(LN_BASE + k, 21));
            di <= std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 40503 + 12345) mod 65536, 16));
            we <= '1'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
        end loop;
        stb <= '0'; we <= '0';
        for n in 1 to 60 loop
            r := rnd;
            ln_start := (r mod 900);
            ln_n := 1 + ((r / 1024) mod 128);
            if ln_start + ln_n > 1024 then ln_n := 1024 - ln_start; end if;
            -- a wb access to some other row first, so rows are often wrong
            adr <= std_logic_vector(slot_adr((r / 4) mod SH)); we <= '0'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            stb <= '0';
            ln_expect_base <= ln_start; ln_errors_seen := ln_errors;
            ln_adr <= std_logic_vector(to_unsigned(LN_BASE + ln_start, 21));
            ln_len <= std_logic_vector(to_unsigned(ln_n - 1, 8));
            ln_req <= '1'; ln_collect <= true;
            wait until rising_edge(clk) and ln_ack = '1';
            ln_req <= '0';
            -- the wb side asks for a word right away: it must wait, then be served
            adr <= std_logic_vector(slot_adr((r / 8) mod SH)); we <= '0'; stb <= '1';
            t1 := now;
            wait until rising_edge(clk) and ack = '1';
            stb <= '0';
            if do /= shadow((r / 8) mod SH) then
                errors := errors + 1;
                report "MISMATCH wb after a line run" severity error;
            end if;
            if ln_count < ln_n then
                wait until ln_done = '1' for 2000 * PERIOD;
            end if;
            wait until rising_edge(clk);
            ln_collect <= false;
            if ln_count /= ln_n then
                errors := errors + 1;
                report "LINE run " & integer'image(n) & ": " & integer'image(ln_count) & " words for " & integer'image(ln_n) severity error;
            end if;
            if ln_errors /= ln_errors_seen then errors := errors + 1; end if;
            ln_total := ln_total + ln_n;
            ln_cycles := ln_cycles + (now - t1) / PERIOD;
        end loop;
        report "LINE PORT: " & integer'image(ln_total) & " words in 60 runs, " & integer'image(ln_errors)
             & " wrong words; the wb word after a run came back within " & integer'image(ln_cycles / 60) & " cycles on average";

        -- ---- wb BURST READS (2026-12-02, the SDRAM refill path): runs of
        -- 2..4 words through the LN_BASE region (its pattern is known),
        -- offsets including the row-boundary clamp, singles and writes in
        -- between so the runs start from closed banks, foreign rows and
        -- rows the line port left open alike
        br_total := 0; br_errors := 0;
        for n in 1 to 400 loop
            r := rnd;
            br_start := r mod 1020;
            br_n := 2 + (r / 2048) mod 3;              -- 2..4 words asked
            wadr := to_unsigned(LN_BASE + br_start, 21);
            -- the controller clamps the run at the row end: expect fewer acks
            if 255 - to_integer(wadr(7 downto 0)) + 1 < br_n then
                br_n := 255 - to_integer(wadr(7 downto 0)) + 1;
            end if;
            adr <= std_logic_vector(wadr);
            blen <= std_logic_vector(to_unsigned(2 + (r / 2048) mod 3 - 1, 2));
            we <= '0'; stb <= '1';
            for i in 0 to br_n - 1 loop
                wait until rising_edge(clk) and ack = '1';
                k := br_start + i;
                if do /= std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 40503 + 12345) mod 65536, 16)) then
                    br_errors := br_errors + 1;
                    if br_errors <= 8 then
                        report "BURST word " & integer'image(i) & " of a run from "
                             & integer'image(br_start) & ": " & to_hstring(do) severity error;
                    end if;
                end if;
            end loop;
            blen <= "00"; stb <= '0';
            br_total := br_total + br_n;
            -- break the rows now and then: a write, or a single elsewhere
            if (r / 16) mod 3 = 0 then
                slot := (r / 64) mod SH;
                shadow(slot) := std_logic_vector(to_unsigned(rnd, 16) & to_unsigned(rnd, 16));
                adr <= std_logic_vector(slot_adr(slot)); di <= shadow(slot);
                we <= '1'; stb <= '1';
                wait until rising_edge(clk) and ack = '1';
                stb <= '0'; we <= '0';
            elsif (r / 16) mod 3 = 1 then
                for i in 1 to 1 + (r / 256) mod 30 loop
                    wait until rising_edge(clk);        -- refreshes land here
                end loop;
            end if;
        end loop;
        errors := errors + br_errors;
        report "BURSTS: " & integer'image(br_total) & " words in 400 runs, "
             & integer'image(br_errors) & " wrong";

        -- ---- the write port: fill the region through wb, overwrite runs of it
        -- through the port (byte masks, pauses, wb traffic between runs), then
        -- read all of it back through wb
        for k in 0 to WP_N - 1 loop
            wps(k) := std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 25173 + 13849) mod 65536, 16));
            adr <= std_logic_vector(to_unsigned(WP_BASE + k, 21)); di <= wps(k);
            we <= '1'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
        end loop;
        stb <= '0'; we <= '0';
        for n in 1 to 40 loop
            r := rnd;
            wp_start := r mod 900;
            wp_len := 1 + ((r / 1024) mod 128);
            if wp_start + wp_len > WP_N then wp_len := WP_N - wp_start; end if;
            -- a wb write and a read elsewhere first: banks auto-precharging, rows wrong
            slot := (r / 4) mod SH;
            shadow(slot) := std_logic_vector(to_unsigned(rnd, 16) & to_unsigned(rnd, 16));
            adr <= std_logic_vector(slot_adr(slot)); di <= shadow(slot); we <= '1'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            adr <= std_logic_vector(slot_adr((slot + 9) mod SH)); we <= '0';
            wait until rising_edge(clk) and ack = '1';
            if do /= shadow((slot + 9) mod SH) then
                errors := errors + 1;
                report "MISMATCH wb before a write-port run" severity error;
            end if;
            stb <= '0';
            wr_adr <= std_logic_vector(to_unsigned(WP_BASE + wp_start, 21));
            wr_len <= std_logic_vector(to_unsigned(wp_len - 1, 8));
            wr_req <= '1';
            wait until rising_edge(clk) and wr_ack = '1';
            wr_req <= '0';
            for k in 0 to wp_len - 1 loop
                wv := std_logic_vector(to_unsigned(rnd, 16) & to_unsigned(rnd, 16));
                if rnd mod 4 = 0 then
                    wm := std_logic_vector(to_unsigned(rnd mod 16, 4));
                else
                    wm := "1111";
                end if;
                for i in 0 to 3 loop
                    if wm(i) = '1' then wps(wp_start + k)(8*i+7 downto 8*i) := wv(8*i+7 downto 8*i); end if;
                end loop;
                if rnd mod 8 = 0 then                       -- the producer pauses
                    wr_vld <= '0';
                    for i in 1 to 1 + rnd mod 5 loop wait until rising_edge(clk); end loop;
                end if;
                wr_dat <= wv; wr_msk <= wm; wr_vld <= '1';
                wait until rising_edge(clk) and wr_rdy = '1';
            end loop;
            wr_vld <= '0'; wr_msk <= "1111";
            if wr_done /= '1' then
                wait until rising_edge(clk) and wr_done = '1' for 400 * PERIOD;
            end if;
            wp_total := wp_total + wp_len;
        end loop;
        for k in 0 to WP_N - 1 loop
            adr <= std_logic_vector(to_unsigned(WP_BASE + k, 21)); we <= '0'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            if do /= wps(k) then
                wp_words_err := wp_words_err + 1;
                if wp_words_err <= 8 then
                    report "WRITE PORT word " & integer'image(k) & ": read " & to_hstring(do)
                         & " expected " & to_hstring(wps(k)) severity error;
                end if;
            end if;
        end loop;
        stb <= '0';
        errors := errors + wp_words_err;
        -- and the slots are still right after all of it
        for k in 0 to SH - 1 loop
            adr <= std_logic_vector(slot_adr(k)); we <= '0'; stb <= '1';
            wait until rising_edge(clk) and ack = '1';
            if do /= shadow(k) then
                errors := errors + 1;
                if errors <= 10 then report "MISMATCH final slot " & integer'image(k) severity error; end if;
            end if;
        end loop;
        stb <= '0';
        report "WRITE PORT: " & integer'image(wp_total) & " words in 40 runs, " & integer'image(wp_words_err)
             & " wrong words in the region read back";

        report "SDRAM20K: " & integer'image(N_OPS) & " ops, " & integer'image(errors)
             & " mismatches, row hits " & integer'image(n_hit) & "/" & integer'image(n_req)
             & ", " & integer'image((now - t0) / PERIOD) & " cycles";
        if errors = 0 then
            report "SDRAM20K PASS";
        else
            report "SDRAM20K FAIL" severity failure;
        end if;
        done <= true;
        wait;
    end process;
end architecture tb;
