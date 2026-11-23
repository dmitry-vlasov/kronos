-- gpu_dma -- the bus node's DMA path into the SDRAM (GPU.md 7, step 2d, second half).
--
-- kbus_regs hands over every good packet on a hardware-served channel (its
-- HW_CHANS) through hw_pkt / hw_hdr / hw_raddr / hw_q / hw_free; the CPU never
-- sees them. This engine serves two of those channels:
--   CH_ADDR (2)  payload word 0 = SDRAM word address, words 1.. = data; with
--                the address ALONE (one word) it sets DMA_ADR instead -- the
--                hardware SETADR, so a stream needs no software on the card
--   CH_STRM (4)  every payload word is data, written at DMA_ADR, which then
--                advances: one SETADR packet + one bulk write = one frame
-- and streams the data into the SDRAM through sdram20k's write port, in runs
-- of up to 128 words, only inside [LO, HI) -- the GPU's memory. A packet that
-- would leave it, or carries no data, is dropped and counted. A packet that
-- repeats the last SEQ of its source (a retry whose acknowledge was lost) is
-- dropped too, as the driver does in software for the others.
--
-- Data path: the words are prefetched from the packet buffer (RD_LAT clocks)
-- into a four-word FIFO, so the write port sees one word per clock and never
-- stalls; a run that ends early (the port's own guard) is simply continued.
--
-- Registers (word offsets inside the GPU block; the top maps 0Ch-0Fh here):
--   0Ch DMA_ADR    the stream address                       (r/w; advances per stream packet)
--   0Dh DMA_STAT   bits 15..0 packets written, 23..16 dropped (range / empty),
--                  31..24 duplicates dropped                 (r; any write clears)
--   0Eh DMA_WORDS  words written                             (r)
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gpu_dma is
    generic (
        ADDR_BITS : integer := 21;
        RD_LAT    : natural range 1 to 2 := 1;             -- the packet buffer's read latency
        CH_ADDR   : natural := 2;
        CH_STRM   : natural := 4;
        LO        : natural := 16#1B0000#;
        HI        : natural := 16#1F4000#);
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        -- registers
        reg_adr   : in  std_logic_vector(1 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                         -- one pulse per access
        reg_we    : in  std_logic;
        -- the node's hardware-served packet (kbus_regs)
        hw_pkt    : in  std_logic;
        hw_hdr    : in  std_logic_vector(31 downto 0);
        hw_raddr  : out std_logic_vector(7 downto 0);
        hw_q      : in  std_logic_vector(31 downto 0);
        hw_free   : out std_logic;
        -- the SDRAM's write port
        wr_req    : out std_logic;
        wr_adr    : out std_logic_vector(ADDR_BITS-1 downto 0);
        wr_len    : out std_logic_vector(7 downto 0);
        wr_dat    : out std_logic_vector(31 downto 0);
        wr_vld    : out std_logic;
        wr_ack    : in  std_logic;
        wr_rdy    : in  std_logic;
        wr_done   : in  std_logic);
end gpu_dma;

architecture rtl of gpu_dma is
    type st_t is (D_IDLE, D_HDR, D_GETADR, D_CHECK, D_START, D_RUN, D_FREE, D_WAIT);
    signal st : st_t := D_IDLE;
    -- the packet
    signal src    : integer range 0 to 15 := 0;
    signal seq    : std_logic_vector(3 downto 0) := "0000";
    signal plen   : unsigned(7 downto 0) := (others => '0');          -- payload words
    signal stream : std_logic := '0';
    type seq_t is array (0 to 15) of std_logic_vector(3 downto 0);
    signal last_seq : seq_t := (others => "0000");
    signal seq_ok   : std_logic_vector(15 downto 0) := (others => '0');
    -- where and how much
    signal adr   : unsigned(ADDR_BITS downto 0) := (others => '0');    -- one bit wider: the range sum
    signal todo  : unsigned(8 downto 0) := (others => '0');            -- words still to write
    signal adrw  : std_logic_vector(31 downto 0) := (others => '0');   -- the address word (CH_ADDR)
    signal dma_adr : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    -- the prefetch FIFO out of the packet buffer
    signal rd_ptr  : unsigned(7 downto 0) := (others => '0');          -- next buffer word to ask for
    signal rd_left : unsigned(8 downto 0) := (others => '0');          -- buffer words still to ask for
    signal pend    : std_logic_vector(2 downto 0) := (others => '0');       -- reads in flight (RD_LAT of the 3 used)
    type fifo_t is array (0 to 3) of std_logic_vector(31 downto 0);
    signal fifo : fifo_t := (others => (others => '0'));
    signal f_wp, f_rp : unsigned(1 downto 0) := "00";
    signal f_cnt, reserved : unsigned(2 downto 0) := "000";            -- words in the FIFO; those plus reads in flight
    signal issue, push, pop, f_vld, take_adr : std_logic;
    -- counters
    signal c_pkt   : unsigned(15 downto 0) := (others => '0');
    signal c_drop, c_dup : unsigned(7 downto 0) := (others => '0');
    signal c_words : unsigned(31 downto 0) := (others => '0');
    signal wait_n  : integer range 0 to 3 := 0;
    signal wr_req_r, hw_free_r, done_ok : std_logic := '0';
    signal run_len : unsigned(7 downto 0) := (others => '0');

    function b2s(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
begin
    hw_raddr <= std_logic_vector(rd_ptr);
    hw_free  <= hw_free_r;
    wr_req   <= wr_req_r;
    wr_adr   <= std_logic_vector(adr(ADDR_BITS-1 downto 0));
    wr_len   <= std_logic_vector(run_len);
    wr_dat   <= fifo(to_integer(f_rp));
    f_vld    <= b2s(f_cnt /= 0);
    wr_vld   <= f_vld and b2s(st = D_RUN);
    -- ask for another buffer word when there is room for it
    issue    <= b2s((st = D_RUN or st = D_START or st = D_CHECK or st = D_GETADR) and rd_left /= 0 and reserved /= 4);
    push     <= pend(RD_LAT-1);
    take_adr <= f_vld and b2s(st = D_GETADR);
    pop      <= take_adr or (f_vld and wr_rdy and b2s(st = D_RUN));

    process (clk)
        variable lo_ok, hi_ok : boolean;
    begin
        if rising_edge(clk) then
            hw_free_r <= '0';
            if reset = '1' then
                st <= D_IDLE; wr_req_r <= '0';
                rd_ptr <= (others => '0'); rd_left <= (others => '0'); pend <= (others => '0');
                f_wp <= "00"; f_rp <= "00"; f_cnt <= "000"; reserved <= "000";
                seq_ok <= (others => '0');
                c_pkt <= (others => '0'); c_drop <= (others => '0'); c_dup <= (others => '0');
                c_words <= (others => '0');
                dma_adr <= (others => '0');
            else
                -- ---------------------------------------------- the registers
                if reg_stb = '1' and reg_we = '1' then
                    case reg_adr is
                        when "00" => dma_adr <= unsigned(reg_dat_i(ADDR_BITS-1 downto 0));
                        when "01" => c_pkt <= (others => '0'); c_drop <= (others => '0'); c_dup <= (others => '0');
                                     c_words <= (others => '0');
                        when others => null;
                    end case;
                end if;
                -- ---------------------------------------------- the FIFO
                pend <= pend(1 downto 0) & issue;
                if issue = '1' then
                    rd_ptr <= rd_ptr + 1; rd_left <= rd_left - 1;
                end if;
                if push = '1' then
                    fifo(to_integer(f_wp)) <= hw_q; f_wp <= f_wp + 1;
                end if;
                if pop = '1' then
                    f_rp <= f_rp + 1;
                end if;
                if push = '1' and pop = '0' then f_cnt <= f_cnt + 1;
                elsif push = '0' and pop = '1' then f_cnt <= f_cnt - 1; end if;
                if issue = '1' and pop = '0' then reserved <= reserved + 1;
                elsif issue = '0' and pop = '1' then reserved <= reserved - 1; end if;
                if pop = '1' and st = D_RUN then
                    adr <= adr + 1; todo <= todo - 1; c_words <= c_words + 1;
                end if;
                -- ---------------------------------------------- the packet
                case st is
                    when D_IDLE =>
                        done_ok <= '0';
                        if hw_pkt = '1' then
                            src <= to_integer(unsigned(hw_hdr(3 downto 0)));
                            seq <= hw_hdr(27 downto 24);
                            plen <= unsigned(hw_hdr(23 downto 16));
                            stream <= b2s(to_integer(unsigned(hw_hdr(15 downto 8))) = CH_STRM);
                            st <= D_HDR;
                        end if;
                    when D_HDR =>
                        if seq_ok(src) = '1' and last_seq(src) = seq then
                            c_dup <= c_dup + 1; st <= D_FREE;          -- a retry we already have
                        else
                            last_seq(src) <= seq; seq_ok(src) <= '1';
                            if plen = 0 then
                                c_drop <= c_drop + 1; st <= D_FREE;    -- nothing in it
                            elsif stream = '1' then
                                adr <= '0' & dma_adr; todo <= '0' & plen;
                                rd_ptr <= (others => '0'); rd_left <= '0' & plen;
                                st <= D_CHECK;
                            else
                                rd_ptr <= (others => '0'); rd_left <= to_unsigned(1, 9);
                                todo <= ('0' & plen) - 1;
                                st <= D_GETADR;                       -- fetch the address word
                            end if;
                        end if;
                    when D_GETADR =>
                        if take_adr = '1' then
                            adrw <= fifo(to_integer(f_rp));
                            adr  <= '0' & unsigned(fifo(to_integer(f_rp))(ADDR_BITS-1 downto 0));
                            rd_left <= ('0' & plen) - 1;              -- rd_ptr is 1 now: the data
                            st <= D_CHECK;
                        end if;
                    when D_CHECK =>
                        lo_ok := adr >= LO;
                        hi_ok := adr + todo <= HI and (todo /= 0 or adr < HI);
                        if stream = '0' and unsigned(adrw(31 downto ADDR_BITS)) /= 0 then lo_ok := false; end if;
                        if lo_ok and hi_ok and todo = 0 then
                            dma_adr <= adr(ADDR_BITS-1 downto 0);     -- the address alone: SETADR
                            c_pkt <= c_pkt + 1; st <= D_FREE;
                        elsif lo_ok and hi_ok then
                            st <= D_START;
                        else
                            c_drop <= c_drop + 1; rd_left <= (others => '0');
                            st <= D_FREE;                             -- (the prefetch may still land: cleared in D_FREE)
                        end if;
                    when D_START =>
                        if todo > 128 then run_len <= to_unsigned(127, 8);
                        else run_len <= resize(todo - 1, 8); end if;
                        wr_req_r <= '1';
                        if wr_ack = '1' then wr_req_r <= '0'; st <= D_RUN; end if;
                    when D_RUN =>
                        if wr_done = '1' then
                            if todo = 0 then
                                done_ok <= '1'; c_pkt <= c_pkt + 1; st <= D_FREE;
                            else
                                st <= D_START;                        -- the run ended early, or there is more
                            end if;
                        end if;
                    when D_FREE =>
                        hw_free_r <= '1';
                        if stream = '1' and done_ok = '1' then
                            dma_adr <= adr(ADDR_BITS-1 downto 0);     -- the stream continues here
                        end if;
                        wait_n <= 3; st <= D_WAIT;
                    when D_WAIT =>                                    -- hw_pkt drops; the FIFO empties
                        if wait_n = 0 then
                            pend <= (others => '0'); f_wp <= "00"; f_rp <= "00";
                            f_cnt <= "000"; reserved <= "000"; rd_left <= (others => '0');
                            st <= D_IDLE;
                        else
                            wait_n <= wait_n - 1;
                        end if;
                end case;
            end if;
        end if;
    end process;

    reg_dat_o <= std_logic_vector(resize(dma_adr, 32)) when reg_adr = "00" else
                 std_logic_vector(c_dup) & std_logic_vector(c_drop) & std_logic_vector(c_pkt) when reg_adr = "01" else
                 std_logic_vector(c_words) when reg_adr = "10" else
                 (others => '0');
end rtl;
