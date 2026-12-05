-- kbus_cpu_sim -- a CPU on the register side of kbus_regs (simulation only): a
-- Wishbone-classic bus master plus the driver a real OS would run. The driver is
-- the SAME code for every node; it reads the ID register to learn whether the
-- receiver is buffered and behaves accordingly (rendezvous on KNOCK if not).
--
-- Commands (c_go toggles, c_op selects):
--   0 send a packet, software-retried up to c_max times
--   1 send, then write one word too many                  -> expects MISUSE, c_result = 1
--   2 write the header and half the payload, then CANCEL   -> c_result = the TX result
--   3 write a second header while the first is busy        -> expects MISUSE, c_result = 1
--   4 read the window with no packet                       -> expects MISUSE, c_result = 1
--   5 write CHMASK = c_chan
--   6 send (c_dst), CANCEL after c_len CPU cycles          -> c_result = the TX result
--   7 read ERRCNT                                          -> c_result = its value
--   9 read TXABT                                           -> c_result = its value
--   8 send a packet with one WRONG payload word (its CRC is right): the receiver's
--     own checker must notice
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_tb_pkg.all;

entity kbus_cpu_sim is
    generic (ID : natural := 0);
    port (
        cclk  : in  std_logic;
        crst  : in  std_logic;
        stb   : out std_logic;
        we    : out std_logic;
        win   : out std_logic;
        adr   : out std_logic_vector(3 downto 0);
        dat_o : out std_logic_vector(31 downto 0);
        dat_i : in  std_logic_vector(31 downto 0);
        ack   : in  std_logic;
        irq   : in  std_logic;
        rd_gap  : in integer;                 -- idle CPU cycles before each window read
        wr_gap  : in integer;                 --   ... and before each window write
        use_irq : in std_logic;               -- idle loop acts only on irq (else it polls)
        hold    : in std_logic := '0';        -- a full ring (kbusd): read the header, leave the
                                              -- packet unacknowledged, receive interrupt off
        c_go    : in std_logic;
        c_op    : in integer;
        c_dst   : in integer;
        c_chan  : in integer;
        c_len   : in integer;
        c_seq   : in integer;
        c_max   : in integer;
        c_done_cnt : out integer;
        c_result   : out integer;
        c_attempts : out integer;             -- software attempts
        c_hwatt    : out integer;             -- hardware attempts of the last try
        n_rx_ok    : out integer;
        n_rx_bad   : out integer;
        n_rx_dup   : out integer;
        n_word_bad : out integer;
        n_knocks   : out integer;
        last_src   : out integer;
        last_len   : out integer;
        id_reg     : out std_logic_vector(31 downto 0));
end kbus_cpu_sim;

architecture sim of kbus_cpu_sim is
    constant A_ID : integer := 0;  constant A_STAT : integer := 1;  constant A_CTL : integer := 2;
    constant A_ACK : integer := 3; constant A_CHMASK : integer := 4; constant A_KNOCK : integer := 5;
    constant A_TXHDR : integer := 6; constant A_RXHDR : integer := 7; constant A_ERRCNT : integer := 8;
begin
    cpu : process
        type seq_arr is array (0 to 15) of integer;
        variable last_seq : seq_arr := (others => -1);
        variable v_ok, v_bad, v_dup, v_wbad, v_knock : integer := 0;
        variable rx_buffered : boolean := false;
        variable go_seen : std_logic := '0';
        variable ncmd    : integer := 0;
        variable d, st   : std_logic_vector(31 downto 0);
        variable res, att, n, idle : integer;
        variable ctl_base : std_logic_vector(31 downto 0);
        variable poison : integer := -1;              -- payload index to falsify (op 8)
        variable held   : boolean := false;           -- a packet left in the node (hold)

        procedure tick(k : integer) is
        begin
            for i in 1 to k loop
                wait until rising_edge(cclk);
            end loop;
        end procedure;

        procedure wr(w : std_logic; a : integer; v : std_logic_vector(31 downto 0)) is
        begin
            stb <= '1'; we <= '1'; win <= w;
            adr <= std_logic_vector(to_unsigned(a, 4)); dat_o <= v;
            loop
                wait until rising_edge(cclk);
                exit when ack = '1';
            end loop;
            stb <= '0'; we <= '0';
        end procedure;

        procedure rd(w : std_logic; a : integer; v : out std_logic_vector(31 downto 0)) is
        begin
            stb <= '1'; we <= '0'; win <= w;
            adr <= std_logic_vector(to_unsigned(a, 4));
            loop
                wait until rising_edge(cclk);
                exit when ack = '1';
            end loop;
            v := dat_i;
            stb <= '0';
        end procedure;

        procedure publish is
        begin
            n_rx_ok <= v_ok; n_rx_bad <= v_bad; n_rx_dup <= v_dup;
            n_word_bad <= v_wbad; n_knocks <= v_knock;
        end procedure;

        -- a packet is announced: read it, judge it, free the receiver
        procedure recv is
            variable h, w, s : std_logic_vector(31 downto 0);
            variable src, chan, len, seq, mism, polls : integer;
        begin
            rd('0', A_RXHDR, h);
            src  := to_integer(unsigned(h(3 downto 0)));
            chan := to_integer(unsigned(h(15 downto 8)));
            len  := to_integer(unsigned(h(23 downto 16)));
            seq  := to_integer(unsigned(h(27 downto 24)));
            mism := 0;
            if to_integer(unsigned(h(7 downto 4))) /= ID then
                mism := 1;
            end if;
            for i in 0 to len - 1 loop
                tick(rd_gap);
                rd('1', 0, w);
                if w /= payload_word(src, seq, chan, i) then
                    mism := mism + 1;
                end if;
            end loop;
            polls := 0;
            loop                                        -- the verdict
                rd('0', A_STAT, s);
                exit when s(6) = '1' or polls > 4000;
                polls := polls + 1;
            end loop;
            if s(6) = '1' and s(7) = '1' then
                if mism /= 0 then
                    v_wbad := v_wbad + 1;               -- CRC said good, contents are not
                elsif last_seq(src) = seq then
                    v_dup := v_dup + 1;
                else
                    v_ok := v_ok + 1;
                    last_seq(src) := seq;
                    last_src <= src; last_len <= len;
                end if;
            else
                v_bad := v_bad + 1;
            end if;
            wr('0', A_ACK, x"00000002");
            publish;
        end procedure;

        -- look at the status once and do what it asks for
        procedure service is
            variable s, h : std_logic_vector(31 downto 0);
            variable spins : integer;
        begin
            rd('0', A_STAT, s);
            if s(8) = '1' then                          -- somebody knocked
                v_knock := v_knock + 1;
                publish;
                wr('0', A_ACK, x"00000004");
                if not rx_buffered and s(4) = '0' then  -- rendezvous: open the door and wait
                    wr('0', A_CTL, ctl_base or x"00000008");
                    spins := 0;
                    loop
                        rd('0', A_STAT, s);
                        exit when s(4) = '1' or spins > 6000;
                        spins := spins + 1;
                    end loop;
                    if s(4) = '0' then
                        wr('0', A_CTL, ctl_base);       -- nobody came: close it again
                    end if;
                end if;
                publish;
            end if;
            if s(4) = '1' then
                if hold = '1' then                      -- kbusd's ring-full path, to the letter
                    rd('0', A_RXHDR, h);
                    wr('0', A_CTL, x"00000008");        -- ARM alone: no receive interrupt
                    held := true;
                else
                    recv;
                end if;
            end if;
        end procedure;

        -- push one packet through the transmitter; returns the result and the attempts
        procedure xmit(dst, chan, len, seq, words, cancel_after : integer;
                       r : out integer; hw : out integer) is
            variable s : std_logic_vector(31 downto 0);
            variable waited : integer;
        begin
            loop
                rd('0', A_STAT, s);
                exit when s(0) = '0';
                tick(4);
            end loop;
            wr('0', A_ACK, x"00000001");
            wr('0', A_TXHDR, mk_hdr(dst, ID, chan, len, seq));
            rd('0', A_STAT, s);
            if s(0) = '0' and s(1) = '0' then           -- the header was never taken: a wedged bus
                wr('0', A_ACK, x"00000008");
                r := R_ABORT; hw := 0;
                return;
            end if;
            for i in 0 to words - 1 loop
                tick(wr_gap);
                if i = poison then
                    wr('1', 0, payload_word(ID, seq, chan, i) xor x"00000100");
                else
                    wr('1', 0, payload_word(ID, seq, chan, i));
                end if;
            end loop;
            if words < len then                         -- op 2: give up half way
                wr('0', A_CTL, ctl_base or x"00000010");
            end if;
            waited := 0;
            loop
                rd('0', A_STAT, s);
                exit when s(1) = '1';
                if s(4) = '1' or s(8) = '1' then
                    service;                            -- do not starve the receiver meanwhile
                end if;
                tick(6);
                waited := waited + 8;
                if (cancel_after > 0 and waited > cancel_after) or waited > 400000 then
                    wr('0', A_CTL, ctl_base or x"00000010");
                    waited := -1000000;
                end if;
            end loop;
            r  := to_integer(unsigned(s(3 downto 2)));
            hw := to_integer(unsigned(s(15 downto 12)));
            wr('0', A_ACK, x"00000001");
        end procedure;
    begin
        stb <= '0'; we <= '0'; win <= '0'; adr <= x"0"; dat_o <= (others => '0');
        c_done_cnt <= 0; c_result <= 0; c_attempts <= 0; c_hwatt <= 0;
        last_src <= -1; last_len <= -1;
        publish;
        wait until crst = '0';
        tick(4);
        rd('0', A_ID, d);
        id_reg <= d;
        rx_buffered := (d(5) = '1');
        ctl_base := x"00000007";                        -- all three interrupt enables
        if rx_buffered then
            ctl_base := ctl_base or x"00000008";        -- a buffered receiver is always armed
        end if;
        wr('0', A_CHMASK, x"0000FFFF");
        wr('0', A_CTL, ctl_base);
        go_seen := c_go;
        idle := 0;

        loop
            wait until rising_edge(cclk);
            if c_go /= go_seen then
                go_seen := c_go;
                res := 0; att := 0; n := 0;
                case c_op is
                    when 0 =>
                        loop
                            att := att + 1;
                            xmit(c_dst, c_chan, c_len, c_seq, c_len, 0, res, n);
                            exit when res = R_OK or att >= c_max;
                            for k in 1 to att loop      -- software back-off, still listening
                                tick(60);
                                service;
                            end loop;
                        end loop;
                    when 1 =>
                        xmit(c_dst, c_chan, c_len, c_seq, c_len, 0, res, n);
                        wr('1', 0, x"DEADBEEF");
                        rd('0', A_STAT, st); res := to_integer(unsigned(st(10 downto 10)));
                        wr('0', A_ACK, x"00000008");
                    when 2 =>
                        xmit(c_dst, c_chan, c_len, c_seq, c_len / 2, 0, res, n);
                    when 3 =>
                        wr('0', A_TXHDR, mk_hdr(c_dst, ID, c_chan, c_len, c_seq));
                        wr('0', A_TXHDR, mk_hdr(c_dst, ID, 99, 3, 0));
                        rd('0', A_STAT, st); res := to_integer(unsigned(st(10 downto 10)));
                        wr('0', A_ACK, x"00000008");
                        for i in 0 to c_len - 1 loop
                            wr('1', 0, payload_word(ID, c_seq, c_chan, i));
                        end loop;
                        loop
                            rd('0', A_STAT, st);
                            exit when st(1) = '1';
                            tick(8);
                        end loop;
                        wr('0', A_ACK, x"00000001");
                    when 4 =>
                        rd('1', 0, d);
                        rd('0', A_STAT, st); res := to_integer(unsigned(st(10 downto 10)));
                        wr('0', A_ACK, x"00000008");
                    when 5 =>
                        wr('0', A_CHMASK, std_logic_vector(to_unsigned(c_chan, 32)));
                    when 6 =>
                        xmit(c_dst, c_chan, 4, c_seq, 4, c_len, res, n);
                    when 8 =>
                        poison := 1;
                        xmit(c_dst, c_chan, c_len, c_seq, c_len, 0, res, n);
                        poison := -1;
                    when 9 =>
                        rd('0', 9, d);
                        res := to_integer(unsigned(d(30 downto 0)));
                    when others =>
                        rd('0', A_ERRCNT, d);
                        res := to_integer(unsigned(d(30 downto 0)));
                end case;
                ncmd := ncmd + 1;
                c_result <= res; c_attempts <= att; c_hwatt <= n;
                c_done_cnt <= ncmd;
            elsif held and hold = '0' then              -- the ring has room again (kbusd's take)
                wr('0', A_CTL, ctl_base);
                held := false;
            elsif irq = '1' then
                service;
            elsif use_irq = '0' then
                idle := idle + 1;
                if idle >= 16 then
                    idle := 0;
                    service;
                end if;
            end if;
        end loop;
    end process;
end sim;
