library ieee; use ieee.std_logic_1164.all;
-- DataCache at the REAL configuration for this board: address_size = 21.
entity probe_dcache21 is
  port (clk, rst, stall, ack_i, err_i : in std_logic;
        dat_i : in std_logic_vector(31 downto 0);
        a0_bus, a1_bus, d0_in : in std_logic_vector(31 downto 0);
        a0_read, a0_write, a0_wtlb, a0_wbase, a1_read : in std_logic;
        adr_o : out std_logic_vector(20 downto 0);
        dat_o, d0_out, d1_out : out std_logic_vector(31 downto 0);
        we_o, cyc_o, stb_o, lock_o : out std_logic;
        d0_error, d0_ready, d1_error, d1_ready : out std_logic);
end probe_dcache21;
architecture p of probe_dcache21 is begin
  c : entity work.DataCache generic map (address_size => 21)
      port map (adr_o=>adr_o, dat_i=>dat_i, dat_o=>dat_o, we_o=>we_o, cyc_o=>cyc_o,
        stb_o=>stb_o, lock_o=>lock_o, ack_i=>ack_i, err_i=>err_i,
        a0_bus=>a0_bus, a0_read=>a0_read, a0_write=>a0_write, a0_wtlb=>a0_wtlb,
        a0_wbase=>a0_wbase, d0_in=>d0_in, d0_out=>d0_out, d0_error=>d0_error,
        d0_ready=>d0_ready, a1_bus=>a1_bus, a1_read=>a1_read, d1_out=>d1_out,
        d1_error=>d1_error, d1_ready=>d1_ready, stall=>stall, clock=>clk, reset=>rst);
end p;
