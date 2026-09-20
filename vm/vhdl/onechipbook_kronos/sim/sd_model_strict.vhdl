library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- A STRICT SPI-mode SD card model: a card that holds the host to the timing the
-- SD specification lets a card rely on, instead of forgiving everything the way
-- sd_model_xd0 does.
--
-- Why it exists. sd_model_xd0 is byte-aligned and will take a new command in
-- the very clock after its own response ends. Real cards need not: the Physical
-- Layer spec (SPI timing, N_RC) gives a card at least 8 clock cycles between
-- the end of a response and the start of the next command, and a card may spend
-- them finishing the previous command without watching DI. This model does
-- exactly that and nothing more exotic:
--
--   * for NRC_BITS clocks after the last bit of any response / data block /
--     busy period it does not look at MOSI (whatever the host sends is lost);
--   * commands are framed BIT-serially: the first '0' seen on MOSI is a start
--     bit and the next 47 bits are the frame. A frame whose transmission bit is
--     not '1', or whose index the card does not implement, gets R1 = illegal
--     command. CRC is ignored in SPI mode except for the first CMD0 and CMD8;
--   * a high-capacity card never leaves idle unless a VALID CMD8 preceded an
--     ACMD41 with HCS set (spec: a host that skips CMD8 sees busy for ever).
--
-- The counters at the bottom of the port list are the card's own view of the
-- conversation. dbg_swallowed is the one that matters: it counts '0' bits the
-- host transmitted inside an N_RC window, i.e. it is a direct measure of the
-- host breaking the spec, whether or not a given card would have minded.
--
-- Data: sector s, byte i reads back as pat(s, i), so no image file is needed.

entity sd_model_strict is
    generic (
        NRC_BITS          : integer := 8;    -- 0 = a forgiving card (control experiment)
        NCR_BYTES         : integer := 2;    -- 0xFF bytes before R1 (spec: 1..8)
        ACMD_BUSY         : integer := 3;    -- ACMD41 rounds answered "idle" first
        WBUSY_BYTES       : integer := 20;   -- programming time after a write
        -- on every select after the card is in SPI mode, hold DO low this many
        -- bytes (a card still finishing internal work); a command started
        -- meanwhile is a host error and is counted in dbg_viol
        SELECT_BUSY_BYTES : integer := 0;
        -- the first CMD0_DEAF CMD0s get no answer at all (a card that was not
        -- ready to listen yet, e.g. caught mid-transfer by a host reset)
        CMD0_DEAF         : integer := 0;
        CS_SETUP          : time    := 80 ns;  -- just under 2 system clocks at 21.5 MHz
        SDHC              : boolean := true
    );
    port (
        sclk : in  std_logic;
        cs   : in  std_logic;   -- active low
        mosi : in  std_logic;
        miso : out std_logic;
        dbg_ready     : out std_logic;   -- card left idle (init complete)
        dbg_viol      : out integer;     -- commands started while busy / over a response
        dbg_swallowed : out integer;     -- '0' bits sent inside an N_RC window
        dbg_illegal   : out integer;     -- frames answered "illegal command"
        dbg_cmd0      : out integer;     -- CMD0 frames accepted
        dbg_acmd41    : out integer;     -- correctly framed ACMD41s
        dbg_wsec      : out integer;     -- sector of the last completed write
        dbg_wsum      : out integer;     -- order-sensitive checksum of its payload
        dbg_wcount    : out integer      -- completed writes
    );
end sd_model_strict;

architecture sim of sd_model_strict is

    -- CRC7 of the first 40 bits of a frame (poly x^7+x^3+1)
    function crc7(f : std_logic_vector(47 downto 0)) return std_logic_vector is
        variable c : std_logic_vector(6 downto 0) := (others => '0');
        variable inv : std_logic;
    begin
        for i in 47 downto 8 loop
            inv := f(i) xor c(6);
            c := c(5 downto 3) & (c(2) xor inv) & c(1 downto 0) & inv;
        end loop;
        return c;
    end function;

    signal miso_r : std_logic := '1';
    signal busy_s : boolean := false;
    signal desel_ev : integer := 0;      -- bumps on every CS rising edge

begin
    -- DO is released when deselected; a busy card holds it low while selected
    miso <= '1' when cs = '1' else
            '0' when busy_s else
            miso_r;

    process (cs)
    begin
        if rising_edge(cs) then desel_ev <= desel_ev + 1; end if;
    end process;

    -- CS may only move while SCLK is low, and must have settled before the next
    -- rising edge (it never moved at all before the inter-command gap existed)
    process (cs, sclk)
    begin
        if cs'event and now > 0 ns then
            assert sclk = '0'
                report "FAIL: CS changed while SCLK was high" severity failure;
        end if;
        if rising_edge(sclk) then
            assert cs'last_event >= CS_SETUP
                report "FAIL: CS moved less than CS_SETUP before an SCLK rising edge"
                severity failure;
        end if;
    end process;

    process (sclk)
        type resp_t is (R_IDLE, R_NCR, R_R1, R_EXTRA, R_TOKGAP, R_DATA, R_CRC,
                        R_LAST,                       -- final byte is on the wire
                        W_TOK, W_RECV, W_CRC, W_RESP, W_BUSY);
        variable resp     : resp_t := R_IDLE;
        variable cnt      : integer := 0;
        variable bitph    : integer range 0 to 7 := 0;   -- byte phase, aligned to the last frame
        variable rxb      : std_logic_vector(7 downto 0) := (others => '1');
        variable tx_sr    : std_logic_vector(7 downto 0) := (others => '1');
        variable next_tx  : std_logic_vector(7 downto 0);

        variable in_frame : boolean := false;
        variable nbits    : integer := 0;
        variable frame    : std_logic_vector(47 downto 0) := (others => '1');
        variable deaf     : integer := 0;
        variable busy     : integer := 0;                -- in clocks
        variable desel_seen : integer := 0;
        variable was_desel  : boolean := true;

        variable spi_mode : boolean := false;
        variable ready    : boolean := false;
        variable v2_ok    : boolean := false;
        variable app      : boolean := false;
        variable rounds   : integer := 0;

        variable idx      : integer;
        variable arg      : std_logic_vector(31 downto 0);
        variable r1       : std_logic_vector(7 downto 0);
        variable extra    : std_logic_vector(31 downto 0) := (others => '0');
        variable n_extra  : integer := 0;
        variable after_r1 : resp_t := R_IDLE;
        variable sector   : integer := 0;
        variable wsum     : integer := 0;
        variable illegal  : boolean;
        variable silent   : boolean;
        variable c_deaf0  : integer := 0;

        variable c_viol, c_swal, c_ill, c_cmd0, c_acmd, c_wcount : integer := 0;
        variable c_wsec, c_wsum : integer := 0;

        function pat(s, i : integer) return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(
                ((s mod 65536) * 31 + i * 7 + (i / 256) * 3 + 5) mod 256, 8));
        end function;

        -- initialisation step shared by ACMD41 and CMD1
        procedure op_cond(hcs : std_logic) is
        begin
            if (not SDHC) or (v2_ok and hcs = '1') then
                rounds := rounds + 1;
                if rounds > ACMD_BUSY then ready := true; end if;
            end if;                       -- else: high-capacity card, stays idle for ever
        end procedure;
    begin
        if rising_edge(sclk) then
            -- a deselect aborts whatever was in flight, except programming
            if desel_ev /= desel_seen then
                desel_seen := desel_ev;
                in_frame := false; was_desel := true;
                if resp /= W_BUSY and resp /= R_IDLE then resp := R_IDLE; end if;
                tx_sr := (others => '1');
            end if;

            if busy > 0 then busy := busy - 1; end if;

            if cs = '1' then
                -- deselected: clocks only age the N_RC window and the busy time
                if deaf > 0 then deaf := deaf - 1; end if;
                if resp = W_BUSY and busy = 0 then resp := R_IDLE; end if;
            else
                if was_desel then
                    was_desel := false;
                    if spi_mode and SELECT_BUSY_BYTES * 8 > busy then
                        busy := SELECT_BUSY_BYTES * 8;
                    end if;
                end if;

                rxb := rxb(6 downto 0) & mosi;

                -- ---------------- command framing (bit-serial) ----------------
                if resp = W_TOK or resp = W_RECV or resp = W_CRC then
                    null;                                   -- payload, not commands
                elsif in_frame then
                    frame := frame(46 downto 0) & mosi;
                    nbits := nbits + 1;
                elsif mosi = '0' then
                    if deaf > 0 then
                        c_swal := c_swal + 1;               -- host broke N_RC: bit lost
                    elsif busy > 0 or resp /= R_IDLE then
                        c_viol := c_viol + 1;               -- talking to a busy card
                    else
                        in_frame := true; nbits := 1;
                        frame := (others => '1'); frame(0) := '0';
                    end if;
                end if;
                if deaf > 0 then deaf := deaf - 1; end if;

                if in_frame and nbits = 48 then
                    -- ---------------- decode ----------------
                    in_frame := false;
                    idx := to_integer(unsigned(frame(45 downto 40)));
                    arg := frame(39 downto 8);
                    illegal := false; silent := false; n_extra := 0; after_r1 := R_LAST;
                    r1 := x"00";
                    if frame(46) /= '1' then
                        illegal := true;                    -- not a host frame at all
                    else
                        case idx is
                            when 0 =>
                                if c_deaf0 < CMD0_DEAF then
                                    c_deaf0 := c_deaf0 + 1; silent := true;
                                elsif spi_mode or crc7(frame) = frame(7 downto 1) then
                                    spi_mode := true; ready := false; v2_ok := false;
                                    rounds := 0; c_cmd0 := c_cmd0 + 1;
                                else
                                    r1(3) := '1';           -- CRC error
                                end if;
                            when 8 =>
                                if crc7(frame) /= frame(7 downto 1) then
                                    r1(3) := '1';
                                elsif arg(11 downto 8) = "0001" then
                                    v2_ok := true;
                                    extra := x"00000" & arg(11 downto 0); n_extra := 4;
                                    after_r1 := R_EXTRA;
                                else
                                    extra := (others => '0'); n_extra := 4;
                                    after_r1 := R_EXTRA;
                                end if;
                            when 55 => null;
                            when 41 =>
                                if app then c_acmd := c_acmd + 1; op_cond(arg(30));
                                else illegal := true; end if;
                            when 1  => op_cond(arg(30));
                            when 58 =>
                                extra := x"00FF8000"; n_extra := 4; after_r1 := R_EXTRA;
                                if ready then
                                    extra(31) := '1';
                                    if SDHC then extra(30) := '1'; end if;
                                end if;
                            when 16 =>
                                if not ready then illegal := true;
                                elsif unsigned(arg) /= 512 then r1(6) := '1'; end if;
                            when 17 | 24 =>
                                if not ready then
                                    illegal := true;
                                elsif (not SDHC) and arg(8 downto 0) /= "000000000" then
                                    r1(5) := '1';           -- address error
                                else
                                    if SDHC then sector := to_integer(unsigned(arg(30 downto 0)));
                                    else sector := to_integer(unsigned(arg(31 downto 9))); end if;
                                    if idx = 17 then after_r1 := R_TOKGAP;
                                    else after_r1 := W_TOK; end if;
                                end if;
                            when others => illegal := true;
                        end case;
                    end if;
                    if illegal then
                        r1(2) := '1'; c_ill := c_ill + 1;
                        n_extra := 0; after_r1 := R_LAST;
                    end if;
                    if not ready then r1(0) := '1'; end if;
                    app := (not illegal) and frame(46) = '1' and idx = 55;
                    -- the response is byte-aligned to the frame it answers
                    if not silent then
                        resp := R_NCR; cnt := NCR_BYTES; bitph := 0;
                    end if;
                    tx_sr := (others => '1');

                elsif bitph = 7 then
                    -- ---------------- byte boundary: what goes out next --------
                    bitph := 0;
                    next_tx := x"FF";
                    case resp is
                        when R_NCR =>
                            cnt := cnt - 1;
                            if cnt <= 0 then
                                next_tx := r1;
                                if after_r1 = R_EXTRA then resp := R_EXTRA; cnt := 0;
                                elsif after_r1 = R_TOKGAP then resp := R_TOKGAP; cnt := 0;
                                elsif after_r1 = W_TOK then resp := W_TOK;
                                else resp := R_LAST; end if;
                            end if;
                        when R_EXTRA =>
                            next_tx := extra(31 - 8 * cnt downto 24 - 8 * cnt);
                            if cnt = n_extra - 1 then resp := R_LAST;
                            else cnt := cnt + 1; end if;
                        when R_TOKGAP =>
                            if cnt = 1 then next_tx := x"FE"; resp := R_DATA; cnt := 0;
                            else cnt := cnt + 1; end if;
                        when R_DATA =>
                            next_tx := pat(sector, cnt);
                            if cnt = 511 then resp := R_CRC; cnt := 0;
                            else cnt := cnt + 1; end if;
                        when R_CRC =>
                            next_tx := x"A5";               -- (unchecked by the host)
                            if cnt = 1 then resp := R_LAST; else cnt := cnt + 1; end if;
                        when R_LAST =>
                            resp := R_IDLE; deaf := NRC_BITS;
                        -- ---- CMD24 ----
                        when W_TOK =>
                            if rxb = x"FE" then resp := W_RECV; cnt := 0; wsum := 0; end if;
                        when W_RECV =>
                            wsum := (wsum * 31 + to_integer(unsigned(rxb))) mod 16777216;
                            if cnt = 511 then resp := W_CRC; cnt := 0;
                            else cnt := cnt + 1; end if;
                        when W_CRC =>
                            if cnt = 1 then next_tx := x"E5"; resp := W_RESP;  -- data accepted
                            else cnt := cnt + 1; end if;
                        when W_RESP =>
                            c_wsec := sector; c_wsum := wsum; c_wcount := c_wcount + 1;
                            busy := WBUSY_BYTES * 8; resp := W_BUSY;
                        when W_BUSY =>
                            if busy = 0 then resp := R_IDLE; deaf := NRC_BITS; end if;
                        when others => null;
                    end case;
                    tx_sr := next_tx;
                else
                    bitph := bitph + 1;
                end if;
            end if;

            busy_s <= busy > 0 and (resp = W_BUSY or resp = R_IDLE);
            if ready then dbg_ready <= '1'; else dbg_ready <= '0'; end if;
            dbg_viol <= c_viol; dbg_swallowed <= c_swal; dbg_illegal <= c_ill;
            dbg_cmd0 <= c_cmd0; dbg_acmd41 <= c_acmd;
            dbg_wsec <= c_wsec; dbg_wsum <= c_wsum; dbg_wcount <= c_wcount;

        elsif falling_edge(sclk) then
            if cs = '0' then
                miso_r <= tx_sr(7);
                tx_sr  := tx_sr(6 downto 0) & '1';
            end if;
        end if;
    end process;

end sim;
