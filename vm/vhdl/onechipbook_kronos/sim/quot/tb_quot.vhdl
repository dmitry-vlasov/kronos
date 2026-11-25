-- tb_quot: the Kronos core (OneChipBook/20K microcode) warm-boots from quot_mem's image,
-- runs the QUOT cases, halts; the bench prints every result word (2026-11-25).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.quot_mem.all;

entity tb_quot is
end tb_quot;

architecture sim of tb_quot is
    signal clk, rst : std_logic := '1';
    signal adr : std_logic_vector(19 downto 0);
    signal di, do : std_logic_vector(31 downto 0);
    signal we, stb, cyc, ack : std_logic := '0';
    signal halted, idle, lock : std_logic;
    signal done : boolean := false;
    signal mem : init_t(0 to 4095) := INIT;
begin
    clk <= not clk after 10 ns when not done else '0';

    cpu : entity work.Kronos
        generic map (address_size => 20, NINT => 4)
        port map (rs_mode => "01", halt => '0', halted => halted, idle => idle,
                  ireq => "0000", clk_i => clk, rst_i => rst, adr_o => adr,
                  dat_i => di, dat_o => do, we_o => we, stb_o => stb, cyc_o => cyc,
                  ack_i => ack, err_i => '0', lock_o => lock);

    process (clk)
        variable a : integer;
    begin
        if rising_edge(clk) then
            ack <= '0';
            if stb = '1' and cyc = '1' and ack = '0' then
                a := to_integer(unsigned(adr(11 downto 0)));
                if we = '1' then mem(a) <= do; end if;
                di <= mem(a);
                ack <= '1';
            end if;
        end if;
    end process;

    process
        variable ln : line;
        variable cycles : integer := 0;
    begin
        rst <= '1'; wait for 200 ns; rst <= '0';
        while idle /= '1' and halted /= '1' and cycles < 2000000 loop
            wait until rising_edge(clk); cycles := cycles + 1;
        end loop;
        for i in 0 to 200 loop wait until rising_edge(clk); end loop;
        write(ln, string'("cycles ")); write(ln, cycles); writeline(output, ln);
        for k in 0 to NCASE-1 loop
            write(ln, k); write(ln, string'(" "));
            write(ln, to_integer(signed(mem(RES + k)))); writeline(output, ln);
        end loop;
        done <= true; wait;
    end process;
end sim;
