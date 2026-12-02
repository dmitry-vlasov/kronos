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
    signal a_bus    : std_logic_vector(31 downto 0);
    signal a_read   : std_logic;
    signal d_bus    : std_logic_vector(31 downto 0);
    signal d_error  : std_logic := '0';
    signal d_ready  : std_logic;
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
        port map (
            pc_inp => pc_inp, pc_out => pc_out,
            write_pc => write_pc, write_f => write_f,
            dec_pc => dec_pc, inc_pc => inc_pc, reset_pc => reset_pc,
            cmd_end => cmd_end,
            i_bus => i_bus, i_read => i_read, i_error => i_error,
            i_ready => i_ready,
            i_bus2 => i_bus2, i_ok2 => i_ok2, i_err2 => i_err2,
            i_read2 => i_read2, i_fuse => i_fuse,
            a_bus => a_bus, a_read => a_read,
            d_bus => d_bus, d_error => d_error, d_ready => d_ready,
            stall => stall, trap => trap, clock => clock, reset => reset);

    -- THE PORT MODEL. d_ready = '1' exactly when no transaction is running
    -- (IDLE) or a hit is being served; the data of address A is on d_bus in
    -- the first d_ready cycle after A's request cycle.
    d_ready <= '0' when p_pend and p_busy > 0 else '1';
    d_bus   <= p_data;

    port_model : process (clock)
        variable w : integer;
        variable m : integer;
    begin
        if clock'event and clock = '1' then
            if reset = '1' then
                p_pend <= false; p_busy <= 0; p_fault <= false;
            else
                -- land / serve
                if p_pend then
                    if p_busy > 0 then
                        p_busy <= p_busy - 1;
                        if p_busy = 1 then
                            w := conv_integer(p_adr(8 downto 0)) - FBASE;
                            p_data <= IMG(w);       -- lands: next cycle ready
                        end if;
                        -- the address must hold while a miss runs: the real
                        -- cache latches it, but a moving a_bus with a_read
                        -- up would re-latch and corrupt the refill
                        if a_read = '1' and a_bus /= p_adr then
                            p_fault <= true;
                            assert false report "a_bus moved mid-miss" severity failure;
                        end if;
                    else
                        p_pend <= false;            -- served this cycle
                    end if;
                end if;
                -- accept (stall-free, like the PREFETCH cache)
                if a_read = '1' and (not p_pend or p_busy = 0) then
                    p_adr <= a_bus;
                    m := miss_len(a_bus);
                    if m = 0 then
                        w := conv_integer(a_bus(8 downto 0)) - FBASE;
                        p_data <= IMG(w);           -- hit: data next cycle
                        p_pend <= true; p_busy <= 0;
                    else
                        p_pend <= true; p_busy <= m;
                        misses <= misses + 1;
                    end if;
                elsif a_read = '1' and p_pend and p_busy > 0 then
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

        write(ln, string'("FETCH-CHECKS PASS, misses "));
        write(ln, misses);
        write(ln, string'(", fused "));
        write(ln, nfused);
        write(ln, string'("+"));
        write(ln, nplain);
        writeline(output, ln);
        done <= true;
        wait;
    end process;

end tb;
