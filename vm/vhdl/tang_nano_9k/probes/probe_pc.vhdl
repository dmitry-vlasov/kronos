library ieee; use ieee.std_logic_1164.all;
entity probe_pc is
  port (clk, rst, we, stb, cyc : in std_logic;
        adr : in std_logic_vector(20 downto 0);
        din : in std_logic_vector(31 downto 0);
        dout : out std_logic_vector(31 downto 0);
        ack, rdy : out std_logic;
        sq, sh : out std_logic_vector(31 downto 0);
        ck, ckn, csn, rstn : out std_logic_vector(1 downto 0);
        dq : inout std_logic_vector(15 downto 0);
        rwds : inout std_logic_vector(1 downto 0));
end probe_pc;
architecture p of probe_pc is begin
  u : entity work.psram_controller
    generic map (ADDR_BITS => 21, BUF_ENTRIES => 2, WORDS_BURST => 8)
    port map (clk=>clk, reset=>rst, memory_clk=>clk, pll_lock=>'1',
      wb_adr=>adr, wb_dat_i=>din, wb_dat_o=>dout, wb_we=>we, wb_stb=>stb,
      wb_cyc=>cyc, wb_ack=>ack, ready=>rdy, stat_req=>sq, stat_hit=>sh,
      O_psram_ck=>ck, O_psram_ck_n=>ckn, O_psram_cs_n=>csn,
      O_psram_reset_n=>rstn, IO_psram_dq=>dq, IO_psram_rwds=>rwds);
end p;
