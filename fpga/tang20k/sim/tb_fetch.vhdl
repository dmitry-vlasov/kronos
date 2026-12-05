-- tb_fetch.vhdl -- the FetchUnit alone against a scripted cache port
-- (direction 8 phase 2 step 1). The port model serves a 1 KB image with a
-- configurable miss pattern and CHECKS the protocol the PREFETCH=1 cache
-- really has: a request is accepted at any edge with a_read = '1' (stall-
-- free), the word arrives on the first d_ready cycle after the request
-- cycle, and the address must hold still from the pulse to the landing.
-- The consumer walks byte streams with imm8 skids, short-jump redirects
-- (dec_pc/inc_pc), rg_pc redirects, reset_pc windows, a trap recovery and
-- random D-side stalls, and compares every byte against the image.
--   sim/run_fetch_checks.sh builds and runs it; it prints FETCH-CHECKS PASS.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_textio.all;
use std.textio.all;

entity tb_fetch is
    generic (NOBYP : integer := 0);   -- run_fetch_checks.sh runs both
end tb_fetch;

architecture tb of tb_fetch is
    signal clock    : std_logic := '0';
    signal reset    : std_logic := '1';
    signal pc_inp   : std_logic_vector(31 downto 0) := (others => '0');
    signal pc_out   : std_logic_vector(23 downto 0);
    signal write_pc : std_logic := '0';
    signal write_f  : std_logic := '0';
    signal dec_pc   : std_logic := '0';
    signal inc_pc   : std_logic := '0';
    signal reset_pc : std_logic := '0';
    signal cmd_end  : std_logic := '0';
    signal i_bus    : std_logic_vector(7 downto 0);
    signal i_read   : std_logic := '0';
    signal i_error  : std_logic;
    signal i_ready  : std_logic;
    signal i_bus2   : std_logic_vector(7 downto 0);   -- the imm8 fuse lane
    signal i_ok2    : std_logic;
    signal i_err2   : std_logic;
    signal i_read2  : std_logic := '0';
    signal i_fuse   : std_logic := '0';
    signal nfused   : integer := 0;                   -- fused double consumes
    signal nplain   : integer := 0;                   -- fallbacks (ok2 = 0)
    signal i_ok2r   : std_logic;                      -- the side slot (step 3)
    signal i_bus3   : std_logic_vector(7 downto 0);
    signal i_ok3    : std_logic;
    signal i_err3   : std_logic;
    signal i_take   : std_logic := '0';
    signal i_hint   : std_logic := '0';
    signal i_hdir   : std_logic := '0';
    signal i_hras   : std_logic := '0';
    signal i_rpush  : std_logic := '0';
    signal ncommit  : integer := 0;                   -- taken commits done
    signal cycles   : integer := 0;                   -- free-running counter
    signal a_bus    : std_logic_vector(31 downto 0);
    signal a_blen   : std_logic_vector(1 downto 0);
    signal a_read   : std_logic;
    signal d_bus    : std_logic_vector(31 downto 0);
    signal d_error  : std_logic := '0';
    signal d_ready  : std_logic;
    signal d_vld    : std_logic := '0';
    signal d_last   : std_logic := '0';
    signal stall    : std_logic;
    signal trap     : std_logic := '0';
    signal d_stall  : std_logic := '0';       -- the D side's share of stall
    signal done     : boolean := false;

    -- the image: word w = 4 bytes w*4, w*4+1 .. (b(a) = a mod 251, never 0)
    type img_t is array (0 to 255) of std_logic_vector(31 downto 0);
    function mkimg return img_t is
        variable r : img_t;
        variable b : integer;
    begin
        for w in img_t'range loop
            for k in 0 to 3 loop
                b := (w * 4 + k) mod 251 + 1;
                r(w)(k * 8 + 7 downto k * 8) := conv_std_logic_vector(b, 8);
            end loop;
        end loop;
        return r;
    end;
    constant IMG : img_t := mkimg;
    constant FBASE : integer := 64;           -- the code frame's word base

    -- the port model's state
    signal p_busy   : integer := 0;           -- cycles until the miss lands
    signal p_pend   : boolean := false;       -- a request is in flight
    signal p_adr    : std_logic_vector(31 downto 0);
    signal p_data   : std_logic_vector(31 downto 0);
    signal p_blen   : integer range 0 to 3 := 0;   -- words - 1 of the run
    signal p_beat   : integer range 0 to 3 := 0;   -- the word being served
    signal p_fault  : boolean := false;       -- protocol violation seen
    signal misses   : integer := 0;
    -- the miss script: every 3rd word misses 5 cycles, every 7th 9 cycles
    function miss_len(a : std_logic_vector(31 downto 0)) return integer is
        variable w : integer;
    begin
        w := conv_integer(a(9 downto 0));
        if w mod 7 = 0 then return 9;
        elsif w mod 3 = 0 then return 5;
        else return 0; end if;
    end;
begin
    clock <= not clock after 5 ns when not done else '0';
    stall <= (d_stall or not i_ready) and not reset;
    counter : process (clock)
    begin
        if clock'event and clock = '1' then cycles <= cycles + 1; end if;
    end process;

    -- synthesis translate_off
    monitor : process (clock)
        variable ln : line;
        variable n  : integer := 0;
    begin
        if clock'event and clock = '1' then
            n := n + 1;
            if n >= 180 and n <= 230 then
                write(ln, n);
                write(ln, string'(" pc="));
                write(ln, conv_integer(pc_out(9 downto 0)));
                write(ln, string'(" ird="));
                write(ln, i_read);
                write(ln, string'(" irdy="));
                write(ln, i_ready);
                write(ln, string'(" wpc="));
                write(ln, write_pc);
                write(ln, string'(" stall="));
                write(ln, stall);
                write(ln, string'(" ar="));
                write(ln, a_read);
                write(ln, string'(" a="));
                write(ln, conv_integer(a_bus(9 downto 0)));
                write(ln, string'(" drdy="));
                write(ln, d_ready);
                write(ln, string'(" ibus="));
                write(ln, conv_integer(i_bus));
                write(ln, string'(" bl="));
                write(ln, conv_integer(a_blen));
                write(ln, string'(" vld="));
                write(ln, d_vld);
                write(ln, string'(" lst="));
                write(ln, d_last);
                writeline(output, ln);
            end if;
        end if;
    end process;
    -- synthesis translate_on

    watchdog : process
    begin
        wait for 200 us;
        if not done then
            assert false report "TB TIMEOUT: the stream wedged" severity failure;
        end if;
        wait;
    end process;

    dut : entity work.FetchUnit
        generic map (NOBYP => NOBYP)
        port map (
            pc_inp => pc_inp, pc_out => pc_out,
            write_pc => write_pc, write_f => write_f,
            dec_pc => dec_pc, inc_pc => inc_pc, reset_pc => reset_pc,
            cmd_end => cmd_end,
            i_bus => i_bus, i_read => i_read, i_error => i_error,
            i_ready => i_ready,
            i_bus2 => i_bus2, i_ok2 => i_ok2, i_err2 => i_err2,
            i_read2 => i_read2, i_fuse => i_fuse,
            i_ok2r => i_ok2r, i_bus3 => i_bus3, i_ok3 => i_ok3,
            i_err3 => i_err3, i_take => i_take,
            i_hint => i_hint, i_hdir => i_hdir, i_hras => i_hras,
            i_rpush => i_rpush,
            a_bus => a_bus, a_blen => a_blen, a_read => a_read,
            d_bus => d_bus, d_error => d_error, d_ready => d_ready,
            d_vld => d_vld, d_last => d_last,
            stall => stall, trap => trap, clock => clock, reset => reset);

    -- THE PORT MODEL. d_ready = '1' exactly when a request can be accepted
    -- at the next edge: the port is idle, or the run's final word is being
    -- served (back to back). d_vld strobes once per served word (data on
    -- d_bus that whole cycle), d_last marks the run's final word; a hit's
    -- first word shows the cycle after its request, a miss's after its
    -- scripted latency, later beats back to back.
    d_ready <= '1' when (not p_pend) or (p_busy = 0 and p_beat = p_blen) else '0';
    d_vld   <= '1' when p_pend and p_busy = 0 else '0';
    d_last  <= '1' when p_pend and p_busy = 0 and p_beat = p_blen else '0';
    d_bus   <= p_data;

    port_model : process (clock)
        variable w : integer;
        variable m : integer;
    begin
        if clock'event and clock = '1' then
            if reset = '1' then
                p_pend <= false; p_busy <= 0; p_beat <= 0; p_fault <= false;
            else
                -- land / serve: the first word after its latency, then one
                -- beat per cycle until p_blen
                if p_pend then
                    if p_busy > 0 then
                        p_busy <= p_busy - 1;
                        if p_busy = 1 then
                            w := conv_integer(p_adr(8 downto 0)) - FBASE;
                            p_data <= IMG(w);       -- lands: next cycle vld
                        end if;
                        if a_read = '1' and a_bus /= p_adr then
                            p_fault <= true;
                            assert false report "a_bus moved mid-miss" severity failure;
                        end if;
                    elsif p_beat < p_blen then
                        -- the run's next word, back to back (the row is open)
                        w := conv_integer(p_adr(8 downto 0)) - FBASE + p_beat + 1;
                        p_data <= IMG(w);
                        p_beat <= p_beat + 1;
                    else
                        p_pend <= false;            -- final word served this cycle
                    end if;
                end if;
                -- accept (stall-free, like the PREFETCH cache)
                if a_read = '1' and (not p_pend or (p_busy = 0 and p_beat = p_blen)) then
                    p_adr <= a_bus;
                    p_blen <= conv_integer(a_blen);
                    p_beat <= 0;
                    m := miss_len(a_bus);
                    if m = 0 then
                        w := conv_integer(a_bus(8 downto 0)) - FBASE;
                        p_data <= IMG(w);           -- hit: data next cycle
                        p_pend <= true; p_busy <= 0;
                    else
                        p_pend <= true; p_busy <= m;
                        misses <= misses + 1;
                    end if;
                elsif a_read = '1' and p_pend then
                    p_fault <= true;
                    assert false report "request while the port is busy" severity failure;
                end if;
            end if;
        end if;
    end process;

    -- THE CONSUMER: a Decode stand-in.
    driver : process
        variable exp  : integer;                    -- expected byte address
        variable ln   : line;
        variable got, want : integer;
        variable nred : integer := 0;
        variable t0, m0 : integer;           -- step-3 timing/miss snapshots

        -- consume one byte at the current pc, with optional D-stall noise
        procedure eat(noise : integer) is
        begin
            if noise > 0 then
                d_stall <= '1';
                for k in 1 to noise loop wait until clock = '1'; end loop;
                d_stall <= '0';
            end if;
            i_read <= '1';
            loop
                wait until clock = '0';             -- mid-cycle: settled
                if i_ready = '1' then
                    got := conv_integer(i_bus);     -- the byte being consumed
                    wait until clock = '1';         -- the consuming edge
                    exit;
                end if;
                wait until clock = '1';
            end loop;
            want := exp mod 251 + 1;
            if got /= want then
                write(ln, string'("byte at "));
                write(ln, exp);
                write(ln, string'(" got "));
                write(ln, got);
                write(ln, string'(" want "));
                write(ln, want);
                writeline(output, ln);
                assert false report "WRONG BYTE" severity failure;
            end if;
            assert i_error = '0' report "unexpected i_error" severity failure;
            i_read <= '0';
            exp := exp + 1;
        end eat;

        -- a FUSED consume (the imm8 fuse): eat TWO bytes in one cycle when
        -- the second lane serves the next byte, else fall back to two plain
        -- consumes -- exactly Decode's opportunism. Checks both bytes.
        procedure eat2(noise : integer) is
            variable got2, want2 : integer;
            variable fused : boolean;
        begin
            if noise > 0 then
                d_stall <= '1';
                for k in 1 to noise loop wait until clock = '1'; end loop;
                d_stall <= '0';
            end if;
            i_read <= '1';
            loop
                wait until clock = '0';
                if i_ready = '1' then
                    got := conv_integer(i_bus);
                    fused := i_ok2 = '1';
                    if fused then
                        assert i_err2 = '0' report "unexpected i_err2" severity failure;
                        got2 := conv_integer(i_bus2);
                        i_read2 <= '1'; i_fuse <= '1';
                    end if;
                    wait until clock = '1';
                    exit;
                end if;
                wait until clock = '1';
            end loop;
            i_read <= '0'; i_read2 <= '0'; i_fuse <= '0';
            want := exp mod 251 + 1;
            assert got = want report "WRONG BYTE (fused lane 1)" severity failure;
            assert i_error = '0' report "unexpected i_error" severity failure;
            exp := exp + 1;
            if fused then
                want2 := exp mod 251 + 1;
                assert got2 = want2 report "WRONG BYTE (fused lane 2)" severity failure;
                exp := exp + 1;
                nfused <= nfused + 1;
            else
                nplain <= nplain + 1;
                eat(0);                       -- the second byte, unfused
            end if;
        end eat2;

        -- redirect through rg_pc to byte address `t` (write_pc at E, the
        -- value on pc_inp at W, exactly DataStorage's wr_pc timing)
        procedure jump(t : integer) is
        begin
            write_pc <= '1';
            loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
            write_pc <= '0';
            pc_inp <= conv_std_logic_vector(t, 32);
            loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;  -- write_pc1: pc loads
            pc_inp <= (others => '0');
            exp := t;
        end jump;

        -- let the lookahead finish so the port sits idle (a hint then gets
        -- the port on its own edge, the deterministic commit timing)
        procedure settle(n : integer) is
        begin
            for k in 1 to n loop wait until clock = '1'; end loop;
        end settle;

        -- the short-jump dispatch (step 3): consume the opcode byte with the
        -- hint up -- the fetch computes pc + 2 +/- i_bus2 at the same edge
        procedure eat_hint(dir : std_logic) is
        begin
            i_hint <= '1'; i_hdir <= dir; cmd_end <= '1';
            eat(0);
            i_hint <= '0'; i_hdir <= '0'; cmd_end <= '0';
        end eat_hint;

        -- a taken short conditional, committed: hint at the dispatch, two
        -- relay cycles, then sample the side lane in the resolve cycle and
        -- commit (i_take + cmd_end, with inc_pc up exactly like the real
        -- 0x71B word -- its redirect must be suppressed). `a` = the opcode's
        -- address (= exp on entry); returns with the stream at the target+1.
        procedure take_jump(dir : std_logic; chk : boolean) is
            variable off, tgt : integer;
        begin
            off := (exp + 1) mod 251 + 1;
            if dir = '1' then tgt := exp + 2 - off; else tgt := exp + 2 + off; end if;
            eat_hint(dir);                       -- pc now at the offset byte
            wait until clock = '1';              -- the dispatch word's cycle
            wait until clock = '1';              -- the relay's cycle
            wait until clock = '0';              -- mid-resolve: lane 3 settled
            if chk then
                assert i_ok3 = '1'
                    report "take_jump: the side slot is not ready" severity failure;
                assert conv_integer(i_bus3) = (tgt mod 251 + 1)
                    report "take_jump: wrong side byte" severity failure;
                assert i_err3 = '0'
                    report "take_jump: unexpected i_err3" severity failure;
            end if;
            if i_ok3 = '1' then
                i_take <= '1'; cmd_end <= '1'; inc_pc <= '1';
                wait until clock'event and clock = '1';     -- the commit edge
                i_take <= '0'; cmd_end <= '0'; inc_pc <= '0';
                exp := tgt + 1;
                ncommit <= ncommit + 1;
            else
                -- not ready (a missing target): the real taken path -- the
                -- 0x71B word's inc/dec_pc redirect, which must ADOPT the
                -- side word's flight instead of re-requesting it
                if dir = '1' then dec_pc <= '1'; else inc_pc <= '1'; end if;
                loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
                inc_pc <= '0'; dec_pc <= '0';
                loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
                exp := tgt;
            end if;
        end take_jump;
    begin
        wait until clock = '1'; wait until clock = '1';
        reset <= '0';
        -- establish the stream: F = FBASE, then PC = 0
        write_f <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        write_f <= '0';
        pc_inp <= conv_std_logic_vector(FBASE, 32);
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;      -- write_f1: f loads
        jump(0);
        exp := 0;

        -- 1: a straight run through hits and misses, no noise
        for k in 1 to 40 loop eat(0); end loop;
        -- 2: with D-side stall noise (1..4 cycles before each byte)
        for k in 1 to 24 loop eat(k mod 5); end loop;
        -- 3: imm8 skids: consume two bytes back to back repeatedly
        for k in 1 to 16 loop eat(0); eat(0); end loop;
        -- 4: rg_pc redirects to varied alignments, some mid-miss
        jump(129); for k in 1 to 7 loop eat(0); end loop;
        jump(130); for k in 1 to 7 loop eat(1); end loop;
        jump(131); for k in 1 to 7 loop eat(0); end loop;
        jump(84);  for k in 1 to 3 loop eat(0); end loop;
        jump(85);  eat(0);
        jump(86);  eat(0);
        jump(87);  eat(0);                           -- lands on a word tail
        -- 5: redirect IMMEDIATELY after a byte (a fill is usually in flight)
        for k in 1 to 10 loop
            jump(40 + 13 * k); eat(0); eat(0);
        end loop;
        -- 6: the short jump: inc_pc on the current byte (the offset), then
        -- pc_jmp_ok redirects; offset = the byte's own value
        jump(200); eat(0); eat(0);                   -- exp now 202
        inc_pc <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        inc_pc <= '0';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;      -- pc_jmp_ok: pc loads
        -- target = (pc+1) + byte(pc) = 203 + (202 mod 251 + 1)
        exp := 203 + (202 mod 251 + 1);
        for k in 1 to 6 loop eat(0); end loop;
        -- and dec_pc
        inc_pc <= '0'; dec_pc <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        dec_pc <= '0';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        exp := (exp + 1) - (exp mod 251 + 1);
        for k in 1 to 6 loop eat(0); end loop;
        -- 7: reset_pc parks the stream, a jump revives it (CL/RTN shape)
        reset_pc <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        reset_pc <= '0';
        for k in 1 to 6 loop wait until clock = '1'; end loop;
        assert i_error = '1' report "reset_pc should drop the stream" severity failure;
        jump(16); for k in 1 to 9 loop eat(0); end loop;
        -- 8: trap recovery: pc_w = pc of 2 cmd_ends ago
        cmd_end <= '1'; eat(0); cmd_end <= '0';      -- pc_r := pc here
        eat(0); eat(0);                              -- step pc_e, pc_w
        trap <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        trap <= '0';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        assert i_error = '1' report "trap should drop the stream" severity failure;
        jump(64); for k in 1 to 9 loop eat(0); end loop;
        -- 9: a long starve then a burst (the fill must have parked cleanly)
        d_stall <= '1';
        for k in 1 to 30 loop wait until clock = '1'; end loop;
        d_stall <= '0';
        for k in 1 to 20 loop eat(0); end loop;

        -- 10: FUSED double consumes at every alignment (the imm8 fuse):
        -- jumps set pc(1:0) = 00/01/10/11, then pairs stream through word
        -- boundaries; ok2 = 0 falls back and must stay byte-exact
        jump(96);  for k in 1 to 8 loop eat2(0); end loop;
        jump(129); for k in 1 to 8 loop eat2(0); end loop;
        jump(166); for k in 1 to 8 loop eat2(0); end loop;
        jump(203); for k in 1 to 8 loop eat2(0); end loop;
        -- 11: fused with D-stall noise (the buffer fills ahead meanwhile)
        for k in 1 to 12 loop eat2(k mod 5); end loop;
        -- 12: fused straight after a redirect: the first pair usually rides
        -- the landing bypass (same word) or falls back (cross word)
        for k in 1 to 10 loop
            jump(40 + 13 * k); eat2(0); eat2(0);
        end loop;
        -- 13: the fused trap shadow: a fused consume with cmd_end records
        -- pc_r = pc + 1 (the dispatched opcode, not the literal); after two
        -- more unstalled cycles pc_w has it, and a trap restores it to pc
        jump(120); eat(0);                           -- exp = 121
        cmd_end <= '1'; eat2(0); cmd_end <= '0';     -- fused end: pc_r := 122
        assert exp = 123 report "test 13 needs the fused path" severity failure;
        eat(0); eat(0);                              -- pc_e, pc_w step
        trap <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        trap <= '0';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        assert conv_integer(pc_out) = 122
            report "fused cmd_end: pc_w should hold the dispatched opcode"
            severity failure;
        jump(64); for k in 1 to 5 loop eat(0); end loop;

        -- 14: the taken commit (step 3) at all four target alignments:
        -- A=96 -> tgt 196 (00), A=97 -> 198 (10), A=250 -> 253 (01),
        -- A=251 -> 255 (11, the committed byte is its word's last), and one
        -- backward (A=200 -> tgt 0). Targets all hit; the commit must fire.
        jump(96);  settle(44); take_jump('0', true);
        for k in 1 to 5 loop eat(0); end loop;
        jump(97);  settle(44); take_jump('0', true);
        for k in 1 to 5 loop eat(0); end loop;
        jump(250); settle(44); take_jump('0', true);
        for k in 1 to 5 loop eat(0); end loop;
        jump(251); settle(44); take_jump('0', true);   -- the "11" edge
        for k in 1 to 5 loop eat(0); end loop;
        jump(200); settle(44); take_jump('1', true);   -- backward to 0
        for k in 1 to 5 loop eat(0); end loop;
        -- 15: the committed trap shadow: pc_r records the TARGET opcode
        jump(96);  settle(44); take_jump('0', true);   -- pc_r := 196
        eat(0); eat(0);                                -- pc_e, pc_w step
        trap <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        trap <= '0';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        assert conv_integer(pc_out) = 196
            report "committed cmd_end: pc_w should hold the target opcode"
            severity failure;
        -- 16: a MISSING target (A=24 -> tgt 52, port word 77 = a 9-cycle
        -- miss): the resolve finds the side still in flight, the real taken
        -- path runs, and the redirect ADOPTS the flight. Proof is twofold:
        -- the first target byte arrives inside the ORIGINAL miss's remainder
        -- (a dropped flight + refetch would double it), and the target word
        -- misses once (the second miss below is the lookahead reaching the
        -- scripted port word 81, not a refetch of 77)
        jump(24); settle(44);
        m0 := misses; t0 := cycles;
        take_jump('0', false);                         -- falls to the adopt
        eat(0);                                        -- the target's byte
        assert cycles - t0 <= 21
            report "missing target: the adopt should finish the one miss"
            severity failure;
        for k in 1 to 4 loop eat(0); end loop;
        assert misses - m0 <= 2
            report "missing target: the flight was dropped and refetched"
            severity failure;
        -- 17: a wasted hint (predicted taken, went not-taken): the stream
        -- must stay byte-exact past the untouched side slot, and a LATER
        -- unrelated redirect must not adopt the stale word
        jump(96); settle(44);
        eat_hint('0');                                 -- hint, never taken
        for k in 1 to 6 loop eat(0); end loop;         -- sequential past it
        jump(300); for k in 1 to 5 loop eat(0); end loop;
        -- 18: the RAS: push the return point (a missing word, byte 142 ->
        -- port word 99 = 5 cycles), call away, hint at the RTN dispatch,
        -- then the write_pc redirect: it never adopts (the prize is the
        -- CACHE prefill, which this memoryless port model cannot show), so
        -- the bound only excludes a pathological third fetch
        jump(140); eat(0); eat(0);                     -- "the call": pc = 142
        i_rpush <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        i_rpush <= '0';
        jump(32); for k in 1 to 4 loop eat(0); end loop; settle(44);
        m0 := misses;
        i_hras <= '1'; cmd_end <= '1'; eat(0);         -- the RTN dispatch
        i_hras <= '0'; cmd_end <= '0';
        for k in 1 to 4 loop wait until clock = '1'; end loop;  -- RTN's words
        t0 := cycles;
        jump(142);                                     -- the write_pc redirect
        eat(0);
        assert cycles - t0 <= 15
            report "RAS hint: the return byte took a third fetch's worth"
            severity failure;
        for k in 1 to 4 loop eat(0); end loop;
        assert misses - m0 <= 2
            report "RAS hint: the return word was fetched three times"
            severity failure;
        -- 19: a WRONG RAS top (deeper pushes, the return elsewhere): the
        -- redirect mismatches, the side word dies, the stream is exact
        jump(140); eat(0);
        i_rpush <= '1';
        loop wait until clock'event and clock = '1'; exit when stall = '0'; end loop;
        i_rpush <= '0';
        jump(32); eat(0); settle(44);
        i_hras <= '1'; cmd_end <= '1'; eat(0);
        i_hras <= '0'; cmd_end <= '0';
        for k in 1 to 3 loop wait until clock = '1'; end loop;
        jump(400); for k in 1 to 5 loop eat(0); end loop;
        -- and an empty-RAS RTN: no hint, nothing breaks
        i_hras <= '1'; cmd_end <= '1'; eat(0);
        i_hras <= '0'; cmd_end <= '0';
        jump(404); for k in 1 to 3 loop eat(0); end loop;
        -- 20: the NT commit's fetch half: i_read2 + i_fuse with inc_pc up
        -- (the squashed 0x71B) -- both bytes consumed, NO redirect after
        jump(180); eat(0);                             -- pc = 181
        settle(6);
        wait until clock = '0';
        assert i_ok2r = '1' report "test 20 needs the registered lane" severity failure;
        inc_pc <= '1'; i_read2 <= '1'; i_fuse <= '1'; cmd_end <= '1';
        wait until clock'event and clock = '1';
        inc_pc <= '0'; i_read2 <= '0'; i_fuse <= '0'; cmd_end <= '0';
        exp := exp + 2;
        for k in 1 to 6 loop eat(0); end loop;         -- sequential: no pc_jmp

        write(ln, string'("FETCH-CHECKS PASS, misses "));
        write(ln, misses);
        write(ln, string'(", fused "));
        write(ln, nfused);
        write(ln, string'("+"));
        write(ln, nplain);
        write(ln, string'(", commits "));
        write(ln, ncommit);
        writeline(output, ln);
        done <= true;
        wait;
    end process;

end tb;
