-- kbus_engine -- the protocol engine of the Kronos interprocessor bus (doc/BUS.md).
--
-- One engine per node, the same for every node. It makes ONE transmit attempt
-- per packet and reports how it went; retry policy and buffering live outside
-- (kbus_regs), which is why both local interfaces are word streams:
--
--   transmit   tx_valid/tx_data/tx_ready. The first word is the header, the
--              next LEN words the payload. The engine has no buffer of its own:
--              tx_ready = '1' means "the word on tx_data is consumed at this
--              clock edge", and the producer keeps tx_valid and tx_data up until
--              then. A producer that is late makes the engine idle the bus (VLD#
--              high) -- this is how the unbuffered host paces the bus with its
--              WMV. After any failure the engine swallows the rest of that
--              packet's words, then pulses tx_done with tx_result.
--              tx_cancel abandons whatever is in progress (tx_done with ABORT
--              follows unless the engine was idle; tx_idle tells which).
--   receive    rx_sop when a packet is accepted (rx_hdr is valid from then until
--              the next accept), then its words on rx_valid/rx_data/rx_ready,
--              then rx_done with rx_ok (the CRC verdict). Words are handed over
--              BEFORE the verdict (cut-through): a consumer must be able to
--              discard them when rx_ok = '0'. The header is assembled straight
--              into rx_hdr, which is why rx_free must say that nobody is still
--              using the previous one; a packet that arrives while rx_free = '0'
--              is refused at its first byte. Acceptance is asked from outside:
--              rx_q_src/chan/len are valid while rx_q_valid = '1' and rx_q_ok
--              answers in the same cycle. A refused header pulses knock, with
--              rx_q_src/rx_q_chan still naming who knocked.
--
-- Clocking. Every bus input is registered on the rising edge of BCLK and every
-- bus output is launched on its falling edge. Two ways to get there:
--   SYNC2X = false  clk IS BCLK (a card: the clock comes in on a pin); both
--                   edges are used, ce_r/ce_f are ignored.
--   SYNC2X = true   clk is twice BCLK and the node makes BCLK itself (the host:
--                   BCLK = sys/2, one clock domain). ce_r = '1' in the clk cycle
--                   that ends with BCLK rising, ce_f = '1' in the one that ends
--                   with BCLK falling. Stream and event ports then move only in
--                   ce_r cycles.
--
-- The round trip "I emit a byte -> the other side reacts -> I can act on it" is
-- 4 cycles, exactly one word, and the protocol is built around that number:
--   * flow control is per word: RDY# high means "finish the word you are
--     sending, then wait". The receiver holds one completed word (hold) and
--     one being assembled (rsh) -- all the storage that ever fills.
--   * after the header the sender idles until RDY# goes low (accept) or
--     T_ACCEPT cycles pass (refused / absent).
--   * the acknowledge is a two-step signature, not a level: the receiver drives
--     RDY# HIGH from the first CRC byte until it has checked the CRC, and only
--     then LOW for ACK. The sender keeps FRAME# low after the CRC and wants to
--     see high T_ACKHI cycles in and low T_STATUS cycles in. A receiver that
--     lost count (a damaged LEN, a missed byte) is still saying "ready" = low
--     at the first point, so its level can never pass for an acknowledge.
--   * every wait is a counter; FRAME# going high early, or GNT# going high
--     mid-packet, aborts the packet on both sides.
-- FRAME#, VLD# and RDY# are driven high for one cycle before being released
-- (sustained tri-state), so pull-ups only have to hold the level.
--
-- Built small on purpose (the host FPGA has ~760 LE left): one CRC unit shared
-- by both directions, the transmit shifter doubles as header register and
-- output byte, no transmit buffer.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_pkg.all;

entity kbus_engine is
    generic (
        NODE_ID  : natural range 0 to 14 := 0;
        SYNC2X   : boolean := false;
        T_ACCEPT : natural := 16;    -- cycles to wait for the accept after the header
        T_STALL  : natural := 1024;  -- longest pause inside a packet before giving up
                                     -- (was 64: the host's unbuffered TX tripped it,
                                     -- 386 of 800 full packets, 2026-10-25)
        T_ACKHI  : natural := 3;     -- cycles into the status phase where RDY# must be HIGH
        T_STATUS : natural := 7);    --   ... and where it must be LOW for an ACK
    port (
        clk       : in  std_logic;
        ce_r      : in  std_logic := '1';
        ce_f      : in  std_logic := '1';
        rst       : in  std_logic;
        -- bus pins, split; *_o/*_i carry the wire level (active low strobes)
        bd_i      : in  std_logic_vector(7 downto 0);
        bd_o      : out std_logic_vector(7 downto 0);
        own_oe    : out std_logic;                       -- drives BD, FRAME#, VLD#
        frame_i   : in  std_logic;
        frame_o   : out std_logic;
        vld_i     : in  std_logic;
        vld_o     : out std_logic;
        rdy_i     : in  std_logic;
        rdy_o     : out std_logic;
        rdy_oe    : out std_logic;
        req_o     : out std_logic;                       -- REQ#
        gnt_i     : in  std_logic;                       -- GNT#
        -- transmit stream
        tx_valid  : in  std_logic;
        tx_data   : in  std_logic_vector(31 downto 0);
        tx_ready  : out std_logic;
        tx_cancel : in  std_logic := '0';
        tx_idle   : out std_logic;
        tx_done   : out std_logic;
        tx_result : out std_logic_vector(1 downto 0);
        -- why the last packet ended ABORT (valid with tx_done): 0 the producer had
        -- no word, 1 the receiver held RDY#, 2 the grant went, 3 cancelled; and
        -- the payload words not sent yet
        tx_why    : out std_logic_vector(3 downto 0);
        tx_wleft  : out std_logic_vector(7 downto 0);
        -- receive stream
        rx_q_valid : out std_logic;
        rx_q_src   : out std_logic_vector(3 downto 0);
        rx_q_chan  : out std_logic_vector(7 downto 0);
        rx_q_len   : out std_logic_vector(7 downto 0);
        rx_q_ok    : in  std_logic;
        rx_free    : in  std_logic := '1';              -- rx_hdr may be overwritten
        rx_sop     : out std_logic;
        rx_hdr     : out std_logic_vector(31 downto 0);
        rx_valid   : out std_logic;
        rx_data    : out std_logic_vector(31 downto 0);
        rx_ready   : in  std_logic;
        rx_done    : out std_logic;
        rx_ok      : out std_logic;
        knock      : out std_logic;
        -- events (one-cycle pulses, for the error counters) and debug
        ev_crc     : out std_logic;                      -- received packet failed its CRC
        ev_rxabort : out std_logic;                      -- sender gave up / vanished mid-packet
        ev_overrun : out std_logic;                      -- a byte arrived with no room (protocol bug)
        dbg_tstate : out std_logic_vector(3 downto 0);
        dbg_rstate : out std_logic_vector(2 downto 0));
end kbus_engine;

architecture rtl of kbus_engine is
    type tstate_t is (T_IDLE, T_REQ, T_HDR, T_ACC, T_DATA, T_PAUSE, T_CRC,
                      T_STAT, T_END, T_REL, T_FLUSH, T_DONE);
    type rstate_t is (R_IDLE, R_HDR, R_SKIP, R_DATA, R_CRC, R_CHK, R_STAT, R_REL);

    constant MY_ID    : std_logic_vector(3 downto 0) := std_logic_vector(to_unsigned(NODE_ID, 4));
    constant RX_LIMIT : natural := 4 * T_STALL;          -- receiver's own patience
    function max3(a, b, c : natural) return natural is
        variable m : natural := a;
    begin
        if b > m then m := b; end if;
        if c > m then m := c; end if;
        return m;
    end function;
    constant T_MAX : natural := max3(T_ACCEPT, T_STALL, T_STATUS);

    signal ce : std_logic;

    -- registered inputs
    signal bd_q     : std_logic_vector(7 downto 0) := (others => '1');
    signal frame_q  : std_logic := '1';
    signal frame_qq : std_logic := '1';
    signal vld_q    : std_logic := '1';
    signal rdy_q    : std_logic := '1';
    signal gnt_q    : std_logic := '1';

    -- the shared CRC
    signal crc      : std_logic_vector(15 downto 0) := (others => '1');
    signal tx_emit, rx_take, bv_s : std_logic;

    -- transmit
    signal tstate   : tstate_t := T_IDLE;
    signal tsh      : std_logic_vector(31 downto 0) := (others => '0');
    signal tbyte    : integer range 0 to 3 := 0;
    signal twords   : unsigned(7 downto 0) := (others => '0');   -- payload words still to send
    signal tflush   : unsigned(7 downto 0) := (others => '0');   -- payload words not yet taken
    signal tcnt     : integer range 0 to T_MAX := 0;
    signal tres     : std_logic_vector(1 downto 0) := TXR_OK;
    signal twhy     : std_logic_vector(3 downto 0) := (others => '0');
    signal twleft   : unsigned(7 downto 0) := (others => '0');
    signal gnt_armed : std_logic := '0';
    signal tx_own   : std_logic;
    signal revoked  : std_logic;                         -- GNT# withdrawn mid-packet
    signal take_ok  : std_logic;                         -- the FSM consumes a word at this edge
    signal ack_bad  : std_logic := '0';                  -- RDY# was not high when it had to be

    -- receive
    signal rstate   : rstate_t := R_IDLE;
    signal rhdr     : std_logic_vector(31 downto 0) := (others => '0');  -- the header, in place
    signal ksrc     : std_logic_vector(3 downto 0) := (others => '0');   -- who is talking
    signal rsh      : std_logic_vector(31 downto 0) := (others => '0');
    signal rsh_full : std_logic := '0';
    signal hold_data : std_logic_vector(31 downto 0) := (others => '0');
    signal hold_full : std_logic := '0';
    signal rbyte    : integer range 0 to 3 := 0;
    signal rwords   : unsigned(7 downto 0) := (others => '0');
    signal rcnt     : integer range 0 to RX_LIMIT := 0;
    signal rbad     : std_logic := '0';
    signal verdict  : std_logic := '0';
    signal pend_done : std_logic := '0';
    signal pend_ok  : std_logic := '0';
    signal rdy_own  : std_logic := '0';
    signal seen_idle : std_logic := '0';
    signal crc_hi   : std_logic := '0';                  -- in the CRC phase: RDY# high

    -- what the pins should show (captured on the falling edge)
    signal p_bd : std_logic_vector(7 downto 0);
    signal p_own, p_frame, p_vld, p_req, p_rdy, p_rdy_oe : std_logic;
begin
    ce <= ce_r when SYNC2X else '1';

    -- ------------------------------------------------------------ input registers
    process (clk)
    begin
        if rising_edge(clk) then
            if ce = '1' then
                bd_q     <= bd_i;
                frame_q  <= frame_i;
                frame_qq <= frame_q;
                vld_q    <= vld_i;
                rdy_q    <= rdy_i;
                gnt_q    <= gnt_i;
            end if;
        end if;
    end process;

    revoked <= gnt_q;
    tx_own  <= '0' when tstate = T_IDLE or tstate = T_REQ or tstate = T_FLUSH
                        or tstate = T_DONE else '1';
    tx_idle <= '1' when tstate = T_IDLE else '0';

    -- ------------------------------------------------------------ the CRC unit
    -- Transmit accumulates the byte that was on the wire in the cycle just
    -- ending, receive the byte just sampled; the two never overlap, because a
    -- node that is receiving has not been granted the bus.
    bv_s    <= '1' when frame_q = '0' and vld_q = '0' else '0';
    tx_emit <= '1' when tstate = T_HDR or tstate = T_DATA else '0';
    rx_take <= bv_s when (rstate = R_IDLE and tx_own = '0' and seen_idle = '1')
                         or rstate = R_HDR or rstate = R_DATA or rstate = R_CRC else '0';

    process (clk)
        variable d : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            if ce = '1' then
                if tx_emit = '1' then
                    d := tsh(7 downto 0);
                else
                    d := bd_q;
                end if;
                if rst = '1' then
                    crc <= (others => '1');
                elsif tx_emit = '1' or rx_take = '1' then
                    crc <= crc16_byte(crc, d);
                elsif (tstate = T_IDLE or tstate = T_REQ) and rstate = R_IDLE then
                    crc <= (others => '1');
                end if;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------ transmit
    take_ok <= '0' when tx_cancel = '1' else
               '1' when tstate = T_IDLE or tstate = T_FLUSH else
               '0' when revoked = '1' or rdy_q = '1' else
               '1' when tstate = T_PAUSE else
               '1' when tstate = T_ACC and twords /= 0 else
               '1' when tstate = T_DATA and tbyte = 3 and twords /= 1 else
               '0';
    tx_ready <= take_ok;

    tx : process (clk)
        procedure load_word is              -- consume the word offered on tx_data
        begin
            tsh    <= tx_data;
            tflush <= tflush - 1;
            tbyte  <= 0;
            tstate <= T_DATA;
        end procedure;

        procedure give_up(r : std_logic_vector(1 downto 0)) is
        begin
            tres   <= r;
            tstate <= T_END;
        end procedure;

        procedure abort(why : std_logic_vector(3 downto 0)) is
        begin
            twhy   <= why;
            twleft <= twords;
            give_up(TXR_ABORT);
        end procedure;
    begin
        if rising_edge(clk) then
            if ce = '1' then
                tx_done <= '0';
                if rst = '1' then
                    tstate    <= T_IDLE;
                    gnt_armed <= '0';
                    tcnt      <= 0;
                    tflush    <= (others => '0');
                else
                    -- one packet per grant: a grant counts only after GNT# was seen high
                    if gnt_q = '1' and tx_own = '0' then
                        gnt_armed <= '1';
                    end if;

                    case tstate is
                        when T_IDLE =>
                            if tx_valid = '1' and take_ok = '1' then       -- the header
                                tsh    <= tx_data;
                                twords <= unsigned(tx_data(23 downto 16));
                                tflush <= unsigned(tx_data(23 downto 16));
                                twhy   <= (others => '0');
                                twleft <= (others => '0');
                                tstate <= T_REQ;
                            end if;

                        when T_REQ =>                   -- REQ# low, wait for a fresh grant + idle bus
                            if gnt_armed = '1' and gnt_q = '0'
                               and frame_q = '1' and frame_qq = '1' then
                                tbyte  <= 0;
                                tstate <= T_HDR;
                            end if;

                        when T_HDR =>                   -- tsh(7..0) is on the wire
                            tsh <= x"00" & tsh(31 downto 8);
                            if tbyte = 3 then
                                tcnt   <= 0;
                                tstate <= T_ACC;
                            else
                                tbyte <= tbyte + 1;
                            end if;

                        when T_ACC =>                   -- header sent; wait for the accept
                            if revoked = '1' then
                                abort("0100");
                            elsif rdy_q = '0' then
                                if twords = 0 then
                                    tbyte  <= 0;
                                    tstate <= T_CRC;
                                elsif tx_valid = '1' then
                                    load_word;
                                else
                                    tcnt   <= 0;
                                    tstate <= T_PAUSE;
                                end if;
                            elsif tcnt = T_ACCEPT then
                                give_up(TXR_REFUSED);
                            else
                                tcnt <= tcnt + 1;
                            end if;

                        when T_DATA =>
                            tsh <= x"00" & tsh(31 downto 8);
                            if revoked = '1' then
                                abort("0100");
                            elsif tbyte /= 3 then
                                tbyte <= tbyte + 1;
                            elsif twords = 1 then       -- that was the last word
                                tbyte  <= 0;
                                tstate <= T_CRC;
                            else                        -- word boundary: the flow-control point
                                twords <= twords - 1;
                                if rdy_q = '0' and tx_valid = '1' then
                                    load_word;
                                else
                                    tcnt   <= 0;
                                    tstate <= T_PAUSE;
                                end if;
                            end if;

                        when T_PAUSE =>                 -- VLD# high: receiver or producer not ready
                            if revoked = '1' then
                                abort("0100");
                            elsif rdy_q = '0' and tx_valid = '1' then
                                load_word;
                            elsif tcnt = T_STALL then
                                abort("00" & rdy_q & not tx_valid);
                            else
                                tcnt <= tcnt + 1;
                            end if;

                        when T_CRC =>                   -- crc high byte, then low byte
                            if tbyte = 0 then
                                tbyte <= 1;
                            else
                                tcnt    <= 0;
                                ack_bad <= '0';
                                tstate  <= T_STAT;
                            end if;

                        when T_STAT =>                  -- FRAME# still low, wait for the verdict
                            if tcnt = T_ACKHI and rdy_q = '0' then
                                ack_bad <= '1';         -- "ready" is not "checking the CRC"
                            end if;
                            if tcnt = T_STATUS then
                                if rdy_q = '0' and ack_bad = '0' then
                                    give_up(TXR_OK);
                                else
                                    give_up(TXR_NAK);
                                end if;
                            else
                                tcnt <= tcnt + 1;
                            end if;

                        when T_END =>                   -- FRAME#, VLD# driven high for one cycle
                            tstate <= T_REL;

                        when T_REL =>                   -- released
                            if tflush = 0 then
                                tstate <= T_DONE;
                            else
                                tstate <= T_FLUSH;
                            end if;

                        when T_FLUSH =>                 -- swallow the rest of a failed packet
                            if tx_valid = '1' and take_ok = '1' then
                                tflush <= tflush - 1;
                                if tflush = 1 then
                                    tstate <= T_DONE;
                                end if;
                            end if;

                        when T_DONE =>
                            tx_done   <= '1';
                            tx_result <= tres;
                            tx_why    <= twhy;
                            tx_wleft  <= std_logic_vector(twleft);
                            gnt_armed <= '0';
                            tstate    <= T_IDLE;
                    end case;

                    -- software gave up on this packet
                    if tx_cancel = '1' then
                        tflush <= (others => '0');
                        case tstate is
                            when T_IDLE | T_DONE | T_END | T_REL =>
                                null;                   -- nothing to stop, or already stopping
                            when T_REQ | T_FLUSH =>
                                tres   <= TXR_ABORT;
                                twhy   <= "1000";
                                twleft <= twords;
                                tstate <= T_DONE;
                            when others =>              -- on the bus: end the packet properly
                                abort("1000");
                        end case;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------ receive
    rx_q_valid <= '1' when rstate = R_HDR and rbyte = 3 else '0';
    rx_q_src   <= ksrc;                                  -- right for every knock
    rx_q_chan  <= rhdr(15 downto 8);                     -- stale when refused for being busy
    rx_q_len   <= rhdr(23 downto 16);
    rx_hdr     <= rhdr;
    rx_valid   <= hold_full;
    rx_data    <= hold_data;

    rx : process (clk)
        variable hfull : std_logic;
        variable sfull : std_logic;
        variable w     : std_logic_vector(31 downto 0);

        procedure drop_packet is            -- sender aborted / vanished / took too long
        begin
            hfull := '0';
            sfull := '0';
            pend_done  <= '1';
            pend_ok    <= '0';
            ev_rxabort <= '1';
            rstate     <= R_REL;
        end procedure;
    begin
        if rising_edge(clk) then
            if ce = '1' then
                rx_sop <= '0'; rx_done <= '0'; knock <= '0';
                ev_crc <= '0'; ev_rxabort <= '0'; ev_overrun <= '0';
                if rst = '1' then
                    rstate <= R_IDLE;
                    rsh_full <= '0'; hold_full <= '0';
                    pend_done <= '0'; rdy_own <= '0';
                    seen_idle <= '0'; rcnt <= 0;
                else
                    hfull := hold_full;
                    sfull := rsh_full;
                    if frame_q = '1' then
                        seen_idle <= '1';
                    end if;

                    -- consumer takes the held word
                    if hold_full = '1' and rx_ready = '1' then
                        hfull := '0';
                    end if;
                    -- a completed word waiting in the shifter moves up
                    if rsh_full = '1' and hfull = '0' then
                        hold_data <= rsh;
                        hfull := '1';
                        sfull := '0';
                    end if;

                    case rstate is
                        when R_IDLE =>
                            if rx_take = '1' then
                                rbyte <= 1;
                                if bd_q(7 downto 4) /= MY_ID then
                                    rstate <= R_SKIP;
                                elsif rx_free = '1' and hold_full = '0' and rsh_full = '0'
                                      and pend_done = '0' then
                                    ksrc <= bd_q(3 downto 0);
                                    rhdr(7 downto 0) <= bd_q;
                                    rstate <= R_HDR;
                                else                    -- still busy with the previous packet
                                    ksrc   <= bd_q(3 downto 0);
                                    knock  <= '1';
                                    rstate <= R_SKIP;
                                end if;
                            end if;

                        when R_HDR =>
                            if frame_q = '1' then
                                rstate <= R_IDLE;
                            elsif bv_s = '1' then
                                case rbyte is
                                    when 1 =>
                                        rhdr(15 downto 8) <= bd_q;  rbyte <= 2;
                                    when 2 =>
                                        rhdr(23 downto 16) <= bd_q; rbyte <= 3;
                                    when others =>
                                        rhdr(31 downto 24) <= bd_q;
                                        if rx_q_ok = '1' then
                                            rx_sop  <= '1';
                                            rwords  <= unsigned(rhdr(23 downto 16));
                                            rbad    <= '0';
                                            verdict <= '0';
                                            rcnt    <= 0;
                                            rbyte   <= 0;
                                            crc_hi  <= '0';
                                            rdy_own <= '1';
                                            if rhdr(23 downto 16) = x"00" then
                                                rstate <= R_CRC;
                                            else
                                                rstate <= R_DATA;
                                            end if;
                                        else
                                            knock  <= '1';
                                            rstate <= R_SKIP;
                                        end if;
                                end case;
                            end if;

                        when R_SKIP =>                  -- not for us, or refused
                            if frame_q = '1' then
                                rstate <= R_IDLE;
                            end if;

                        when R_DATA =>
                            if frame_q = '1' or rcnt = RX_LIMIT then
                                drop_packet;
                            elsif bv_s = '1' then
                                rcnt <= 0;
                                if sfull = '1' then     -- no room: the sender broke the rule
                                    rbad <= '1';
                                    ev_overrun <= '1';
                                else
                                    w := bd_q & rsh(31 downto 8);
                                    if rbyte = 3 then
                                        rbyte <= 0;
                                        if hfull = '0' then
                                            hold_data <= w;
                                            hfull := '1';
                                        else
                                            rsh   <= w;
                                            sfull := '1';
                                        end if;
                                        rwords <= rwords - 1;
                                        if rwords = 1 then
                                            crc_hi <= '1';
                                            rstate <= R_CRC;
                                        end if;
                                    else
                                        rsh   <= w;
                                        rbyte <= rbyte + 1;
                                    end if;
                                end if;
                            else
                                rcnt <= rcnt + 1;
                            end if;

                        when R_CRC =>                   -- two CRC bytes go into the CRC unit
                            if frame_q = '1' or rcnt = RX_LIMIT then
                                drop_packet;
                            elsif bv_s = '1' then
                                rcnt   <= 0;
                                crc_hi <= '1';
                                if rbyte = 0 then
                                    rbyte <= 1;
                                else
                                    rstate <= R_CHK;
                                end if;
                            else
                                rcnt <= rcnt + 1;
                            end if;

                        when R_CHK =>                   -- ... which must now read zero
                            if rcnt = 0 then
                                if crc = x"0000" and rbad = '0' then
                                    verdict <= '1';
                                    pend_ok <= '1';
                                else
                                    verdict <= '0';
                                    pend_ok <= '0';
                                    ev_crc  <= '1';
                                    hfull := '0';       -- nothing of a bad packet survives
                                    sfull := '0';
                                end if;
                                pend_done <= '1';
                            end if;
                            if rcnt = 2 then            -- RDY# has been high long enough
                                rcnt   <= 0;
                                rstate <= R_STAT;
                            else
                                rcnt <= rcnt + 1;
                            end if;

                        when R_STAT =>                  -- RDY# carries the verdict
                            if frame_q = '1' or rcnt = RX_LIMIT then
                                rstate <= R_REL;
                            else
                                rcnt <= rcnt + 1;
                            end if;

                        when R_REL =>                   -- RDY# driven high for one cycle
                            rdy_own <= '0';
                            rcnt    <= 0;
                            rstate  <= R_IDLE;
                    end case;

                    -- end-of-packet report, only after every word has been handed over
                    if pend_done = '1' and hfull = '0' and sfull = '0' then
                        rx_done   <= '1';
                        rx_ok     <= pend_ok;
                        pend_done <= '0';
                    end if;

                    hold_full <= hfull;
                    rsh_full  <= sfull;
                end if;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------ pins
    p_bd <= crc(15 downto 8) when tstate = T_CRC and tbyte = 0 else
            crc(7 downto 0)  when tstate = T_CRC else
            tsh(7 downto 0);
    p_own   <= '1' when tx_own = '1' and tstate /= T_REL and rst = '0' else '0';
    p_frame <= '0' when tx_own = '1' and tstate /= T_END and tstate /= T_REL else '1';
    p_vld   <= '0' when tstate = T_HDR or tstate = T_DATA or tstate = T_CRC else '1';
    p_req   <= '0' when tstate = T_REQ and rst = '0' else '1';
    p_rdy_oe <= rdy_own and not rst;
    -- high = "finish this word, then wait". A word the consumer is taking right now
    -- does not count, so a consumer that is always ready never makes RDY# move.
    p_rdy   <= '1'                          when rstate = R_CHK or (rstate = R_CRC and crc_hi = '1') else
               (hold_full and not rx_ready) when rstate = R_DATA or rstate = R_CRC else
               not verdict                  when rstate = R_STAT else
               '1';

    gen_dual : if not SYNC2X generate
        process (clk)
        begin
            if falling_edge(clk) then
                bd_o <= p_bd; own_oe <= p_own; frame_o <= p_frame; vld_o <= p_vld;
                req_o <= p_req; rdy_o <= p_rdy; rdy_oe <= p_rdy_oe;
            end if;
        end process;
    end generate;

    gen_2x : if SYNC2X generate
        process (clk)
        begin
            if rising_edge(clk) then
                if ce_f = '1' then
                    bd_o <= p_bd; own_oe <= p_own; frame_o <= p_frame; vld_o <= p_vld;
                    req_o <= p_req; rdy_o <= p_rdy; rdy_oe <= p_rdy_oe;
                end if;
            end if;
        end process;
    end generate;

    dbg_tstate <= std_logic_vector(to_unsigned(tstate_t'pos(tstate), 4));
    dbg_rstate <= std_logic_vector(to_unsigned(rstate_t'pos(rstate), 3));
end rtl;
