-- gpu_arb -- two small arbiters in front of sdram20k's line port and write port,
-- so that the scanout and the blitter share the reads, the DMA engine and the
-- blitter share the writes (GPU.md 7, step 2d). A transaction is one burst: the
-- grant is taken at the request and held to the port's done. Requester A is
-- served first, and B is granted only after two idle clocks without a request
-- from A -- long enough for the scanout to come back between the two bursts of a
-- row, so a row fetch is never split by the blitter.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ln_arb is
    generic (ADDR_BITS : integer := 21);
    port (
        clk, reset : in std_logic;
        a_req  : in  std_logic;                                    -- A: the scanout
        a_adr  : in  std_logic_vector(ADDR_BITS-1 downto 0);
        a_len  : in  std_logic_vector(7 downto 0);
        a_ack  : out std_logic;
        a_vld  : out std_logic;
        a_done : out std_logic;
        b_req  : in  std_logic;                                    -- B: the blitter
        b_adr  : in  std_logic_vector(ADDR_BITS-1 downto 0);
        b_len  : in  std_logic_vector(7 downto 0);
        b_ack  : out std_logic;
        b_vld  : out std_logic;
        b_done : out std_logic;
        m_req  : out std_logic;                                    -- the controller's port
        m_adr  : out std_logic_vector(ADDR_BITS-1 downto 0);
        m_len  : out std_logic_vector(7 downto 0);
        m_ack  : in  std_logic;
        m_vld  : in  std_logic;
        m_done : in  std_logic);
end ln_arb;

architecture rtl of ln_arb is
    type g_t is (G_NONE, G_A, G_B);
    signal g : g_t := G_NONE;
    signal grace : unsigned(1 downto 0) := "00";
begin
    m_req  <= a_req when g = G_A else b_req when g = G_B else '0';
    m_adr  <= a_adr when g = G_A else b_adr;
    m_len  <= a_len when g = G_A else b_len;
    a_ack  <= m_ack  when g = G_A else '0';
    a_vld  <= m_vld  when g = G_A else '0';
    a_done <= m_done when g = G_A else '0';
    b_ack  <= m_ack  when g = G_B else '0';
    b_vld  <= m_vld  when g = G_B else '0';
    b_done <= m_done when g = G_B else '0';
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                g <= G_NONE; grace <= "00";
            elsif g = G_NONE then
                if a_req = '1' then
                    g <= G_A; grace <= "00";
                elsif b_req = '1' and grace = 2 then
                    g <= G_B; grace <= "00";
                elsif grace /= 2 then
                    grace <= grace + 1;
                end if;
            elsif m_done = '1' then
                g <= G_NONE; grace <= "00";
            end if;
        end if;
    end process;
end rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity wr_arb is
    generic (ADDR_BITS : integer := 21);
    port (
        clk, reset : in std_logic;
        a_req  : in  std_logic;                                    -- A: the DMA engine
        a_adr  : in  std_logic_vector(ADDR_BITS-1 downto 0);
        a_len  : in  std_logic_vector(7 downto 0);
        a_dat  : in  std_logic_vector(31 downto 0);
        a_msk  : in  std_logic_vector(3 downto 0);
        a_vld  : in  std_logic;
        a_ack  : out std_logic;
        a_rdy  : out std_logic;
        a_done : out std_logic;
        b_req  : in  std_logic;                                    -- B: the blitter
        b_adr  : in  std_logic_vector(ADDR_BITS-1 downto 0);
        b_len  : in  std_logic_vector(7 downto 0);
        b_dat  : in  std_logic_vector(31 downto 0);
        b_msk  : in  std_logic_vector(3 downto 0);
        b_vld  : in  std_logic;
        b_ack  : out std_logic;
        b_rdy  : out std_logic;
        b_done : out std_logic;
        m_req  : out std_logic;                                    -- the controller's port
        m_adr  : out std_logic_vector(ADDR_BITS-1 downto 0);
        m_len  : out std_logic_vector(7 downto 0);
        m_dat  : out std_logic_vector(31 downto 0);
        m_msk  : out std_logic_vector(3 downto 0);
        m_vld  : out std_logic;
        m_ack  : in  std_logic;
        m_rdy  : in  std_logic;
        m_done : in  std_logic);
end wr_arb;

architecture rtl of wr_arb is
    type g_t is (G_NONE, G_A, G_B);
    signal g : g_t := G_NONE;
    signal grace : unsigned(1 downto 0) := "00";
begin
    m_req  <= a_req when g = G_A else b_req when g = G_B else '0';
    m_vld  <= a_vld when g = G_A else b_vld when g = G_B else '0';
    m_adr  <= a_adr when g = G_A else b_adr;
    m_len  <= a_len when g = G_A else b_len;
    m_dat  <= a_dat when g = G_A else b_dat;
    m_msk  <= a_msk when g = G_A else b_msk;
    a_ack  <= m_ack  when g = G_A else '0';
    a_rdy  <= m_rdy  when g = G_A else '0';
    a_done <= m_done when g = G_A else '0';
    b_ack  <= m_ack  when g = G_B else '0';
    b_rdy  <= m_rdy  when g = G_B else '0';
    b_done <= m_done when g = G_B else '0';
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                g <= G_NONE; grace <= "00";
            elsif g = G_NONE then
                if a_req = '1' then
                    g <= G_A; grace <= "00";
                elsif b_req = '1' and grace = 2 then
                    g <= G_B; grace <= "00";
                elsif grace /= 2 then
                    grace <= grace + 1;
                end if;
            elsif m_done = '1' then
                g <= G_NONE; grace <= "00";
            end if;
        end if;
    end process;
end rtl;
