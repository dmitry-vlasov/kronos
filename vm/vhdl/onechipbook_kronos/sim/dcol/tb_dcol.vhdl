-- tb_dcol: the Kronos core (OneChipBook/20K microcode) warm-boots from dcol_mem's image,
-- runs DOOM's column/span cases (SYS 10h / 11h), halts; the bench logs the cycle of every
-- write to MARK and then prints the sentinels and the whole destination area (2026-11-27).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.dcol_mem.all;

entity tb_dcol is
end tb_dcol;

architecture sim of tb_dcol is
    signal clk, rst : std_logic := '1';
    signal adr : std_logic_vector(19 downto 0);
    signal di, do : std_logic_vector(31 downto 0);
    signal we, stb, cyc, ack : std_logic := '0';
    signal halted, idle, lock : std_logic;
    signal done : boolean := false;
    signal mem : init_t(0 to NW - 1) := INIT;
    signal cycle : integer := 0;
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
        variable ln : line;
    begin
        if rising_edge(clk) then
            cycle <= cycle + 1;
            ack <= '0';
            if stb = '1' and cyc = '1' and ack = '0' then
                a := to_integer(unsigned(adr(14 downto 0)));
                if a >= NW then a := NW - 1; end if;       -- (the bench decodes 15 bits)
                if we = '1' then
                    mem(a) <= do;
                    if a = MARK then
                        write(ln, string'("mark ")); write(ln, to_integer(signed(do)));
                        write(ln, string'(" ")); write(ln, cycle); writeline(output, ln);
                    end if;
                end if;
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
        while idle /= '1' and halted /= '1' and cycles < 4000000 loop
            wait until rising_edge(clk); cycles := cycles + 1;
        end loop;
        for i in 0 to 200 loop wait until rising_edge(clk); end loop;
        write(ln, string'("cycles ")); write(ln, cycles); writeline(output, ln);
        for k in 0 to NCASE - 1 loop
            write(ln, string'("R ")); write(ln, RES + k); write(ln, string'(" "));
            write(ln, to_integer(signed(mem(RES + k)))); writeline(output, ln);
        end loop;
        for a in DEST to DEND - 1 loop
            write(ln, string'("D ")); write(ln, a); write(ln, string'(" "));
            write(ln, to_integer(signed(mem(a)))); writeline(output, ln);
        end loop;
        done <= true; wait;
    end process;
end sim;
