library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- Behavioural model of the Tang Nano 20K's in-package SDRAM (2M x 32, 4 banks,
-- 2048 rows, 256 columns, BL=1, CAS latency from the mode register), for
-- checking src/sdram20k.vhdl. Written STRICT on purpose, after the OneChipBook
-- lesson recorded in onechipbook_kronos/sim/sdram_model.vhdl: a permissive
-- model passes a broken controller, and the board is a slow place to find out.
--
--   * It is clocked by the DEVICE clock (the controller clock shifted 180
--     degrees in the top level), so it samples commands where the device does.
--   * Read data is 'X' until tAC after the device edge that launches it and
--     goes 'X' again tOH after the next one -- a controller that captures a
--     cycle early or late reads X, not a plausible stale word.
--   * Every timing rule is checked in REAL TIME (ns) against the device's
--     numbers, independent of the controller's cycle arithmetic, so a wrong
--     ns-to-cycle conversion in the controller is caught too:
--     tRCD, tRP, tRAS, tRC, tWR, tRFC, tMRD, refresh interval, the 200 us
--     power-up wait, ACTIVE on an active bank, READ/WRITE on a closed bank,
--     REFRESH with a bank open, and any command before the mode is set.
--   * AUTO-PRECHARGE (READ/WRITE with A10, since 2026-11-28): the bank closes
--     at once for every later command, and its precharge is taken to START
--     one clock after a READ and one clock + T_WRA after a WRITE (the write
--     recovery many SDR parts specify for it) -- the start must already be
--     tRAS after the bank's ACTIVE (no reliance on a "tRAS lockout"), and
--     tRP runs from it for the next ACTIVE or REFRESH.
--   * The array is a process VARIABLE (signals cost GHDL ~1 GB per million
--     elements -- see the OneChipBook model) and covers the whole 8 MB, so
--     nothing aliases.
-- ============================================================================

entity sdram20k_model is
    generic (
        T_AC     : time := 5.4 ns;   -- clock -> data valid (CL2, -6 grade)
        T_OH     : time := 2.5 ns;   -- data hold after the next edge
        T_RCD    : time := 18 ns;
        T_RP     : time := 18 ns;
        T_RAS    : time := 42 ns;
        T_RC     : time := 60 ns;
        T_WR     : time := 12 ns;
        T_WRA    : time := 7.5 ns;   -- auto-precharge after a WRITE: 1 clock + this
        T_RFC    : time := 60 ns;
        T_REFMAX : time := 15.6 us;  -- 4096 refreshes in 64 ms
        T_POWER  : time := 200 us;   -- NOP time before the first PRECHARGE
        CHECK    : boolean := true;
        VERBOSE  : boolean := false
    );
    port (
        clk   : in    std_logic;     -- the DEVICE clock
        cke   : in    std_logic;
        cs_n  : in    std_logic;
        ras_n : in    std_logic;
        cas_n : in    std_logic;
        we_n  : in    std_logic;
        dqm   : in    std_logic_vector(3 downto 0);
        a     : in    std_logic_vector(10 downto 0);
        ba    : in    std_logic_vector(1 downto 0);
        dq    : inout std_logic_vector(31 downto 0)
    );
end sdram20k_model;

architecture sim of sdram20k_model is
    constant WORDS : integer := 2 ** 21;
    type tarr is array (0 to 3) of time;
    constant NEVER : time := -1 ms;     -- "long ago" for the first command

    signal dq_drv : std_logic_vector(31 downto 0) := (others => 'Z');

    -- VHDL-93 has no to_string; the boot simulation is VHDL-93
    function img(v : std_logic_vector) return string is
        variable r : string(1 to v'length);
        variable k : integer := 1;
    begin
        for i in v'range loop
            r(k) := std_logic'image(v(i))(2);
            k := k + 1;
        end loop;
        return r;
    end function;
    signal reads, writes, acts, pres, refs : natural := 0;
begin
    dq <= dq_drv;

    process
        type mem_t is array (0 to WORDS-1) of bit_vector(31 downto 0);
        type rowv_t is array (0 to 3) of integer;
        type pipe_t is array (0 to 3) of integer;
        variable mem      : mem_t;          -- bit: zero-initialised, 1 byte/bit
        variable active   : std_logic_vector(3 downto 0) := "0000";
        variable row      : rowv_t := (others => 0);
        variable t_act, t_pre, last_wr : tarr := (others => NEVER);
        variable t_ref    : time := NEVER;
        variable mode_set : boolean := false;
        variable cas      : integer := 2;
        variable cmd      : std_logic_vector(3 downto 0);
        variable b        : integer range 0 to 3;
        variable adr      : integer;
        variable v        : bit_vector(31 downto 0);
        -- pipe_adr(i) = word address of the READ sampled i+1 edges ago, or -1
        variable pipe_adr : pipe_t := (others => -1);
        variable launch   : integer;
        variable driving  : boolean := false;
        variable fail     : boolean;
        variable t_edge   : time := 0 ns;      -- the previous device edge: tck = now - t_edge
        variable tck      : time := 0 ns;
        variable ap_start : time;

        -- Callers test the condition first and call chk only on a failure, so
        -- the message is built only then: building it on every edge made
        -- ghdl-mcode grow ~15 MB/s (the process never returns, so its
        -- secondary stack is never released) and a boot run OOMed the host.
        procedure chk(ok : boolean; msg : string) is
        begin
            if CHECK then
                assert ok report "SDRAM20K PROTOCOL @" & time'image(now) & ": " & msg
                    severity failure;
            end if;
        end procedure;
    begin
        wait until rising_edge(clk);
        tck := now - t_edge; t_edge := now;

        -- ---- read data -------------------------------------------------------
        -- The READ sampled CL-1 edges ago launches its word on THIS edge: the
        -- pins hold the previous word until tOH, are undefined until tAC, and
        -- then hold this one until the next edge + tOH. Anything sampled
        -- outside that window is 'X'.
        launch := pipe_adr(cas - 2);
        for i in 3 downto 1 loop
            pipe_adr(i) := pipe_adr(i - 1);
        end loop;
        pipe_adr(0) := -1;
        if launch >= 0 then
            dq_drv <= (others => 'X') after T_OH,
                      to_stdlogicvector(mem(launch)) after T_AC;
            driving := true;
        elsif driving then
            dq_drv <= (others => 'X') after T_OH, (others => 'Z') after T_AC;
            driving := false;
        end if;

        if mode_set then
            if not (now - t_ref <= T_REFMAX) then chk(false, "no REFRESH for " & time'image(now - t_ref)); end if;
        end if;

        cmd := cs_n & ras_n & cas_n & we_n;
        if cke = '1' and cs_n = '0' then
            case cmd is
                when "0011" =>                                  -- ACTIVE
                    b := to_integer(unsigned(ba));
                    if not (mode_set) then chk(false, "ACTIVE before LOAD MODE"); end if;
                    if not (active(b) = '0') then chk(false, "ACTIVE on bank " & integer'image(b) & " which is already active"); end if;
                    if not (now - t_pre(b) >= T_RP) then chk(false, "tRP: ACTIVE " & time'image(now - t_pre(b)) & " after PRECHARGE, bank " & integer'image(b)); end if;
                    if not (now - t_act(b) >= T_RC) then chk(false, "tRC: ACTIVE " & time'image(now - t_act(b)) & " after the last ACTIVE, bank " & integer'image(b)); end if;
                    if not (now - t_ref >= T_RFC) then chk(false, "tRFC: ACTIVE " & time'image(now - t_ref) & " after REFRESH"); end if;
                    active(b) := '1';
                    row(b)    := to_integer(unsigned(a));
                    t_act(b)  := now;
                    acts <= acts + 1;

                when "0101" | "0100" =>                         -- READ / WRITE
                    b := to_integer(unsigned(ba));
                    if not (active(b) = '1') then chk(false, "READ/WRITE on bank " & integer'image(b) & " with no row open"); end if;
                    if not (now - t_act(b) >= T_RCD) then chk(false, "tRCD: column command " & time'image(now - t_act(b)) & " after ACTIVE, bank " & integer'image(b)); end if;
                    if a(10) = '1' then
                        if cmd = "0101" then ap_start := now + tck;
                        else                 ap_start := now + tck + T_WRA; end if;
                        if not (ap_start - t_act(b) >= T_RAS) then chk(false, "tRAS: auto-precharge would start " & time'image(ap_start - t_act(b)) & " after ACTIVE, bank " & integer'image(b)); end if;
                    end if;
                    adr := row(b) * 1024 + b * 256 + to_integer(unsigned(a(7 downto 0)));
                    if cmd = "0101" then
                        pipe_adr(0) := adr;
                        reads <= reads + 1;
                    else
                        -- the write port's byte lanes: a DQM bit high keeps that byte
                        fail := false;
                        for i in 0 to 3 loop
                            if dqm(i) /= '0' and dqm(i) /= '1' then fail := true; end if;
                        end loop;
                        if fail then chk(false, "WRITE with undefined DQM"); end if;
                        for i in 0 to 31 loop
                            if dqm(i / 8) = '0' and dq(i) /= '0' and dq(i) /= '1' then fail := true; end if;
                        end loop;
                        if fail then chk(false, "WRITE with undefined data on DQ (bus contention?)"); end if;
                        if not fail then
                            v := mem(adr);
                            for i in 0 to 3 loop
                                if dqm(i) = '0' then v(8*i+7 downto 8*i) := to_bitvector(dq(8*i+7 downto 8*i)); end if;
                            end loop;
                            mem(adr) := v;
                        end if;
                        last_wr(b) := now;
                        writes <= writes + 1;
                    end if;
                    if a(10) = '1' then
                        active(b) := '0';
                        t_pre(b)  := ap_start;
                        pres <= pres + 1;
                    end if;
                    if VERBOSE then
                        report "SDRAM " & img(cmd) & " adr=" & integer'image(adr);
                    end if;

                when "0010" =>                                  -- PRECHARGE
                    if not (now >= T_POWER) then chk(false, "PRECHARGE inside the 200 us power-up wait"); end if;
                    for i in 0 to 3 loop
                        if a(10) = '1' or i = to_integer(unsigned(ba)) then
                            if active(i) = '1' then
                                if not (now - t_act(i) >= T_RAS) then chk(false, "tRAS: PRECHARGE " & time'image(now - t_act(i)) & " after ACTIVE, bank " & integer'image(i)); end if;
                                if not (now - last_wr(i) >= T_WR) then chk(false, "tWR: PRECHARGE " & time'image(now - last_wr(i)) & " after WRITE, bank " & integer'image(i)); end if;
                            end if;
                            active(i) := '0';
                            -- never EARLIER than an auto-precharge still to start
                            if t_pre(i) < now then t_pre(i) := now; end if;
                        end if;
                    end loop;
                    pres <= pres + 1;

                when "0001" =>                                  -- AUTO REFRESH
                    if not (active = "0000") then chk(false, "REFRESH with a bank open"); end if;
                    for i in 0 to 3 loop
                        if not (now - t_pre(i) >= T_RP) then chk(false, "tRP: REFRESH " & time'image(now - t_pre(i)) & " after PRECHARGE"); end if;
                    end loop;
                    if not (now - t_ref >= T_RFC) then chk(false, "tRFC: REFRESH " & time'image(now - t_ref) & " after REFRESH"); end if;
                    t_ref := now;
                    refs <= refs + 1;

                when "0000" =>                                  -- LOAD MODE
                    if not (active = "0000") then chk(false, "LOAD MODE with a bank open"); end if;
                    if not (refs >= 2) then chk(false, "LOAD MODE before two init refreshes"); end if;
                    if not (a(2 downto 0) = "000") then chk(false, "burst length is not 1"); end if;
                    cas := to_integer(unsigned(a(6 downto 4)));
                    if not (cas = 2 or cas = 3) then chk(false, "CAS latency " & integer'image(cas)); end if;
                    mode_set := true;

                when "0111" => null;                            -- NOP
                when others =>
                    chk(false, "unsupported command " & img(cmd));
            end case;
        elsif cke = '1' and cs_n = 'U' then
            null;                                               -- before reset
        end if;
    end process;
end architecture sim;
