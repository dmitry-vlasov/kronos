-- kbus_regs -- the "communication module" of doc/BUS.md section 8: what a CPU sees
-- of the bus. One register map for every node, so one driver serves them all;
-- the generics only change how much hardware stands behind it.
--
--   TX_BUF_AW = 0   transmit unbuffered: a CPU write of a header or payload word
--                   is HELD until the engine has put it on the wire, so a WMV
--                   paces the bus (the host today). A failed packet is retried
--                   by software.
--   TX_BUF_AW = n   a 2**n-word packet buffer: CPU writes never wait, and the
--                   hardware retries a refused / NAKed / aborted packet with
--                   back-off (16, 32 .. 4096 cycles) up to TX_TRIES times.
--   RX_BUF_AW = 0   receive unbuffered (rendezvous): ARM is one-shot, RX_PKT
--                   rises when a packet is ACCEPTED, the CPU reads the words as
--                   they arrive (a read waits for its word) and must then look
--                   at RX_DONE / RX_OK for the verdict.
--   RX_BUF_AW = n   a whole packet is received and checked first; RX_PKT, RX_DONE
--                   and RX_OK rise together, bad packets never surface, reads
--                   never wait. ARM is a level.
--   ASYNC           the CPU clock is unrelated to the bus clock (a card). Needs
--                   both buffers: only whole packets and single toggles cross.
--
-- A driver written for the unbuffered case works on every node:
--   send     wait TX_BUSY=0; write TXHDR; write LEN words to the window; wait
--            TX_DONE; read TX_RESULT; write ACK.0 -- CANCEL if it never comes.
--   receive  (on KNOCK, if unbuffered: set ARM and wait for RX_PKT) read RXHDR;
--            read LEN words from the window; wait RX_DONE; use them only if
--            RX_OK; write ACK.1; set ARM again.
--
-- Registers (adr, win = '0'); the data window is win = '1', any address:
--   0 ID      r   3:0 node, 4 tx buffered, 5 rx buffered, 6 bus master, 7 async, 15:8 version
--                 (1; 2 since TXABT)
--   1 STAT    r   0 TX_BUSY, 1 TX_DONE, 3:2 TX_RESULT (kbus_pkg TXR_*), 4 RX_PKT,
--                 5 RX_VALID (a word can be read without waiting), 6 RX_DONE, 7 RX_OK,
--                 8 KNOCK, 9 ARM, 10 MISUSE, 15:12 attempts used, 23:16 words left to read
--   2 CTL     rw  0 IE_TX, 1 IE_RX, 2 IE_KNOCK, 3 ARM, 4 CANCEL (write 1, self-clearing)
--   3 ACK     w   write 1 to clear: 0 TX_DONE, 1 RX_PKT (frees the receiver), 2 KNOCK, 3 MISUSE
--   4 CHMASK  rw  bit i opens channels 16i .. 16i+15 for reception
--   5 KNOCK   r   3:0 source and 15:8 channel of the last refused header, 31:16 bitmap by source
--   6 TXHDR   w   the header word: starts a packet
--   7 RXHDR   r   header of the packet being / having been received
--   8 ERRCNT  rw  7:0 CRC errors, 15:8 aborted receptions, 23:16 failed transmissions,
--                 31:24 overruns; saturating, any write clears
--   9 TXABT   r   why the transmitter ABORTED since the last TXHDR (OR over the
--                 hardware tries): 0 no word from the producer, 1 the receiver held
--                 RDY#, 2 the grant was withdrawn, 3 cancelled; 15:8 payload words
--                 still unsent at the last abort; 19:16 aborts (saturating)
-- MISUSE = the driver did something the hardware refused to pass on: TXHDR while
-- busy, a window write beyond LEN, a window read with nothing to read, or an
-- access that waited longer than 2**15 CPU cycles.
--
-- HARDWARE-SERVED CHANNELS (HW_CHANS, bit i = channel i, receive buffer only;
-- GPU.md 7, 2026-11-23): a good packet on one of them never raises RX_PKT and
-- never interrupts -- the CPU cannot even see it. It surfaces on hw_pkt with its
-- header on hw_hdr; the consumer reads its words out of the receive buffer
-- through hw_raddr / hw_q (the buffer's own latency, RD_LAT) and frees the
-- buffer with one hw_free pulse. The default mask is empty: the host is unchanged.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_pkg.all;

entity kbus_regs is
    generic (
        NODE_ID   : natural range 0 to 14 := 0;
        MASTER    : boolean := false;
        TX_BUF_AW : natural := 0;
        RX_BUF_AW : natural := 0;
        ASYNC     : boolean := false;
        RD_LAT    : natural range 1 to 2 := 1;
        TX_TRIES  : natural range 1 to 15 := 8;
        CNT_W     : natural range 1 to 8 := 8;
        KNOCK_MAP : boolean := true;          -- the bitmap of who knocked
        KNOCK_INFO : boolean := true;         -- source and channel of the last knock
        HW_CHANS  : std_logic_vector(15 downto 0) := (others => '0'));   -- channels 0..15 served by hardware
    port (
        -- CPU side: a Wishbone-classic slave; stb stays up until ack
        cclk  : in  std_logic;
        crst  : in  std_logic;
        stb   : in  std_logic;
        we    : in  std_logic;
        win   : in  std_logic;
        adr   : in  std_logic_vector(3 downto 0);
        dat_i : in  std_logic_vector(31 downto 0);
        dat_o : out std_logic_vector(31 downto 0);
        ack   : out std_logic;
        irq   : out std_logic;
        -- the hardware consumer's side (HW_CHANS)
        hw_pkt   : out std_logic;
        hw_hdr   : out std_logic_vector(31 downto 0);
        hw_raddr : in  std_logic_vector(7 downto 0) := (others => '0');
        hw_q     : out std_logic_vector(31 downto 0);
        hw_free  : in  std_logic := '0';
        -- engine side (bce = the engine's ce_r; bclk = cclk unless ASYNC)
        bclk  : in  std_logic;
        bce   : in  std_logic;
        brst  : in  std_logic;
        tx_valid  : out std_logic;
        tx_data   : out std_logic_vector(31 downto 0);
        tx_ready  : in  std_logic;
        tx_cancel : out std_logic;
        tx_idle   : in  std_logic;
        tx_done   : in  std_logic;
        tx_result : in  std_logic_vector(1 downto 0);
        tx_why    : in  std_logic_vector(3 downto 0) := (others => '0');
        tx_wleft  : in  std_logic_vector(7 downto 0) := (others => '0');
        rx_q_src  : in  std_logic_vector(3 downto 0);
        rx_q_chan : in  std_logic_vector(7 downto 0);
        rx_q_len  : in  std_logic_vector(7 downto 0);
        rx_q_ok   : out std_logic;
        rx_free   : out std_logic;
        rx_sop    : in  std_logic;
        rx_hdr    : in  std_logic_vector(31 downto 0);
        rx_valid  : in  std_logic;
        rx_data   : in  std_logic_vector(31 downto 0);
        rx_ready  : out std_logic;
        rx_done   : in  std_logic;
        rx_ok     : in  std_logic;
        knock     : in  std_logic;
        ev_crc     : in std_logic;
        ev_rxabort : in std_logic;
        ev_overrun : in std_logic);
end kbus_regs;

architecture rtl of kbus_regs is
    constant TXBUF : boolean := TX_BUF_AW > 0;
    constant RXBUF : boolean := RX_BUF_AW > 0;
    function at_least_1(n : natural) return positive is
    begin
        if n = 0 then return 1; else return n; end if;
    end function;
    constant TXAW  : positive := at_least_1(TX_BUF_AW);      -- address widths of the buffers
    constant RXAW  : positive := at_least_1(RX_BUF_AW);      -- (1 when there is none)

    function b2s(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

    function bump(c : unsigned) return unsigned is         -- saturating counter
    begin
        if c = (c'range => '1') then return c; else return c + 1; end if;
    end function;

    subtype cnt_t is unsigned(CNT_W - 1 downto 0);

    -- ---- CPU side
    signal ack_r   : std_logic := '0';
    signal dat_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal ie_tx, ie_rx, ie_knock, arm : std_logic := '0';
    signal chmask  : std_logic_vector(15 downto 0) := (others => '0');
    signal tx_busy, tx_done_f, tx_kicked : std_logic := '0';
    signal tx_res  : std_logic_vector(1 downto 0) := "00";
    signal tx_att  : unsigned(3 downto 0) := (others => '0');
    signal tx_left : unsigned(7 downto 0) := (others => '0');
    signal abt_why : std_logic_vector(3 downto 0) := (others => '0');
    signal abt_left: std_logic_vector(7 downto 0) := (others => '0');
    signal abt_n   : unsigned(3 downto 0) := (others => '0');
    signal rx_pkt, rx_done_f, rx_ok_f : std_logic := '0';
    signal rx_left : unsigned(7 downto 0) := (others => '0');
    signal knock_f, misuse : std_logic := '0';
    signal kmap : std_logic_vector(15 downto 0) := (others => '0');
    signal stall   : unsigned(14 downto 0) := (others => '0');
    signal c_crc, c_abort, c_txfail, c_over : cnt_t := (others => '0');
    signal cancel_lvl : std_logic := '0';                  -- unbuffered transmit only
    signal twp     : unsigned(TXAW - 1 downto 0) := (others => '0');
    signal rrp     : unsigned(RXAW - 1 downto 0) := (others => '0');
    signal rr_addr : unsigned(RXAW - 1 downto 0);            -- the buffer's read address: the CPU's or the consumer's
    signal hw_pkt_r, is_hw : std_logic := '0';
    signal rdc     : integer range 0 to 3 := 0;

    signal cyc, want_hdr, want_pay, want_pop, size_ok : std_logic;
    signal tx_took, rx_got : std_logic;
    signal rx_got_data : std_logic_vector(31 downto 0);
    signal rxhdr_c : std_logic_vector(31 downto 0);

    -- toggles, CPU -> bus and bus -> CPU
    signal go_t, cancel_t, free_t : std_logic := '0';
    signal c2b_d, c2b_q : std_logic_vector(3 downto 0);
    signal knock_t, crc_t, abort_t, over_t, fin_t, avail_t : std_logic := '0';
    signal b2c_d, b2c_q, b2c_p : std_logic_vector(5 downto 0) := (others => '0');

    -- ---- bus side
    signal go_b, cancel_b, free_b, arm_b : std_logic;
    signal go_p, cancel_p, free_p : std_logic := '0';
    signal knock_src_b : std_logic_vector(3 downto 0) := (others => '0');
    signal knock_chan_b : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_res_b : std_logic_vector(1 downto 0) := "00";
    signal abt_why_b : std_logic_vector(3 downto 0) := (others => '0');
    signal abt_left_b: std_logic_vector(7 downto 0) := (others => '0');
    signal abt_n_b   : unsigned(3 downto 0) := (others => '0');
    signal tx_att_b : unsigned(3 downto 0) := (others => '0');
    signal rxb_hdr  : std_logic_vector(31 downto 0) := (others => '0');
    signal rxb_busy : std_logic := '0';
    signal rx_blocked, chan_open, len_fits : std_logic;

    type bs_t is (B_IDLE, B_FETCH, B_PUSH, B_WAITDONE, B_BACKOFF, B_CANCEL);
    signal bs     : bs_t := B_IDLE;
    signal rp     : unsigned(8 downto 0) := (others => '0');
    signal ra     : unsigned(TXAW - 1 downto 0) := (others => '0');
    signal last   : unsigned(7 downto 0) := (others => '0');
    signal qcnt   : integer range 0 to 2 := 0;
    signal tries  : unsigned(3 downto 0) := (others => '0');
    signal boff   : unsigned(12 downto 0) := (others => '0');
    signal txv    : std_logic := '0';
    signal txd    : std_logic_vector(31 downto 0) := (others => '0');
    signal tcan   : std_logic := '0';
    signal wp     : unsigned(RXAW - 1 downto 0) := (others => '0');

    signal tram_we, rram_we : std_logic;
    signal tram_wa : unsigned(TXAW - 1 downto 0);
    signal tram_q, rram_q : std_logic_vector(31 downto 0);
begin
    assert not ASYNC or (TXBUF and RXBUF)
        report "kbus_regs: ASYNC needs both packet buffers" severity failure;

    -- ================================================================ crossings
    c2b_d <= arm & free_t & cancel_t & go_t;
    b2c_d <= avail_t & fin_t & over_t & abort_t & crc_t & knock_t;
    s_c2b : entity work.kbus_sync generic map (W => 4, ASYNC => ASYNC)
                                  port map (clk => bclk, d => c2b_d, q => c2b_q);
    s_b2c : entity work.kbus_sync generic map (W => 6, ASYNC => ASYNC)
                                  port map (clk => cclk, d => b2c_d, q => b2c_q);
    go_b <= c2b_q(0); cancel_b <= c2b_q(1); free_b <= c2b_q(2); arm_b <= c2b_q(3);

    -- ================================================================ CPU side
    cyc      <= stb and not ack_r;
    size_ok  <= '1' when not TXBUF or unsigned(dat_i(23 downto 16)) < 2 ** TXAW else '0';
    want_hdr <= cyc and we and not win and b2s(adr = x"6") and not tx_busy and size_ok;
    want_pay <= cyc and we and win and tx_busy and b2s(tx_left /= 0) and not tx_kicked;
    want_pop <= cyc and not we and win and rx_pkt and b2s(rx_left /= 0);

    -- transmit: a word is consumed ...
    tx_took <= (want_hdr or want_pay) when TXBUF                        -- ... into the buffer, at once
               else (want_hdr or want_pay) and bce and tx_ready;        -- ... by the engine, when it can
    -- receive: a word is there ...
    rx_got  <= want_pop and b2s(rdc = RD_LAT) when RXBUF                -- ... after the RAM's latency
               else want_pop and bce and rx_valid;                      -- ... when the engine has one
    rx_got_data <= rram_q when RXBUF else rx_data;
    rxhdr_c     <= rxb_hdr when RXBUF else rx_hdr;

    ack   <= ack_r;
    dat_o <= dat_r;
    irq   <= (ie_tx and tx_done_f) or (ie_rx and rx_pkt) or (ie_knock and knock_f);
    -- the hardware-served channels: the waiting packet's header says where it goes
    is_hw  <= '1' when RXBUF and rxb_hdr(15 downto 12) = "0000"
                       and HW_CHANS(to_integer(unsigned(rxb_hdr(11 downto 8)))) = '1' else '0';
    hw_pkt <= hw_pkt_r;
    hw_hdr <= rxb_hdr;
    hw_q   <= rram_q;
    rr_addr <= resize(unsigned(hw_raddr), RXAW) when hw_pkt_r = '1' else rrp;

    cpu : process (cclk)
        variable ev : std_logic_vector(5 downto 0);
        variable done : boolean;
    begin
        if rising_edge(cclk) then
            ack_r <= '0';
            if crst = '1' then
                ie_tx <= '0'; ie_rx <= '0'; ie_knock <= '0'; arm <= '0';
                chmask <= (others => '0');
                tx_busy <= '0'; tx_done_f <= '0'; tx_kicked <= '0'; tx_left <= (others => '0');
                abt_why <= (others => '0'); abt_left <= (others => '0'); abt_n <= (others => '0');
                rx_pkt <= '0'; rx_done_f <= '0'; rx_ok_f <= '0'; rx_left <= (others => '0');
                hw_pkt_r <= '0';
                knock_f <= '0'; misuse <= '0'; kmap <= (others => '0');
                c_crc <= (others => '0'); c_abort <= (others => '0');
                c_txfail <= (others => '0'); c_over <= (others => '0');
                cancel_lvl <= '0'; stall <= (others => '0'); rdc <= 0;
                b2c_p <= b2c_q;
            else
                -- ---------------------------------------------- events from the bus side
                ev := b2c_q xor b2c_p;
                b2c_p <= b2c_q;
                if ev(0) = '1' then
                    knock_f <= '1';
                    if KNOCK_MAP and KNOCK_INFO then
                        kmap(to_integer(unsigned(knock_src_b))) <= '1';
                    end if;
                end if;
                if ev(1) = '1' then c_crc   <= bump(c_crc);   end if;
                if ev(2) = '1' then c_abort <= bump(c_abort); end if;
                if ev(3) = '1' then c_over  <= bump(c_over);  end if;
                if TXBUF and ev(4) = '1' then                   -- the streamer is finished
                    tx_busy <= '0'; tx_kicked <= '0'; tx_done_f <= '1';
                    tx_res <= tx_res_b; tx_att <= tx_att_b;
                    abt_why <= abt_why_b; abt_left <= abt_left_b; abt_n <= abt_n_b;
                    if tx_res_b /= TXR_OK then c_txfail <= bump(c_txfail); end if;
                end if;
                if RXBUF and ev(5) = '1' then                   -- a whole good packet is waiting
                    if is_hw = '1' then
                        hw_pkt_r <= '1';                        -- ... for the hardware consumer
                    else
                        rx_pkt <= '1'; rx_done_f <= '1'; rx_ok_f <= '1';
                        rx_left <= unsigned(rxb_hdr(23 downto 16));
                        rrp <= (others => '0');
                    end if;
                end if;
                if RXBUF and hw_free = '1' and hw_pkt_r = '1' then   -- the consumer is done with it
                    hw_pkt_r <= '0'; free_t <= not free_t;
                end if;

                -- ---------------------------------------------- unbuffered: the engine directly
                if not TXBUF and bce = '1' then
                    if tx_done = '1' then
                        if tx_busy = '1' then
                            tx_busy <= '0'; tx_done_f <= '1'; tx_res <= tx_result;
                            tx_att <= to_unsigned(1, 4); tx_left <= (others => '0');
                            if tx_result /= TXR_OK then c_txfail <= bump(c_txfail); end if;
                            if tx_result = TXR_ABORT then
                                abt_why <= abt_why or tx_why; abt_left <= tx_wleft;
                                if abt_n /= 15 then abt_n <= abt_n + 1; end if;
                            end if;
                        end if;
                        cancel_lvl <= '0';
                    elsif tx_idle = '1' then
                        cancel_lvl <= '0';
                    end if;
                end if;
                if not RXBUF and bce = '1' then
                    if rx_sop = '1' then
                        rx_pkt <= '1'; rx_done_f <= '0'; rx_ok_f <= '0';
                        rx_left <= unsigned(rx_hdr(23 downto 16));
                        arm <= '0';                             -- one packet per ARM
                    end if;
                    if rx_done = '1' then
                        rx_done_f <= '1'; rx_ok_f <= rx_ok;
                    end if;
                end if;

                -- ---------------------------------------------- the CPU's access
                if want_pop = '1' and RXBUF and rdc /= RD_LAT then
                    rdc <= rdc + 1;
                end if;
                if cyc = '0' then
                    stall <= (others => '0');
                    rdc   <= 0;
                else
                    stall <= stall + 1;
                    done  := false;
                    if we = '1' and win = '0' then              -- register write
                        done := true;
                        case adr is
                            when x"2" =>
                                ie_tx <= dat_i(0); ie_rx <= dat_i(1); ie_knock <= dat_i(2);
                                arm <= dat_i(3);
                                if dat_i(4) = '1' and tx_busy = '1' then
                                    tx_left <= (others => '0');
                                    if not TXBUF then
                                        cancel_lvl <= '1';
                                    elsif tx_kicked = '1' then
                                        cancel_t <= not cancel_t;
                                    else                        -- still filling the buffer
                                        tx_busy <= '0'; tx_done_f <= '1'; tx_res <= TXR_ABORT;
                                        tx_att <= (others => '0');
                                    end if;
                                end if;
                            when x"3" =>
                                if dat_i(0) = '1' then tx_done_f <= '0'; end if;
                                if dat_i(1) = '1' and rx_pkt = '1' then
                                    rx_pkt <= '0'; rx_done_f <= '0'; rx_ok_f <= '0';
                                    rx_left <= (others => '0');
                                    if RXBUF then free_t <= not free_t; end if;
                                end if;
                                if dat_i(2) = '1' then
                                    knock_f <= '0'; kmap <= (others => '0');
                                end if;
                                if dat_i(3) = '1' then misuse <= '0'; end if;
                            when x"4" =>
                                chmask <= dat_i(15 downto 0);
                            when x"6" =>
                                if want_hdr = '0' then
                                    misuse <= '1';              -- busy, or too long for the buffer
                                elsif tx_took = '1' then
                                    tx_busy <= '1'; tx_done_f <= '0';
                                    tx_left <= unsigned(dat_i(23 downto 16));
                                    abt_why <= (others => '0'); abt_left <= (others => '0');
                                    abt_n <= (others => '0');
                                    twp <= to_unsigned(1, TXAW);
                                    if TXBUF and dat_i(23 downto 16) = x"00" then
                                        tx_kicked <= '1'; go_t <= not go_t;
                                    end if;
                                else
                                    done := false;              -- held until the engine takes it
                                end if;
                            when x"8" =>
                                c_crc <= (others => '0'); c_abort <= (others => '0');
                                c_txfail <= (others => '0'); c_over <= (others => '0');
                            when others => null;
                        end case;
                    elsif we = '1' then                         -- window write: a payload word
                        if want_pay = '0' then
                            misuse <= '1'; done := true;
                        elsif tx_took = '1' then
                            tx_left <= tx_left - 1;
                            twp <= twp + 1;
                            if TXBUF and tx_left = 1 then
                                tx_kicked <= '1'; go_t <= not go_t;
                            end if;
                            done := true;
                        end if;
                    elsif win = '1' then                        -- window read: a payload word
                        dat_r <= (others => '0');
                        if want_pop = '0' then
                            misuse <= '1'; done := true;
                        elsif rx_got = '1' then
                            dat_r <= rx_got_data;
                            rx_left <= rx_left - 1;
                            rrp <= rrp + 1;
                            done := true;
                        elsif not RXBUF and rx_done_f = '1' and rx_valid = '0' then
                            done := true;                       -- the packet died; zeros
                        end if;
                    else                                        -- register read
                        done := true;
                        dat_r <= (others => '0');
                        case adr is
                            when x"0" =>
                                dat_r(3 downto 0) <= std_logic_vector(to_unsigned(NODE_ID, 4));
                                dat_r(4) <= b2s(TXBUF); dat_r(5) <= b2s(RXBUF);
                                dat_r(6) <= b2s(MASTER); dat_r(7) <= b2s(ASYNC);
                                dat_r(15 downto 8) <= x"02";   -- 2: TXABT exists
                            when x"1" =>
                                dat_r(0) <= tx_busy; dat_r(1) <= tx_done_f;
                                dat_r(3 downto 2) <= tx_res;
                                dat_r(4) <= rx_pkt;
                                dat_r(5) <= rx_pkt and b2s(rx_left /= 0) and (b2s(RXBUF) or rx_valid);
                                dat_r(6) <= rx_done_f; dat_r(7) <= rx_ok_f;
                                dat_r(8) <= knock_f; dat_r(9) <= arm; dat_r(10) <= misuse;
                                dat_r(15 downto 12) <= std_logic_vector(tx_att);
                                dat_r(23 downto 16) <= std_logic_vector(rx_left);
                            when x"2" =>
                                dat_r(3 downto 0) <= arm & ie_knock & ie_rx & ie_tx;
                            when x"4" =>
                                dat_r(15 downto 0) <= chmask;
                            when x"5" =>
                                dat_r(3 downto 0)  <= knock_src_b;
                                dat_r(15 downto 8) <= knock_chan_b;
                                dat_r(31 downto 16) <= kmap;
                            when x"7" =>
                                dat_r <= rxhdr_c;
                            when x"8" =>
                                dat_r(CNT_W - 1 downto 0)       <= std_logic_vector(c_crc);
                                dat_r(CNT_W + 7 downto 8)       <= std_logic_vector(c_abort);
                                dat_r(CNT_W + 15 downto 16)     <= std_logic_vector(c_txfail);
                                dat_r(CNT_W + 23 downto 24)     <= std_logic_vector(c_over);
                            when x"9" =>
                                dat_r(3 downto 0)   <= abt_why;
                                dat_r(15 downto 8)  <= abt_left;
                                dat_r(19 downto 16) <= std_logic_vector(abt_n);
                            when others => null;
                        end case;
                    end if;
                    if not done and stall = (stall'range => '1') then
                        misuse <= '1';                          -- waited too long: let the CPU go
                        done := true;
                    end if;
                    if done then
                        ack_r <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- ================================================================ bus side
    chan_open  <= chmask(to_integer(unsigned(rx_q_chan(7 downto 4))));
    len_fits   <= '1' when not RXBUF or unsigned(rx_q_len) <= 2 ** RXAW - 1
                           or RX_BUF_AW >= 8 else '0';
    rx_blocked <= rxb_busy when RXBUF else rx_pkt;
    rx_q_ok    <= arm_b and chan_open and len_fits and not rx_blocked;
    rx_free    <= not rx_blocked;

    -- knocks and error events become toggles; who knocked is latched beside them
    process (bclk)
    begin
        if rising_edge(bclk) then
            if bce = '1' then
                if knock = '1' then
                    knock_t <= not knock_t;
                    if KNOCK_INFO then
                        knock_src_b  <= rx_q_src;
                        knock_chan_b <= rx_q_chan;
                    end if;
                end if;
                if ev_crc = '1'     then crc_t   <= not crc_t;   end if;
                if ev_rxabort = '1' then abort_t <= not abort_t; end if;
                if ev_overrun = '1' then over_t  <= not over_t;  end if;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------- transmit
    gen_tx_unbuf : if not TXBUF generate
        tx_valid  <= want_hdr or want_pay;
        tx_data   <= dat_i;
        tx_cancel <= cancel_lvl;
        tram_q    <= (others => '0');
    end generate;

    gen_tx_buf : if TXBUF generate
        tram_we <= tx_took;
        tram_wa <= (others => '0') when want_hdr = '1' else twp;
        tram : entity work.kbus_dpram
            generic map (AW => TXAW, RD_LAT => RD_LAT)
            port map (wclk => cclk, we => tram_we, waddr => tram_wa, wdata => dat_i,
                      rclk => bclk, raddr => ra, rdata => tram_q);
        tx_valid  <= txv;
        tx_data   <= txd;
        tx_cancel <= tcan;

        -- the streamer: header + LEN words out of the buffer, again after a failure
        process (bclk)
            variable b : unsigned(12 downto 0);
        begin
            if rising_edge(bclk) then
                if brst = '1' then
                    bs <= B_IDLE; txv <= '0'; tcan <= '0';
                    go_p <= go_b; cancel_p <= cancel_b;
                elsif bce = '1' then
                    go_p <= go_b; cancel_p <= cancel_b;
                    if qcnt /= 0 then
                        qcnt <= qcnt - 1;
                    end if;
                    case bs is
                        when B_IDLE =>
                            if go_b /= go_p then
                                tries <= (others => '0');
                                abt_why_b <= (others => '0'); abt_left_b <= (others => '0');
                                abt_n_b <= (others => '0');
                                rp <= (others => '0'); ra <= (others => '0');
                                qcnt <= RD_LAT;
                                bs <= B_FETCH;
                            end if;
                        when B_FETCH =>                         -- wait for the RAM, then offer
                            if qcnt = 0 then
                                txd <= tram_q; txv <= '1';
                                if rp = 0 then
                                    last <= unsigned(tram_q(23 downto 16));
                                end if;
                                ra <= ra + 1; qcnt <= RD_LAT;   -- fetch the next one meanwhile
                                bs <= B_PUSH;
                            end if;
                        when B_PUSH =>
                            if tx_ready = '1' then              -- taken
                                if rp = resize(last, 9) then
                                    txv <= '0';
                                    bs  <= B_WAITDONE;
                                else
                                    rp <= rp + 1;
                                    if qcnt = 0 then
                                        txd <= tram_q;
                                        ra <= ra + 1; qcnt <= RD_LAT;
                                    else
                                        txv <= '0';
                                        bs  <= B_FETCH;
                                    end if;
                                end if;
                            end if;
                        when B_WAITDONE =>
                            if tx_done = '1' and tx_result = TXR_ABORT then
                                abt_why_b <= abt_why_b or tx_why; abt_left_b <= tx_wleft;
                                if abt_n_b /= 15 then abt_n_b <= abt_n_b + 1; end if;
                            end if;
                            if tx_done = '1' then
                                if tx_result = TXR_OK or tries = TX_TRIES - 1 then
                                    tx_res_b <= tx_result; tx_att_b <= tries + 1;
                                    fin_t <= not fin_t;
                                    bs <= B_IDLE;
                                else
                                    b := shift_left(to_unsigned(16, 13), to_integer(tries));
                                    if tries > 7 then
                                        b := to_unsigned(4096, 13);
                                    end if;
                                    boff  <= b;
                                    tries <= tries + 1;
                                    bs <= B_BACKOFF;
                                end if;
                            end if;
                        when B_BACKOFF =>
                            if boff = 0 then
                                rp <= (others => '0'); ra <= (others => '0');
                                qcnt <= RD_LAT;
                                bs <= B_FETCH;
                            else
                                boff <= boff - 1;
                            end if;
                        when B_CANCEL =>                        -- wait until the engine has let go
                            if tx_done = '1' or tx_idle = '1' then
                                tcan <= '0';
                                tx_res_b <= TXR_ABORT; tx_att_b <= tries + 1;
                                fin_t <= not fin_t;
                                bs <= B_IDLE;
                            end if;
                    end case;
                    if cancel_b /= cancel_p and bs /= B_IDLE and bs /= B_CANCEL then
                        txv <= '0'; tcan <= '1';
                        bs <= B_CANCEL;
                    end if;
                end if;
            end if;
        end process;
    end generate;

    -- ---------------------------------------------------------------- receive
    gen_rx_unbuf : if not RXBUF generate
        rx_ready <= want_pop;
        rram_q   <= (others => '0');
    end generate;

    gen_rx_buf : if RXBUF generate
        rx_ready <= '1';                                        -- the buffer always has room
        rram_we  <= rx_valid and bce;
        rram : entity work.kbus_dpram
            generic map (AW => RXAW, RD_LAT => RD_LAT)
            port map (wclk => bclk, we => rram_we, waddr => wp, wdata => rx_data,
                      rclk => cclk, raddr => rr_addr, rdata => rram_q);

        process (bclk)
        begin
            if rising_edge(bclk) then
                if brst = '1' then
                    rxb_busy <= '0'; free_p <= free_b;
                elsif bce = '1' then
                    free_p <= free_b;
                    if free_b /= free_p then
                        rxb_busy <= '0';                        -- the CPU has read it
                    end if;
                    if rx_sop = '1' then
                        wp <= (others => '0');
                        rxb_hdr  <= rx_hdr;
                        rxb_busy <= '1';
                    elsif rx_valid = '1' then
                        wp <= wp + 1;
                    end if;
                    if rx_done = '1' then
                        if rx_ok = '1' then
                            avail_t <= not avail_t;             -- hand the packet to the CPU
                        else
                            rxb_busy <= '0';                    -- bad: as if it never came
                        end if;
                    end if;
                end if;
            end if;
        end process;
    end generate;
end rtl;
