-- kbus_txfill -- the host's DMA fill of the bus node's transmit buffer, and the
-- staging-window bit (GPU.md 7, the host's send path, step 3; 2026-11-24).
--
-- Sits between the CPU and kbus_node's CPU port. Two registers of the node's
-- page are its own; the node never sees them:
--   0xA TXDMA   write: bits 22..0 the source WORD address, 30..23 the payload
--               length (1..255). After the CPU has written TXHDR with that length
--               the engine reads the words from the SDRAM and writes them into
--               the node's window as the CPU would, so TX_DONE follows as ever
--               and a retry by the driver is TXHDR + TXDMA again.
--               read: bits 31..24 = DAh (this block exists), bit 0 busy,
--               bits 15..8 words still to write, bit 16 the staging window open.
--   0xB STGWIN  write bit 0: open the staging window -- the top then makes the
--               SDRAM above RAM_TOP (uncacheable by address) a real memory, so a
--               source there is coherent with the write-back cache, which has no
--               flush. Closed at reset: the boot-time memory probe still stops at
--               RAM_TOP. read: bit 0.
-- The memory side is sdram_controller's LINE PORT: bursts of up to 64 words out
-- of one row (never across one), one word per two clocks, into a 256-word FIFO
-- (two M4Ks); the next burst is asked for as soon as 64 words of room are sure.
-- On the node side the fill takes the port with priority over the CPU, one word
-- per grant (two clocks), so a polling CPU waits two clocks at most; the FIFO is
-- read ahead into four registers so the node never waits for the RAM's latency.
-- The acknowledge of the own registers comes from a registered pulse, never from
-- the strobe: the OneChipBook masks its strobe with the acknowledge itself (the
-- first silicon boot hung on exactly that, 2026-11-23).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_txfill is
    generic (
        ADDR_BITS : positive := 23;
        RD_LAT    : natural range 1 to 2 := 1);            -- the FIFO RAM's read latency
    port (
        clk, reset : in std_logic;
        -- the CPU's accesses to the node's page (stb held until ack)
        c_stb, c_we, c_win : in std_logic;
        c_adr   : in  std_logic_vector(3 downto 0);
        c_dat_i : in  std_logic_vector(31 downto 0);
        c_dat_o : out std_logic_vector(31 downto 0);
        c_ack   : out std_logic;
        -- the node's CPU port
        k_stb, k_we, k_win : out std_logic;
        k_adr   : out std_logic_vector(3 downto 0);
        k_dat_i : out std_logic_vector(31 downto 0);
        k_dat_o : in  std_logic_vector(31 downto 0);
        k_ack   : in  std_logic;
        -- the SDRAM controller's line port
        ln_req  : out std_logic;
        ln_adr  : out std_logic_vector(ADDR_BITS-1 downto 0);
        ln_len  : out std_logic_vector(7 downto 0);        -- words - 1
        ln_ack  : in  std_logic;
        ln_vld  : in  std_logic;
        ln_dat  : in  std_logic_vector(31 downto 0);
        ln_done : in  std_logic;
        stg_open : out std_logic;
        busy    : out std_logic);
end kbus_txfill;

architecture rtl of kbus_txfill is
    signal is_mine, cpu_req, fill_req : std_logic;
    signal my_ack  : std_logic := '0';
    signal my_dat  : std_logic_vector(31 downto 0) := (others => '0');
    signal stg     : std_logic := '0';
    signal busy_r  : std_logic := '0';
    -- the bursts
    signal src     : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal left_rd, left_wr : unsigned(7 downto 0) := (others => '0');
    signal blen    : unsigned(6 downto 0) := (others => '0');       -- the burst in flight, words
    signal rq, ln_req_r : std_logic := '0';
    -- the 256-word FIFO and its read-ahead
    signal fwp, frp : unsigned(7 downto 0) := (others => '0');
    signal fcnt    : unsigned(8 downto 0) := (others => '0');      -- written, not yet read ahead
    signal rb_q    : std_logic_vector(31 downto 0);
    signal pend    : std_logic_vector(2 downto 0) := (others => '0');
    type fifo_t is array (0 to 3) of std_logic_vector(31 downto 0);
    signal fifo : fifo_t := (others => (others => '0'));
    signal f_wp, f_rp : unsigned(1 downto 0) := "00";
    signal f_cnt, reserved : unsigned(2 downto 0) := "000";
    signal issue, push, pop, f_vld : std_logic;
    -- the node port's owner
    signal own_fill, own_cpu : std_logic := '0';

    function b2s(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
    function umin(a, b : integer) return integer is
    begin
        if a < b then return a; else return b; end if;
    end function;
begin
    big : entity work.kbus_dpram
        generic map (AW => 8, RD_LAT => RD_LAT)
        port map (wclk => clk, we => ln_vld, waddr => fwp, wdata => ln_dat,
                  rclk => clk, raddr => frp, rdata => rb_q);

    is_mine  <= c_stb and not c_win and b2s(c_adr(3 downto 1) = "101");
    cpu_req  <= c_stb and not is_mine;
    f_vld    <= b2s(f_cnt /= 0);
    fill_req <= f_vld;
    -- the read-ahead out of the FIFO RAM (as gpu_dma's)
    issue    <= b2s(fcnt /= 0 and reserved /= 4);
    push     <= pend(RD_LAT-1);
    pop      <= own_fill and k_ack;

    -- the node's port: the fill's word, or the CPU's access, never both
    k_stb   <= fill_req when own_fill = '1' else (cpu_req and not k_ack) when own_cpu = '1' else '0';
    k_we    <= '1'  when own_fill = '1' else c_we;
    k_win   <= '1'  when own_fill = '1' else c_win;
    k_adr   <= x"0" when own_fill = '1' else c_adr;
    k_dat_i <= fifo(to_integer(f_rp)) when own_fill = '1' else c_dat_i;
    c_ack   <= my_ack or (k_ack and own_cpu);
    c_dat_o <= my_dat when my_ack = '1' else k_dat_o;
    -- the line port
    ln_req  <= ln_req_r;
    ln_adr  <= std_logic_vector(src);
    ln_len  <= std_logic_vector(resize(blen - 1, 8));
    stg_open <= stg;
    busy    <= busy_r;

    process (clk)
        variable n : integer range 0 to 256;
    begin
        if rising_edge(clk) then
            my_ack <= '0';
            if reset = '1' then
                stg <= '0'; busy_r <= '0'; rq <= '0'; ln_req_r <= '0';
                left_rd <= (others => '0'); left_wr <= (others => '0');
                fwp <= (others => '0'); frp <= (others => '0'); fcnt <= (others => '0');
                pend <= (others => '0'); f_wp <= "00"; f_rp <= "00"; f_cnt <= "000"; reserved <= "000";
                own_fill <= '0'; own_cpu <= '0';
            else
                -- the registers: one access, one acknowledge, from the pulse
                if is_mine = '1' and my_ack = '0' then
                    my_ack <= '1';
                    if c_adr(0) = '0' then
                        my_dat <= x"DA" & "0000000" & stg & std_logic_vector(left_wr) & "0000000" & busy_r;
                    else
                        my_dat <= x"0000000" & "000" & stg;
                    end if;
                    if c_we = '1' then
                        if c_adr(0) = '0' then
                            if busy_r = '0' and unsigned(c_dat_i(30 downto 23)) /= 0 then
                                src <= unsigned(c_dat_i(ADDR_BITS-1 downto 0));
                                left_rd <= unsigned(c_dat_i(30 downto 23));
                                left_wr <= unsigned(c_dat_i(30 downto 23));
                                busy_r <= '1'; rq <= '0';
                                fwp <= (others => '0'); frp <= (others => '0'); fcnt <= (others => '0');
                                pend <= (others => '0'); f_wp <= "00"; f_rp <= "00";
                                f_cnt <= "000"; reserved <= "000";
                            end if;
                        else
                            stg <= c_dat_i(0);
                        end if;
                    end if;
                end if;
                -- the bursts: the next one when there is room for it, inside the row
                if busy_r = '1' and rq = '0' and left_rd /= 0 and fcnt <= 192 then
                    n := umin(umin(to_integer(left_rd), 64), 256 - to_integer(src(7 downto 0)));
                    blen <= to_unsigned(n, 7);
                    rq <= '1'; ln_req_r <= '1';
                end if;
                if ln_ack = '1' then ln_req_r <= '0'; end if;
                if ln_done = '1' then
                    rq <= '0'; src <= src + blen; left_rd <= left_rd - blen;
                end if;
                if ln_vld = '1' then fwp <= fwp + 1; end if;
                -- the read-ahead
                pend <= pend(1 downto 0) & issue;
                if issue = '1' then frp <= frp + 1; end if;
                if ln_vld = '1' and issue = '0' then fcnt <= fcnt + 1;
                elsif ln_vld = '0' and issue = '1' then fcnt <= fcnt - 1; end if;
                if push = '1' then
                    fifo(to_integer(f_wp)) <= rb_q; f_wp <= f_wp + 1;
                end if;
                if pop = '1' then
                    f_rp <= f_rp + 1; left_wr <= left_wr - 1;
                    if left_wr = 1 then busy_r <= '0'; end if;
                end if;
                if push = '1' and pop = '0' then f_cnt <= f_cnt + 1;
                elsif push = '0' and pop = '1' then f_cnt <= f_cnt - 1; end if;
                if issue = '1' and pop = '0' then reserved <= reserved + 1;
                elsif issue = '0' and pop = '1' then reserved <= reserved - 1; end if;
                -- the port's owner: the fill first, one access per grant
                if own_fill = '0' and own_cpu = '0' then
                    if fill_req = '1' then own_fill <= '1';
                    elsif cpu_req = '1' then own_cpu <= '1'; end if;
                elsif k_ack = '1' then
                    own_fill <= '0'; own_cpu <= '0';
                end if;
            end if;
        end if;
    end process;
end rtl;
