library ieee;
use ieee.std_logic_1164.all;
entity probe_cpu is
    port (clk, rst, ack, err : in std_logic;
          ireq : in std_logic_vector(3 downto 0);
          dat_i : in std_logic_vector(31 downto 0);
          adr : out std_logic_vector(20 downto 0);
          dat_o : out std_logic_vector(31 downto 0);
          we, stb, cyc, lock, halted, idle : out std_logic);
end probe_cpu;
architecture p of probe_cpu is
begin
    cpu : entity work.Kronos generic map (address_size => 21)
        port map (rs_mode => "01", halt => '0', halted => halted, idle => idle,
            ireq => ireq, clk_i => clk, rst_i => rst, adr_o => adr,
            dat_i => dat_i, dat_o => dat_o, we_o => we, stb_o => stb,
            cyc_o => cyc, ack_i => ack, err_i => err, lock_o => lock);
end architecture p;
