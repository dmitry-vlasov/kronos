-- kbus_txfill -- the host's DMA fill of the bus node's transmit buffer, and the
-- staging-window bit (GPU.md 7, the host's send path, step 3; 2026-11-24).
--
-- Sits between the CPU and kbus_node's CPU port. Two registers of the node's
-- page are its own; the node never sees them:
--   0xA TXDMA   write: bits 22..0 the source WORD address, 30..23 the payload
--               length (1..255). After the CPU has written TXHDR with that length
--               the engine reads the words from the memory bus and writes them
--               into the node's window as the CPU would, so TX_DONE follows as
--               ever and a retry by the driver is TXHDR + TXDMA again.
--               read: bits 31..24 = DAh (this block exists), bit 0 busy,
--               bits 15..8 words still to write, bit 16 the staging window open.
--   0xB STGWIN  write bit 0: open the staging window -- the top then makes the
--               SDRAM above RAM_TOP (uncacheable by address) a real memory, so a
--               source there is coherent with the write-back cache, which has no
--               flush. Closed at reset: the boot-time memory probe still stops at
--               RAM_TOP. read: bit 0.
-- The memory side is a wishbone master doing single-word reads (the top
-- arbitrates it against the CPU and the disk's DMA; the request stays up from
-- word to word, so the arbiter can hold the grant while the CPU is quiet). On
-- the node side the fill
-- takes the port with priority over the CPU, one word per grant, so a polling
-- CPU waits two clocks at most. A two-word FIFO lets the next read start while
-- a word is being written.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_txfill is
    generic (ADDR_BITS : positive := 23);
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
        -- the memory bus: single-word reads, stb held until ack
        m_stb   : out std_logic;
        m_adr   : out std_logic_vector(ADDR_BITS-1 downto 0);
        m_dat   : in  std_logic_vector(31 downto 0);
        m_ack   : in  std_logic;
        stg_open : out std_logic;
        busy    : out std_logic);
end kbus_txfill;

architecture rtl of kbus_txfill is
    signal is_mine, cpu_req, fill_req, push, pop : std_logic;
    signal my_ack  : std_logic := '0';
    signal my_dat  : std_logic_vector(31 downto 0) := (others => '0');   -- the readback, latched with the acknowledge
    signal stg     : std_logic := '0';
    signal busy_r  : std_logic := '0';
    signal src     : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal left_rd, left_wr : unsigned(7 downto 0) := (others => '0');
    signal req_r   : std_logic := '0';                  -- a memory read in flight
    type fifo_t is array (0 to 1) of std_logic_vector(31 downto 0);
    signal fifo : fifo_t := (others => (others => '0'));
    signal wp, rp : integer range 0 to 1 := 0;
    signal cnt : unsigned(1 downto 0) := "00";
    signal own_fill, own_cpu : std_logic := '0';      -- who holds the node's port

    function b2s(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
begin
    is_mine  <= c_stb and not c_win and b2s(c_adr(3 downto 1) = "101");
    cpu_req  <= c_stb and not is_mine;
    fill_req <= b2s(cnt /= 0);
    push     <= req_r and m_ack;
    pop      <= own_fill and k_ack;

    -- the node's port: the fill's word, or the CPU's access, never both
    k_stb   <= fill_req when own_fill = '1' else (cpu_req and not k_ack) when own_cpu = '1' else '0';
    k_we    <= '1'  when own_fill = '1' else c_we;
    k_win   <= '1'  when own_fill = '1' else c_win;
    k_adr   <= x"0" when own_fill = '1' else c_adr;
    k_dat_i <= fifo(rp) when own_fill = '1' else c_dat_i;
    -- the acknowledge and the data of an own register come from the registered
    -- pulse, not from the strobe: the OneChipBook masks its strobe with the
    -- acknowledge itself, so c_stb is already low in the acknowledge's cycle
    -- (the first silicon boot hung on kbusd's first read of TXDMA, 2026-11-23)
    c_ack   <= my_ack or (k_ack and own_cpu);
    c_dat_o <= my_dat when my_ack = '1' else k_dat_o;
    m_stb   <= req_r;
    m_adr   <= std_logic_vector(src);
    stg_open <= stg;
    busy    <= busy_r;

    process (clk)
    begin
        if rising_edge(clk) then
            my_ack <= '0';
            if reset = '1' then
                stg <= '0'; busy_r <= '0'; req_r <= '0';
                left_rd <= (others => '0'); left_wr <= (others => '0');
                cnt <= "00"; wp <= 0; rp <= 0; own_fill <= '0'; own_cpu <= '0';
            else
                -- the registers: one access, one acknowledge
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
                                busy_r <= '1';
                            end if;
                        else
                            stg <= c_dat_i(0);
                        end if;
                    end if;
                end if;
                -- the memory side: a read whenever there is room; the request stays
                -- up from word to word (the arbiter may then keep the grant)
                if push = '1' then
                    fifo(wp) <= m_dat; wp <= 1 - wp;
                    src <= src + 1; left_rd <= left_rd - 1;
                    if left_rd = 1 or cnt = 2 or (cnt = 1 and pop = '0') then
                        req_r <= '0';                       -- the last word, or no room for the next
                    end if;
                elsif req_r = '0' and busy_r = '1' and left_rd /= 0 and cnt /= 2 then
                    req_r <= '1';
                end if;
                -- the node side
                if pop = '1' then
                    rp <= 1 - rp; left_wr <= left_wr - 1;
                    if left_wr = 1 then busy_r <= '0'; end if;
                end if;
                if push = '1' and pop = '0' then cnt <= cnt + 1;
                elsif push = '0' and pop = '1' then cnt <= cnt - 1; end if;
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
