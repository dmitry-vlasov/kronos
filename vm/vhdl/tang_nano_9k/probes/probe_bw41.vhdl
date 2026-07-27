library ieee; use ieee.std_logic_1164.all;
entity probe_bw41 is port (
  clk,e0,e1,w0,w1: in std_logic; a0,a1: in std_logic_vector(8 downto 0);
  d0,d1: in std_logic_vector(40 downto 0); q0,q1: out std_logic_vector(40 downto 0));
end probe_bw41;
architecture p of probe_bw41 is begin
  r: entity work.BlockRam generic map (ADDR_W=>9, DATA_W=>41)
     port map (clock=>clk,en0=>e0,en1=>e1,we0=>w0,we1=>w1,a0=>a0,a1=>a1,di0=>d0,di1=>d1,do0=>q0,do1=>q1);
end p;
