-- kbus_exerciser -- a driver without a CPU: a small machine that sits where the
-- CPU would (the Wishbone side of kbus_regs) and does what the driver does, for
-- ever. It is the first thing to run on real wires -- a link between two boards
-- needs no Kronos, no OS and no disk to be proven -- and it stays useful later as
-- a traffic generator that a real node can be tested against.
--
--   * every GAP CPU cycles, if the transmitter is free: send a packet to the next
--     node named in dst_mask (round robin); length and channel come from an LFSR
--     (length 0 .. LEN_MASK words, channel 16..31), the payload is kbus_pattern.
--   * a packet that arrives is read and checked against kbus_pattern, its SEQ
--     against the last one from that source.
--   * needs a buffered receiver (RX_BUF_AW > 0): ARM is simply left on.
-- Counters (they wrap): tx_ok, tx_fail (after the hardware's retries), rx_ok,
-- rx_bad (announced but not RX_OK -- cannot happen with a buffered receiver),
-- rx_mis (CRC good, contents wrong: must stay 0), rx_dup (a retry of a packet
-- already taken: only after a lost acknowledge). misuse latches the MISUSE flag.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_pkg.all;

entity kbus_exerciser is
    generic (
        NODE_ID  : natural range 0 to 14 := 0;
        GAP      : natural := 2000;                      -- CPU cycles between sends
        LEN_MASK : std_logic_vector(7 downto 0) := x"3F");
    port (
        clk   : in  std_logic;
        rst   : in  std_logic;
        run   : in  std_logic;                           -- '0' = receive only
        dst_mask : in std_logic_vector(15 downto 0);     -- who to send to
        -- to kbus_regs / kbus_node
        stb   : out std_logic;
        we    : out std_logic;
        win   : out std_logic;
        adr   : out std_logic_vector(3 downto 0);
        dat_o : out std_logic_vector(31 downto 0);
        dat_i : in  std_logic_vector(31 downto 0);
        ack   : in  std_logic;
        -- results
        tx_ok, tx_fail, rx_ok, rx_bad, rx_mis, rx_dup : out std_logic_vector(15 downto 0);
        errcnt : out std_logic_vector(31 downto 0);      -- the node's ERRCNT, refreshed now and then
        misuse : out std_logic;
        beat   : out std_logic);                         -- toggles on every good packet
end kbus_exerciser;

architecture rtl of kbus_exerciser is
    type st_t is (S_INIT0, S_INIT1, S_STAT, S_TXDONE, S_TXHDR, S_TXW, S_RXHDR, S_RXW, S_RXSTAT,
                  S_RXACK, S_ERRCNT);
    signal st : st_t := S_INIT0;
    signal busy : std_logic := '0';                      -- an access is on the bus
    signal lfsr : std_logic_vector(15 downto 0) := x"ACE1";
    signal gapc : integer range 0 to GAP := 0;
    signal due  : std_logic := '0';
    signal dstp : unsigned(3 downto 0) := (others => '0');
    signal seq  : unsigned(3 downto 0) := (others => '0');
    signal t_chan, r_chan : std_logic_vector(7 downto 0) := (others => '0');
    signal t_len, r_len, idx : unsigned(7 downto 0) := (others => '0');
    signal r_src, r_seq : std_logic_vector(3 downto 0) := (others => '0');
    signal mism : std_logic := '0';
    type seq_t is array (0 to 15) of std_logic_vector(4 downto 0);   -- valid & last SEQ
    signal lastseq : seq_t := (others => (others => '0'));
    signal c_tx_ok, c_tx_fail, c_rx_ok, c_rx_bad, c_rx_mis, c_rx_dup : unsigned(15 downto 0) := (others => '0');
    signal pass : unsigned(7 downto 0) := (others => '0');
    signal beat_r, misuse_r : std_logic := '0';
    signal stb_r, we_r, win_r : std_logic := '0';
    signal adr_r : std_logic_vector(3 downto 0) := (others => '0');
    signal dat_r : std_logic_vector(31 downto 0) := (others => '0');
begin
    stb <= stb_r; we <= we_r; win <= win_r; adr <= adr_r; dat_o <= dat_r;
    tx_ok <= std_logic_vector(c_tx_ok);   tx_fail <= std_logic_vector(c_tx_fail);
    rx_ok <= std_logic_vector(c_rx_ok);   rx_bad  <= std_logic_vector(c_rx_bad);
    rx_mis <= std_logic_vector(c_rx_mis); rx_dup  <= std_logic_vector(c_rx_dup);
    beat <= beat_r; misuse <= misuse_r;

    process (clk)
        -- start one access; the state that called it is re-entered when ack arrives
        procedure go(w, wr : std_logic; a : std_logic_vector(3 downto 0);
                     d : std_logic_vector(31 downto 0)) is
        begin
            stb_r <= '1'; we_r <= wr; win_r <= w; adr_r <= a; dat_r <= d; busy <= '1';
        end procedure;
        variable hdr : std_logic_vector(31 downto 0);
        variable exp : std_logic_vector(31 downto 0);
        variable d   : unsigned(3 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                st <= S_INIT0; busy <= '0'; stb_r <= '0'; we_r <= '0';
                gapc <= 0; due <= '0'; misuse_r <= '0';
                c_tx_ok <= (others => '0'); c_tx_fail <= (others => '0');
                c_rx_ok <= (others => '0'); c_rx_bad <= (others => '0');
                c_rx_mis <= (others => '0'); c_rx_dup <= (others => '0');
                lastseq <= (others => (others => '0'));
            else
                if gapc = GAP then
                    gapc <= 0; due <= '1';
                else
                    gapc <= gapc + 1;
                end if;

                if busy = '1' then
                    if ack = '1' then                   -- the access is over; its result is dat_i
                        stb_r <= '0'; we_r <= '0'; busy <= '0';
                        case st is
                            when S_INIT0 => st <= S_INIT1;
                            when S_INIT1 => st <= S_STAT;
                            when S_STAT =>
                                if dat_i(10) = '1' then misuse_r <= '1'; end if;
                                if dat_i(4) = '1' then                          -- RX_PKT
                                    st <= S_RXHDR;
                                elsif dat_i(1) = '1' then                       -- TX_DONE
                                    if dat_i(3 downto 2) = TXR_OK then
                                        c_tx_ok <= c_tx_ok + 1;
                                    else
                                        c_tx_fail <= c_tx_fail + 1;
                                    end if;
                                    st <= S_TXDONE;
                                elsif dat_i(0) = '0' and due = '1' and run = '1'
                                      and dst_mask(to_integer(dstp)) = '1' then
                                    due <= '0';
                                    st  <= S_TXHDR;
                                else
                                    if dst_mask(to_integer(dstp)) = '0' or dat_i(0) = '0' then
                                        dstp <= dstp + 1;                       -- look at the next candidate
                                    end if;
                                    pass <= pass + 1;
                                    if pass = 255 then
                                        st <= S_ERRCNT;
                                    end if;
                                end if;
                            when S_TXDONE => st <= S_STAT;
                            when S_TXHDR =>
                                idx <= (others => '0');
                                if t_len = 0 then
                                    st <= S_STAT;
                                else
                                    st <= S_TXW;
                                end if;
                            when S_TXW =>
                                idx <= idx + 1;
                                if idx + 1 = t_len then
                                    st <= S_STAT;
                                end if;
                            when S_RXHDR =>
                                r_src <= dat_i(3 downto 0);  r_chan <= dat_i(15 downto 8);
                                r_len <= unsigned(dat_i(23 downto 16)); r_seq <= dat_i(27 downto 24);
                                idx <= (others => '0'); mism <= '0';
                                if dat_i(7 downto 4) /= std_logic_vector(to_unsigned(NODE_ID, 4)) then
                                    mism <= '1';                                -- not even ours
                                end if;
                                if dat_i(23 downto 16) = x"00" then
                                    st <= S_RXSTAT;
                                else
                                    st <= S_RXW;
                                end if;
                            when S_RXW =>
                                exp := kbus_pattern(r_src, r_seq, r_chan, x"00" & std_logic_vector(idx));
                                if dat_i /= exp then mism <= '1'; end if;
                                idx <= idx + 1;
                                if idx + 1 = r_len then
                                    st <= S_RXSTAT;
                                end if;
                            when S_RXSTAT =>
                                if dat_i(6) = '1' then                          -- RX_DONE
                                    if dat_i(7) = '0' then
                                        c_rx_bad <= c_rx_bad + 1;
                                    elsif mism = '1' then
                                        c_rx_mis <= c_rx_mis + 1;
                                    elsif lastseq(to_integer(unsigned(r_src))) = '1' & r_seq then
                                        c_rx_dup <= c_rx_dup + 1;
                                    else
                                        c_rx_ok <= c_rx_ok + 1;
                                        beat_r  <= not beat_r;
                                        lastseq(to_integer(unsigned(r_src))) <= '1' & r_seq;
                                    end if;
                                    st <= S_RXACK;
                                end if;
                            when S_RXACK  => st <= S_STAT;
                            when S_ERRCNT => errcnt <= dat_i; st <= S_STAT;
                        end case;
                    end if;
                else                                    -- start the access this state needs
                    case st is
                        when S_INIT0  => go('0', '1', x"4", x"0000FFFF");       -- CHMASK: all open
                        when S_INIT1  => go('0', '1', x"2", x"00000008");       -- CTL: ARM
                        when S_STAT | S_RXSTAT => go('0', '0', x"1", x"00000000");
                        when S_TXDONE => go('0', '1', x"3", x"00000001");       -- ACK TX_DONE
                        when S_TXHDR =>
                            lfsr   <= lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
                            seq    <= seq + 1;
                            t_len  <= unsigned(lfsr(7 downto 0) and LEN_MASK);
                            t_chan <= "0001" & lfsr(11 downto 8);
                            d := dstp;
                            dstp <= dstp + 1;
                            hdr := "0000" & std_logic_vector(seq) & (lfsr(7 downto 0) and LEN_MASK)
                                   & "0001" & lfsr(11 downto 8) & std_logic_vector(d)
                                   & std_logic_vector(to_unsigned(NODE_ID, 4));
                            go('0', '1', x"6", hdr);
                        when S_TXW =>
                            go('1', '1', x"0", kbus_pattern(std_logic_vector(to_unsigned(NODE_ID, 4)),
                                                           std_logic_vector(seq - 1), t_chan,
                                                           x"00" & std_logic_vector(idx)));
                        when S_RXHDR  => go('0', '0', x"7", x"00000000");
                        when S_RXW    => go('1', '0', x"0", x"00000000");
                        when S_RXACK  => go('0', '1', x"3", x"00000002");       -- free the receiver
                        when S_ERRCNT => go('0', '0', x"8", x"00000000");
                    end case;
                end if;
            end if;
        end if;
    end process;
end rtl;
