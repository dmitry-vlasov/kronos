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
-- prize as 86 % of DOOM's stall time (~19 % of the frame) on the I side --
-- corrected by the stall split (PIPELINE.md 6): that counter was D waits +
-- fetch; the real split is 15.6 % D-cache waits, 2.3 % fetch waits.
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
--
-- THE SIDE SLOT (step 3, the branch commits -- Decode's TAKE=1):
--   * a short jump's dispatch cycle hints its target (i_hint/i_hdir: the
--     offset is on i_bus2, REGISTERED slots only): htgt := pc + 2 +/- offset,
--     and one word -- f + htgt's word -- is prefetched into the side slot
--     through the same port, one request outstanding in total, the side
--     request taking priority over stream lookahead but never over a word
--     the consume side is actually waiting for (it only runs when the port
--     sits idle). RTN's dispatch hints the return-address stack's top the
--     same way (i_hras; pushes come from cl_m via i_rpush, 4 entries).
--   * i_bus3/i_ok3/i_err3 serve the side slot's target byte to Decode;
--     i_take commits a taken branch: pc := htgt + 1, the side word becomes
--     slot 0, the fill re-aims behind it, and the trap shadow records htgt.
--     The executing jump word's inc/dec_pc is dropped on i_take/i_fuse.
--   * a pc_jmp_ok redirect (an uncommitted short jump) ADOPTS the side slot
--     when its target is the hinted one: jmp_hit is REGISTERED at the
--     inc/dec_pc edge (pc + 1 +/- offset against htgt, buffer registers
--     only -- a live compare against pc_new chained the whole tag-hit/
--     bypass path into the port's address pins: Fmax 51.5 -> 44.0, the
--     step-3 timing lesson), so the adopt and the golive suppression read
--     plain registers. Landed: the word preloads slot 0; still in flight:
--     the flight becomes the stream's own fill.
--   * a write_pc1 redirect (RTN and the long/µcode jumps) never adopts:
--     the side fetch went THROUGH the I-cache, so a prefetched line stays
--     filled and the redirect's own request simply hits it -- the miss
--     latency was paid early, which is the whole RAS prize. The side word
--     itself is discarded (its compare would chain z_bus into the port).
--   * wrong hints are harmless by construction: the side word is served or
--     adopted only on an exact match, the slot dies at any foreign dispatch
--     (cmd_end), redirect, trap or write_f, and arming (i_ok3) dies with it.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity FetchUnit is
    generic (
        -- NOBYP = 1 (build.sh NOBYP=1, direction 8, 2026-12-04): i_ready
        -- without the landing bypass -- the I-tag compare (d_vld) no longer
        -- reaches the core's stall; a landing word is consumed from slot 0
        -- one cycle later. The byte is still served off d_bus in that cycle
        -- (cur_dat), only i_ready waits. 0 = the shipped behaviour.
        NOBYP : integer := 0);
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
        -- the side slot (step 3, the branch commits)
        i_ok2r  : out std_logic;         -- i_ok2 from registered slots only
        i_bus3  : out std_logic_vector(7 downto 0);
        i_ok3   : out std_logic;         -- side landed, clean, still armed
        i_err3  : out std_logic;
        i_take  : in  std_logic := '0';  -- commit: switch the stream to it
        i_hint  : in  std_logic := '0';  -- a short jump dispatches: hint it
        i_hdir  : in  std_logic := '0';  -- '1' = backward
        i_hras  : in  std_logic := '0';  -- RTN dispatches: hint the RAS top
        i_rpush : in  std_logic := '0';  -- cl_m executes: push pc
	a_bus	: out std_logic_vector(31 downto 0);
        a_blen  : out std_logic_vector(1 downto 0);   -- burst ask: words - 1
	a_read	: out std_logic;
	d_bus	: in  std_logic_vector(31 downto 0);
	d_error	: in  std_logic;
        d_ready : in  std_logic;
        -- the per-word delivery strobes (2026-12-02, the SDRAM refill path):
        -- d_vld marks each cycle d_bus carries a word of the current
        -- request, d_last its final word -- a stream request now asks for
        -- up to 4 sequential words in ONE transaction (one SDRAM row
        -- opening instead of four), and the slots fill one per cycle
        d_vld   : in  std_logic := '0';
        d_last  : in  std_logic := '0';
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
    signal golive_s : std_logic;                 -- ...its address select (no stall)
    signal blen_r   : std_logic_vector(1 downto 0) := "00";  -- the next ask
    -- the side slot (step 3)
    signal htgt     : std_logic_vector(23 downto 0);  -- the hinted target pc
    signal sa_adr   : std_logic_vector(31 downto 0);  -- its word on the port
    signal hpend    : std_logic := '0';          -- hint waiting for the port
    signal sa_req   : std_logic := '0';          -- the side request pulse
    signal sa_fly   : std_logic := '0';          -- side word in flight
    signal sa_skip  : std_logic := '0';          -- ...and stale: drop it
    signal sdat3    : std_logic_vector(31 downto 0); -- the landed side word
    signal serr3    : std_logic := '0';
    signal sval     : std_logic := '0';          -- it landed clean and live
    signal sarm     : std_logic := '0';          -- commit-eligible (this jump's)
    signal ok2r_i   : std_logic;
    signal i_bus2_i : std_logic_vector(7 downto 0);
    signal jmp_hit  : std_logic := '0';          -- pc_jmp = htgt (registered)
    signal pc_red   : std_logic_vector(23 downto 0);
    -- the return-address stack: 4 entries, circular, pc offsets (entries
    -- survive f changes uselessly but safely -- the adopt compare is
    -- pc-against-pc under an unchanged f). Explicit case access below:
    -- GowinSynthesis extracts variable-indexed arrays as read-first RAM,
    -- which the DPB cannot implement (see Decode.vhdl's `stack` note).
    type ras_t is array (0 to 3) of std_logic_vector(23 downto 0);
    signal ras      : ras_t;
    signal ras_top  : std_logic_vector(1 downto 0) := "00";
    signal ras_cnt  : integer range 0 to 4 := 0;
begin

    pc_out <= pc;

    -- the landing bypass: when slot 0 is empty, the word in flight IS pc's
    -- word (the fill aims at the first unfilled word of the stream), so the
    -- cycle it lands the byte is served straight off d_bus -- a redirect
    -- then costs what it did in lockstep, the delay slots absorb the rest
    s0_ok   <= '1' when cnt /= 0 else '0';
    bypass  <= '1' when fl_wait = '1' and d_vld = '1' and fl_skip = '0'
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
    -- (an internal mirror: the hint capture reads it for the offset)
    with pc(1 downto 0) select i_bus2_i <=
        cur_dat(15 downto  8)  when "00",
        cur_dat(23 downto 16)  when "01",
        cur_dat(31 downto 24)  when "10",
        sdat(1)( 7 downto  0)  when others;
    i_bus2 <= i_bus2_i;
    -- REGISTERED SLOTS ONLY since step 4 (the reserve step 2 wrote down):
    -- the bypass term chained the I-tag read into fuse_go and the dispatch
    -- µaddress, and the two-way tags made that the critical cone. Cost: a
    -- fuse right after a redirect waits one cycle for the landing to enter
    -- a slot -- the old skid, rare.
    i_ok2 <= '1' when stream_ok = '1' and
                      ((pc(1 downto 0) /= "11" and s0_ok = '1')
                       or (pc(1 downto 0) = "11" and cnt >= 2)) else '0';
    i_err2 <= (s0_ok and serr(0))
                  when pc(1 downto 0) /= "11" else serr(1);

    -- step 3: the registered-only second lane (no landing bypass), so the
    -- NT commit's flag term never chains behind the cache's hit/bypass path
    ok2r_i <= '1' when stream_ok = '1' and
                       ((pc(1 downto 0) /= "11" and s0_ok = '1')
                        or (pc(1 downto 0) = "11" and cnt >= 2)) else '0';
    i_ok2r <= ok2r_i;
    -- the side slot's lane: the hinted target's byte, all registered
    with htgt(1 downto 0) select i_bus3 <=
        sdat3( 7 downto  0)  when "00",
        sdat3(15 downto  8)  when "01",
        sdat3(23 downto 16)  when "10",
        sdat3(31 downto 24)  when others;
    i_ok3  <= sval and sarm;
    i_err3 <= serr3;

    need    <= i_read or dec_pc or inc_pc;
    i_ready <= (s0_ok or bypass) when need = '1' and NOBYP = 0 else
               s0_ok when need = '1' else '1';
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
    -- (step 3 adds: no live request while the side slot owns the port, and
    -- none at all when the redirect ADOPTS the side word -- the target is
    -- already here or already in flight)
    -- PHASE 4 (2026-12-03): the ADDRESS select carries no stall term. The
    -- D-cache's hit decision drives stall, and through golive_c it reached
    -- the port-1 index mux and the I-tag/I-data RAM address pins (the
    -- worst-path family of the burst build). When golive_s holds, fl_req
    -- and sa_req are 0, so a stalled cycle presents no request and the
    -- cache's index read at a1_bus is discarded; only the request pulse
    -- needs stall.
    golive_s <= '1' when reset = '0' and trap = '0'
                     and (write_pc1 = '1' or pc_jmp_ok = '1')
                     and fl_req = '0' and d_ready = '1'
                     and sa_req = '0' and sa_fly = '0'
                     and not (pc_jmp_ok = '1' and jmp_hit = '1' and sval = '1')
                     else '0';
    golive_c <= golive_s and not stall;
    -- the port arm uses a redirect-only copy of pc_new: in a golive cycle
    -- (write_pc1/pc_jmp_ok) the full pc_new equals it, and the full mux's
    -- i_read2 term would drag the whole fuse/tag path onto the address pins
    pc_red <= pc_inp(23 downto 0) when write_pc1 = '1' else pc_jmp;
    a_bus  <= sa_adr when sa_req = '1' else
              fill_a when golive_s = '0' else f + pc_red(23 downto 2);
    a_read <= fl_req or sa_req or golive_c;
    -- the ask: a redirect restarts with an empty buffer (4 words), the side
    -- slot takes one, a registered raise asks for what the buffer can hold
    a_blen <= "00" when sa_req = '1' else
              "11" when golive_s = '1' else blen_r;

    process (clock)
        variable redirect : boolean;
        variable shift    : boolean;
        variable land     : boolean;
        variable sland    : boolean;   -- the side word lands this edge
        variable hcap     : boolean;   -- a jump hint captures this edge
        variable rcap     : boolean;   -- a RAS hint captures this edge
        variable kills    : boolean;   -- the side slot goes stale this edge
        variable adopt    : boolean;   -- this redirect restarts ON the side word
        -- PHASE 4: the stall-free "running" versions, and the slots' two
        -- outcomes (stall picks between them last -- see the buffer)
        variable redir_run, adopt_run, shift_run : boolean;
        variable nsdat, ssdat : buf_t;
        variable nserr, sserr : std_logic_vector(3 downto 0);
        variable ncnt, scnt   : integer range 0 to 4;
        variable t24      : std_logic_vector(23 downto 0);
    begin
        if clock'event and clock = '1' then
            land     := fl_wait = '1' and d_vld = '1';     -- NOT stall-gated
            sland    := sa_fly = '1' and d_vld = '1';      -- (single-word ask:
                                                           -- d_last rides along)
            redir_run := reset = '1' or trap = '1' or write_pc1 = '1'
                         or pc_jmp_ok = '1' or i_take = '1';
            -- a short jump's own redirect restarting exactly at the hinted
            -- target adopts the side word -- landed, landing, or still in
            -- flight -- instead of flushing and re-requesting it (write_pc1
            -- redirects never adopt: see the header)
            adopt_run := pc_jmp_ok = '1'
                         and trap = '0' and reset = '0' and jmp_hit = '1'
                         and (sval = '1' or (sa_fly = '1' and sa_skip = '0'));
            -- a word shifts out when its last byte is consumed: byte 3 by a
            -- plain read, bytes 2+3 or 3+next.0 by a fused double read
            -- (i_read2 is only raised when i_ok2 proved both bytes served)
            shift_run := not redir_run and
                         ((i_read2 = '1' and pc(1) = '1')
                          or (i_read2 = '0' and i_read = '1'
                              and (s0_ok = '1' or bypass = '1')
                              and pc(1 downto 0) = "11"));
            redirect := reset = '1';
            shift    := false;
            hcap     := false;
            rcap     := false;
            adopt    := false;
            if stall = '0' then
                redirect := redir_run;
                adopt    := adopt_run;
                -- the hint captures (dispatch cycles only, never redirects)
                hcap := i_hint = '1' and ok2r_i = '1' and reset = '0'
                        and trap = '0' and write_pc1 = '0' and pc_jmp_ok = '0';
                rcap := i_hras = '1' and ras_cnt /= 0 and reset = '0'
                        and trap = '0' and write_pc1 = '0' and pc_jmp_ok = '0';
                shift := shift_run;
                -- the byte server, InstructionFetch's rules verbatim
                write_pc1 <= write_pc;
                write_f1  <= write_f;
                if cmd_end = '1' then
                    -- a fused cmd_end dispatched the byte AFTER the literal,
                    -- a committed one the hinted target: the trap shadow
                    -- records the dispatched opcode either way
                    if i_take = '1' then
                        pc_r <= htgt;
                    elsif i_fuse = '1' then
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
                elsif i_take = '1' then
                    -- the committed dispatch consumed the target's byte
                    pc <= htgt + 1;
                elsif write_pc1 = '1' or pc_jmp_ok = '1' or i_read = '1'
                      or i_read2 = '1' then
                    -- i_read2 alone happens at an NT commit: the executing
                    -- jump word reads nothing itself
                    pc <= pc_new;
                end if;
                if dec_pc = '1' then
                    pc_jmp <= pc_new - i_bus0;
                elsif inc_pc = '1' then
                    pc_jmp <= pc_new + i_bus0;
                end if;
                -- the adopt compare, a cycle early from plain registers (in
                -- an inc/dec_pc cycle pc_new = pc + 1 by construction; the
                -- explicit form keeps the fuse lane's logic off this path)
                if dec_pc = '1' then
                    if pc + 1 - ("0000000000000000" & i_bus0) = htgt then
                        jmp_hit <= '1';
                    else
                        jmp_hit <= '0';
                    end if;
                elsif inc_pc = '1' then
                    if pc + 1 + ("0000000000000000" & i_bus0) = htgt then
                        jmp_hit <= '1';
                    else
                        jmp_hit <= '0';
                    end if;
                end if;
                -- a commit (either direction) ends the branch THIS cycle:
                -- the jump word's own pc arithmetic must not redirect again
                pc_jmp_ok <= (dec_pc or inc_pc) and not i_fuse and not i_take;
                -- re-aim the fill at a redirect (after a trap the stream is
                -- off anyway until the handler writes rg_pc)
                if i_take = '1' then
                    fill_a <= sa_adr + 1;       -- slot 0 takes the side word
                elsif adopt then
                    if sval = '1' or d_ready = '1' then
                        fill_a <= sa_adr + 1;   -- adopted into slot 0 below
                    else
                        fill_a <= sa_adr;       -- in flight: its landing +1s
                    end if;
                elsif write_pc1 = '1' then
                    fill_a <= f + pc_inp(23 downto 2);
                elsif pc_jmp_ok = '1' then
                    fill_a <= f + pc_jmp(23 downto 2);
                end if;
                -- the hint captures and the commit arming
                if hcap then
                    if i_hdir = '1' then
                        t24 := pc + 2 - ("0000000000000000" & i_bus2_i);
                    else
                        t24 := pc + 2 + ("0000000000000000" & i_bus2_i);
                    end if;
                    htgt   <= t24;
                    sa_adr <= f + t24(23 downto 2);
                    sarm   <= '1';
                elsif rcap then
                    case ras_top is                  -- read ras(top - 1)
                        when "00"   => t24 := ras(3);
                        when "01"   => t24 := ras(0);
                        when "10"   => t24 := ras(1);
                        when others => t24 := ras(2);
                    end case;
                    htgt   <= t24;
                    sa_adr <= f + t24(23 downto 2);
                    sarm   <= '0';                   -- adopt-only, no commit
                elsif i_take = '1' or cmd_end = '1' or redirect then
                    sarm <= '0';     -- any other dispatch or stream switch:
                end if;              -- the slot no longer belongs to a live jump
                -- the return-address stack (explicit indexing: see ras_t).
                -- A module switch EMPTIES it: entries are pc offsets, and
                -- f + a stale offset can point anywhere -- the kernel hang
                -- of 2026-12-02 was exactly such a fetch INSTALLING an
                -- IO-page line through port 1, after which console writes
                -- hit the cache and vanished. With the clear, every side
                -- address is current-module code, cacheable by the same
                -- argument as the stream's own lookahead.
                if write_f = '1' then
                    ras_cnt <= 0;
                elsif rcap then
                    ras_top <= ras_top - 1;
                    ras_cnt <= ras_cnt - 1;
                elsif i_rpush = '1' then
                    case ras_top is
                        when "00"   => ras(0) <= pc;
                        when "01"   => ras(1) <= pc;
                        when "10"   => ras(2) <= pc;
                        when others => ras(3) <= pc;
                    end case;
                    ras_top <= ras_top + 1;
                    if ras_cnt /= 4 then ras_cnt <= ras_cnt + 1; end if;
                end if;
            end if;
            kills := redirect or hcap or rcap
                     or (i_take = '1' and stall = '0')
                     or (write_f = '1' and stall = '0')
                     or (cmd_end = '1' and stall = '0');
                     -- any foreign dispatch stales the slot too (hcap/rcap
                     -- cycles are dispatches, but they RELOAD it above, and
                     -- a fresh capture outranks the kill in every consumer)

            -- the buffer: a redirect flushes it -- unless it adopts the side
            -- word or commits onto it; consuming a word's last byte shifts it
            -- out; a landed fill joins at the tail (both can happen in the
            -- same cycle -- the later assignment wins)
            -- PHASE 4 (2026-12-03): the stall arrives ~13.5 ns into the
            -- cycle (the D-cache's hit decision); gating redirect/shift on
            -- it put 3-4 more LUT levels in front of the slots' enables.
            -- Both outcomes are now built from early signals and stall
            -- picks between them LAST. Same behaviour as the gated form:
            -- stalled, only reset and a landing word act.
            nsdat := sdat; nserr := serr; ncnt := cnt;      -- running
            if redir_run then
                if i_take = '1' then
                    nsdat(0) := sdat3; nserr(0) := serr3;
                    if htgt(1 downto 0) = "11" then
                        ncnt := 0;   -- the committed byte was the word's last
                    else
                        ncnt := 1;
                    end if;
                elsif adopt_run then
                    if sval = '1' then
                        nsdat(0) := sdat3;  nserr(0) := serr3;  ncnt := 1;
                    elsif sland then
                        nsdat(0) := d_bus;  nserr(0) := d_error; ncnt := 1;
                    else
                        ncnt := 0;   -- in flight: it lands as the stream's fill
                    end if;
                else
                    ncnt := 0;
                end if;
            elsif shift_run then
                for i in 0 to 2 loop
                    nsdat(i) := sdat(i + 1);
                    nserr(i) := serr(i + 1);
                end loop;
                if land and fl_skip = '0' then
                    if cnt = 0 then
                        null;      -- the bypassed word's last byte: it dies consumed
                    else
                        nsdat(cnt - 1) := d_bus; nserr(cnt - 1) := d_error;
                    end if;
                elsif cnt /= 0 then
                    ncnt := cnt - 1;
                end if;
            elsif land and fl_skip = '0' then
                nsdat(cnt) := d_bus; nserr(cnt) := d_error;
                ncnt := cnt + 1;
            end if;
            ssdat := sdat; sserr := serr; scnt := cnt;      -- stalled
            if reset = '1' then
                scnt := 0;
            elsif land and fl_skip = '0' then
                ssdat(cnt) := d_bus; sserr(cnt) := d_error;
                scnt := cnt + 1;
            end if;
            if stall = '0' then
                sdat <= nsdat; serr <= nserr; cnt <= ncnt;
            else
                sdat <= ssdat; serr <= sserr; cnt <= scnt;
            end if;

            -- the fill engine
            if reset = '1' then
                fl_req <= '0'; fl_wait <= '0'; fl_skip <= '0';
            else
                if land then
                    -- one word per d_vld; the run holds the flight until
                    -- its FINAL word (a burst delivers up to 4)
                    if d_last = '1' then
                        fl_wait <= '0';
                        if fl_skip = '1' then fl_skip <= '0'; end if;
                    elsif redirect then
                        -- a redirect in a mid-burst beat's cycle: the run
                        -- stays in flight, its remaining beats are orphans
                        fl_skip <= '1';
                    end if;
                    if fl_skip = '0' and not redirect then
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
                if adopt and sa_fly = '1' and not sland then
                    -- the in-flight side word becomes the stream's own fill
                    -- (fill_a was aimed at it above; the landing +1s it)
                    fl_wait <= '1';
                end if;
                if land and d_last = '1' and d_ready = '1'
                      and not redirect and stream_ok = '1'
                      and (cnt < 3 or shift)
                      and not hcap and not rcap and hpend = '0' then
                    -- (d_ready: a SQUASHED burst ends early while the bus
                    -- still drains -- the port is only free when it says so)
                    -- back to back: the next request leaves on the run's
                    -- heel (the port goes idle this edge), asking for what
                    -- the buffer can still hold (conservative: shifts since
                    -- the raise only make MORE room)
                    fl_req <= '1';
                    if cnt >= 3 then
                        blen_r <= "00";
                    else
                        blen_r <= conv_std_logic_vector(3 - (cnt + 1), 2);
                    end if;
                elsif redirect or (land and d_last = '1') or fl_req = '1' then
                    fl_req <= '0';
                elsif fl_wait = '0' and d_ready = '1' and stream_ok = '1'
                      and cnt < 4 and sa_req = '0' and sa_fly = '0'
                      and not hcap and not rcap and hpend = '0' then
                    -- d_ready high = the port is free to accept at this edge
                    -- (a waiting hint outranks stream lookahead)
                    fl_req <= '1';
                    blen_r <= conv_std_logic_vector(3 - cnt, 2);
                end if;
            end if;

            -- the side engine: the hinted word's own request and landing.
            -- One request outstanding in TOTAL -- every raise checks the
            -- stream's engine idle, and the stream's raises yield to a hint.
            if reset = '1' then
                sa_req <= '0'; sa_fly <= '0'; sa_skip <= '0';
                sval <= '0'; hpend <= '0';
            else
                if sland then
                    sa_fly <= '0';
                    if sa_skip = '1' then
                        sa_skip <= '0';              -- an orphan: drop it
                    else
                        -- PHASE 4: the DATA loads on any live landing --
                        -- adopt/kills carry stall, and only sval makes the
                        -- word visible (i_ok3 = sval and sarm; the adopt
                        -- path reads sdat3 only under sval = '1', i.e. the
                        -- value from an EARLIER landing)
                        sdat3 <= d_bus; serr3 <= d_error;
                        if not (adopt or kills) then
                            sval <= '1';
                        end if;
                    end if;
                elsif kills and not adopt then
                    if sa_req = '1' then
                        sa_fly <= '1'; sa_skip <= '1'; -- presented = accepted
                    elsif sa_fly = '1' then
                        sa_skip <= '1';
                    end if;
                elsif sa_req = '1' then
                    sa_fly <= '1';                     -- presented = accepted
                end if;
                if adopt then
                    sa_fly <= '0';   -- consumed, or transferred to the stream
                end if;
                if kills then
                    sval <= '0';     -- captures overwrite it, redirects consume
                end if;              -- or stale it, write_f breaks the compare
                if (hcap or rcap) and fl_req = '0' and fl_wait = '0'
                      and sa_req = '0' and sa_fly = '0' and d_ready = '1' then
                    sa_req <= '1'; hpend <= '0';   -- present on the hint's heel
                elsif hcap or rcap then
                    sa_req <= '0'; hpend <= '1';   -- port busy: present later
                elsif redirect or (i_take = '1' and stall = '0')
                      or (write_f = '1' and stall = '0')
                      or (cmd_end = '1' and stall = '0') then
                    sa_req <= '0'; hpend <= '0';   -- stale before presentation
                elsif sa_req = '1' then
                    sa_req <= '0';
                elsif hpend = '1' and fl_req = '0' and fl_wait = '0'
                      and sa_fly = '0' and d_ready = '1' then
                    sa_req <= '1'; hpend <= '0';
                end if;
            end if;
        end if;
    end process;

end Behaviour;
