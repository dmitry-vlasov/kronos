-- THE PREFETCHING BYTE FETCHER -- Tang Nano 20K only, direction 8 phase 2
-- step 1 (doc/PIPELINE.md 4.1). Build with build.sh FETCH=1 (generic PREFETCH);
-- FETCH=0 keeps 5.0/cpu's InstructionFetch, which this entity replaces.
--
-- What it is: the same byte server Decode has always talked to (i_bus/i_read,
-- the magic-address channels dec_pc/inc_pc/reset_pc, the pc_r/pc_e/pc_w trap
-- shadows -- the consume side below is InstructionFetch's logic verbatim),
-- with a 4-word prefetch FIFO behind it and its OWN readiness. The cache's
-- port-1 state no longer stalls the core: DataStorage's ready takes i_ready =
-- "a byte is wanted and the buffer does not have it" instead of d1_ready, so
-- the core RUNS while the fetch side refills, and a refill hides behind the
-- ~2.3 execute cycles every instruction costs anyway. Phase 0 measured the
-- prize: 86 % of DOOM's stall time (~19 % of the frame) is the I side.
-- A byte is wanted on i_read (dispatch and imm8 operands) and ALSO on
-- dec_pc/inc_pc: the short jumps read the offset byte WITHOUT i_read.
--
-- The port-1 protocol (the PREFETCH=1 cache of mk_datacache_split.py: a1_stb
-- and the a1_bus1 latch are stall-free there, and the data side defers to a
-- fetch refill before taking the bus):
--   * a_read is a ONE-CYCLE pulse, raised only in a cycle with d_ready = '1'
--     -- d_ready high proves the port is in IDLE or serving a hit, and both
--     accept a request at the next edge, so presentation = acceptance;
--   * the word is on d_bus in the FIRST d_ready cycle after the pulse (a hit:
--     the very next cycle, from the array; a miss: when the refill lands,
--     from the port's latch), with d_error latched the same way;
--   * one request outstanding; the address holds in fill_a until it lands
--     (the pulse discipline means a1_bus1 is latched once and never moves
--     mid-refill); a redirect mid-flight sets fl_skip and the landing word
--     is dropped on the floor.
-- The fill side is NOT gated by stall -- that is the whole point -- and the
-- consume side is, exactly as before.
--
-- Accepted relaxation (PIPELINE.md 4.1): the buffer can hold up to 4 words
-- (plus one in flight) that a concurrent store just changed. Code that stores
-- into the straight-line instructions it is about to execute with no jump in
-- between would read stale bytes; no loader does that, and any redirect
-- flushes the buffer. The cache's snoop machinery itself is untouched.
--
-- THE SECOND LANE (step 2, the imm8 fuse): i_bus2 serves the byte AFTER pc
-- (i_ok2 = it is here, i_err2 = its error), so Decode can consume a literal
-- AND dispatch on the next opcode in one cycle. i_read2 high on an unstalled
-- edge consumes BOTH bytes (pc += 2); i_fuse marks that cycle's cmd_end as a
-- fused one, so the trap shadow pc_r records pc+1 (the dispatched opcode),
-- not pc (the literal). The fuse is OPPORTUNISTIC: Decode fuses only when
-- i_ok2 says the byte is already in the buffer -- i_ready does NOT wait for
-- it, so no new stall can appear, and the cross-word case asks for cnt >= 2
-- (no bypass across a word boundary).

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity FetchUnit is
    port (
	pc_inp	: in  std_logic_vector(31 downto 0);
	pc_out	: out std_logic_vector(23 downto 0);
	write_pc: in  std_logic;
	write_f	: in  std_logic;
	dec_pc	: in  std_logic;
	inc_pc	: in  std_logic;
	reset_pc: in  std_logic;
        cmd_end : in  std_logic;
	i_bus	: out std_logic_vector(7 downto 0);
	i_read	: in  std_logic;
	i_error : out std_logic;
        i_ready : out std_logic;
        -- the second lane (the imm8 fuse, step 2)
        i_bus2  : out std_logic_vector(7 downto 0);
        i_ok2   : out std_logic;
        i_err2  : out std_logic;
        i_read2 : in  std_logic := '0';
        i_fuse  : in  std_logic := '0';
	a_bus	: out std_logic_vector(31 downto 0);
	a_read	: out std_logic;
	d_bus	: in  std_logic_vector(31 downto 0);
	d_error	: in  std_logic;
        d_ready : in  std_logic;
        stall   : in  std_logic;
        trap    : in  std_logic;
	clock	: in  std_logic;
	reset	: in  std_logic);
end FetchUnit;

architecture Behaviour of FetchUnit is
    -- the consume side (InstructionFetch's registers, stall-gated)
    signal f        : std_logic_vector(31 downto 0) := (others => '0');
    signal pc       : std_logic_vector(23 downto 0) := (others => '0');
    signal pc_r     : std_logic_vector(23 downto 0);
    signal pc_e     : std_logic_vector(23 downto 0);
    signal pc_w     : std_logic_vector(23 downto 0);
    signal pc_new   : std_logic_vector(23 downto 0);
    signal pc_jmp   : std_logic_vector(23 downto 0);
    signal pc_jmp_ok: std_logic := '0';
    signal write_pc1: std_logic := '0';
    signal write_f1 : std_logic := '0';
    signal stream_ok: std_logic := '0';          -- InstructionFetch's pc_ok
    -- the buffer: a 4-word FIFO, slot 0 = the word pc points into. Four
    -- words of lookahead, not two: a sequential miss ~2.5 words ahead has
    -- its whole refill covered by the consumption of the words before it
    -- (2 slots left refills starting too late to hide anything -- measured
    -- on silicon 2026-12-01, DOOM 19.30 vs 19.68 fps)
    type buf_t is array (0 to 3) of std_logic_vector(31 downto 0);
    signal sdat     : buf_t;
    signal serr     : std_logic_vector(3 downto 0) := (others => '0');
    signal cnt      : integer range 0 to 4 := 0;
    signal s0_ok    : std_logic;
    -- the fill engine (free-running)
    signal fill_a   : std_logic_vector(31 downto 0);   -- f + word index: the next request
    signal fl_req   : std_logic := '0';          -- the one-cycle request pulse
    signal fl_wait  : std_logic := '0';          -- in flight
    signal fl_skip  : std_logic := '0';          -- ...and stale: drop it when it lands
    signal i_bus0   : std_logic_vector(7 downto 0);
    signal need     : std_logic;
    signal bypass   : std_logic;                 -- serving d_bus as it lands
    signal cur_dat  : std_logic_vector(31 downto 0);
    signal golive_c : std_logic;                 -- redirect-cycle request
begin

    pc_out <= pc;

    -- the landing bypass: when slot 0 is empty, the word in flight IS pc's
    -- word (the fill aims at the first unfilled word of the stream), so the
    -- cycle it lands the byte is served straight off d_bus -- a redirect
    -- then costs what it did in lockstep, the delay slots absorb the rest
    s0_ok   <= '1' when cnt /= 0 else '0';
    bypass  <= '1' when fl_wait = '1' and d_ready = '1' and fl_skip = '0'
                        and s0_ok = '0' and stream_ok = '1' else '0';
    cur_dat <= sdat(0) when s0_ok = '1' else d_bus;

    with pc(1 downto 0) select i_bus0 <=
        cur_dat( 7 downto  0) when "00",
        cur_dat(15 downto  8) when "01",
        cur_dat(23 downto 16) when "10",
        cur_dat(31 downto 24) when others;
    i_bus <= i_bus0;

    -- the second lane: the byte after pc. Same word for pc(1:0) /= "11"
    -- (same source as i_bus, slot 0 or the bypassed landing word); the next
    -- word's byte 0 across the boundary -- then only from slot 1, no bypass.
    with pc(1 downto 0) select i_bus2 <=
        cur_dat(15 downto  8)  when "00",
        cur_dat(23 downto 16)  when "01",
        cur_dat(31 downto 24)  when "10",
        sdat(1)( 7 downto  0)  when others;
    i_ok2 <= '1' when stream_ok = '1' and
                      ((pc(1 downto 0) /= "11" and (s0_ok = '1' or bypass = '1'))
                       or (pc(1 downto 0) = "11" and cnt >= 2)) else '0';
    i_err2 <= ((s0_ok and serr(0)) or (bypass and d_error))
                  when pc(1 downto 0) /= "11" else serr(1);

    need    <= i_read or dec_pc or inc_pc;
    i_ready <= (s0_ok or bypass) when need = '1' else '1';
    i_error <= not stream_ok or (s0_ok and serr(0)) or (bypass and d_error);

    pc_new <=
        pc_inp(23 downto 0) when write_pc1 = '1' else
        pc_jmp when pc_jmp_ok = '1' else
        pc + 2 when i_read2 = '1' else
        pc + 1;

    -- a live redirect with the port free presents its request IN the redirect
    -- cycle, combinationally, exactly as lockstep's a_read did -- the f+pc_new
    -- adder is lockstep's own fetch path (every lockstep build carried it) and
    -- the target byte then lands with lockstep's latency, served by the bypass.
    -- The registered fl_req raise cost one stall cycle on EVERY taken jump,
    -- call and return: measured on silicon 2026-12-01, dry -5 %.
    golive_c <= '1' when reset = '0' and stall = '0' and trap = '0'
                     and (write_pc1 = '1' or pc_jmp_ok = '1')
                     and fl_req = '0' and d_ready = '1' else '0';
    a_bus  <= fill_a when golive_c = '0' else f + pc_new(23 downto 2);
    a_read <= fl_req or golive_c;

    process (clock)
        variable redirect : boolean;
        variable shift    : boolean;
        variable land     : boolean;
    begin
        if clock'event and clock = '1' then
            land     := fl_wait = '1' and d_ready = '1';   -- NOT stall-gated
            redirect := reset = '1';
            shift    := false;
            if stall = '0' then
                redirect := reset = '1' or trap = '1' or write_pc1 = '1'
                            or pc_jmp_ok = '1';
                -- a word shifts out when its last byte is consumed: byte 3 by
                -- a plain read, bytes 2+3 or 3+next.0 by a fused double read
                -- (i_read2 is only raised when i_ok2 proved both bytes served)
                shift := not redirect and
                         ((i_read2 = '1' and pc(1) = '1')
                          or (i_read2 = '0' and i_read = '1'
                              and (s0_ok = '1' or bypass = '1')
                              and pc(1 downto 0) = "11"));
                -- the byte server, InstructionFetch's rules verbatim
                write_pc1 <= write_pc;
                write_f1  <= write_f;
                if cmd_end = '1' then
                    -- a fused cmd_end dispatched the byte AFTER the literal:
                    -- the trap shadow records that opcode, not the literal
                    if i_fuse = '1' then
                        pc_r <= pc + 1;
                    else
                        pc_r <= pc;
                    end if;
                end if;
                pc_e <= pc_r;
                pc_w <= pc_e;
                if reset = '1' or write_f = '1' or write_pc = '1'
                   or reset_pc = '1' or trap = '1' then
                    stream_ok <= '0';
                elsif write_pc1 = '1' then
                    stream_ok <= '1';
                end if;
                if write_f1 = '1' and trap = '0' then
                    f <= pc_inp;
                end if;
                if trap = '1' then
                    pc <= pc_w;
                elsif write_pc1 = '1' or pc_jmp_ok = '1' or i_read = '1' then
                    pc <= pc_new;
                end if;
                if dec_pc = '1' then
                    pc_jmp <= pc_new - i_bus0;
                elsif inc_pc = '1' then
                    pc_jmp <= pc_new + i_bus0;
                end if;
                pc_jmp_ok <= dec_pc or inc_pc;
                -- re-aim the fill at a redirect (after a trap the stream is
                -- off anyway until the handler writes rg_pc)
                if write_pc1 = '1' then
                    fill_a <= f + pc_inp(23 downto 2);
                elsif pc_jmp_ok = '1' then
                    fill_a <= f + pc_jmp(23 downto 2);
                end if;
            end if;

            -- the buffer: a redirect flushes it; consuming a word's last byte
            -- shifts it out; a landed fill joins at the tail (both can happen
            -- in the same cycle -- the later assignment wins)
            if redirect then
                cnt <= 0;
            elsif shift then
                for i in 0 to 2 loop
                    sdat(i) <= sdat(i + 1);
                    serr(i) <= serr(i + 1);
                end loop;
                if land and fl_skip = '0' then
                    if cnt = 0 then
                        null;      -- the bypassed word's last byte: it dies consumed
                    else
                        sdat(cnt - 1) <= d_bus; serr(cnt - 1) <= d_error;
                    end if;
                elsif cnt /= 0 then
                    cnt <= cnt - 1;
                end if;
            elsif land and fl_skip = '0' then
                sdat(cnt) <= d_bus; serr(cnt) <= d_error;
                cnt <= cnt + 1;
            end if;

            -- the fill engine
            if reset = '1' then
                fl_req <= '0'; fl_wait <= '0'; fl_skip <= '0';
            else
                if land then
                    fl_wait <= '0';
                    if fl_skip = '1' then
                        fl_skip <= '0';
                    elsif not redirect then
                        fill_a <= fill_a + 1;
                    end if;
                elsif redirect and fl_req = '1' then
                    -- presented this very cycle, so it was also accepted:
                    -- let it drain and drop the word
                    fl_wait <= '1';
                    fl_skip <= '1';
                elsif redirect and fl_wait = '1' then
                    fl_skip <= '1';
                elsif fl_req = '1' then
                    fl_wait <= '1';                -- presented = accepted
                end if;
                if golive_c = '1' then
                    -- presented combinationally in the redirect cycle (see
                    -- a_read above): accepted at this edge, now in flight
                    fl_wait <= '1';
                end if;
                if land and not redirect and stream_ok = '1'
                      and (cnt < 3 or shift) then
                    -- back to back: the next word's request leaves on the
                    -- capture's heel (the port goes idle this edge), one
                    -- word every 2 cycles while the buffer wants more
                    fl_req <= '1';
                elsif redirect or land or fl_req = '1' then
                    fl_req <= '0';
                elsif fl_wait = '0' and d_ready = '1' and stream_ok = '1'
                      and cnt < 4 then
                    -- d_ready high = the port is free to accept at this edge
                    fl_req <= '1';
                end if;
            end if;
        end if;
    end process;

end Behaviour;
