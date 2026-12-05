-- tb_fmq -- gpu_fm's timed write queue (FMQ/FMQS) against fm_model.py qcheck:
-- fmq_stim.txt (fm_model.py qgen) = 'G n' (run until n lines went by), 'P delay
-- addr data' (push), 'F' (flush), 'Q' (log the count); every write the queue
-- makes is logged with the line count it was made in -> fmq_out.txt.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_fmq is
    generic (PERIOD : natural := 1054);
end tb_fmq;

architecture sim of tb_fmq is
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal go, q_stb, qc_stb, a_stb : std_logic := '0';
    signal q_dat : std_logic_vector(31 downto 0) := (others => '0');
    signal a_dat : std_logic_vector(16 downto 0);
    signal q_cnt : std_logic_vector(10 downto 0);
    signal lines : integer := 0;
    signal done  : boolean := false;
begin
    clk <= not clk after 10 ns when not done else '0';

    dut : entity work.gpu_fm
        port map (clk => clk, reset => reset, w_stb => '0', w_dat => (others => '0'),
                  c_stb => '0', c_dat => (others => '0'), go => go,
                  q_stb => q_stb, q_dat => q_dat, qc_stb => qc_stb, qc_dat => '1',
                  q_cnt => q_cnt, a_stb => a_stb, a_dat => a_dat,
                  out_l => open, out_r => open, vol_o => open, late_o => open);

    -- the lines: a go every PERIOD clocks while the script runs
    process
    begin
        wait until reset = '0';
        while not done loop
            for i in 1 to PERIOD - 1 loop wait until rising_edge(clk); end loop;
            go <= '1'; wait until rising_edge(clk); go <= '0';
            lines <= lines + 1;
        end loop;
        wait;
    end process;

    -- every write the queue makes, with the line count it was made in
    process
        file fo : text open write_mode is "fmq_out.txt";
        variable lo : line;
    begin
        loop
            wait until rising_edge(clk);
            exit when done;
            if a_stb = '1' then
                write(lo, string'("A ")); write(lo, lines); write(lo, ' ');
                write(lo, to_integer(unsigned(a_dat))); writeline(fo, lo);
            end if;
        end loop;
        wait;
    end process;

    process
        file fi : text open read_mode is "fmq_stim.txt";
        file fc : text open write_mode is "fmq_cnt.txt";
        variable li, lo : line;
        variable cmd : character;
        variable vd, va, vx, k : integer;
    begin
        for i in 1 to 5 loop wait until rising_edge(clk); end loop;
        reset <= '0';
        while not endfile(fi) loop
            readline(fi, li);
            read(li, cmd);
            if cmd = 'G' then
                read(li, k);
                while lines < k loop wait until rising_edge(clk); end loop;
                for i in 1 to 200 loop wait until rising_edge(clk); end loop;   -- clear of the line's go
            elsif cmd = 'P' then
                read(li, vd); read(li, va); read(li, vx);
                q_dat <= std_logic_vector(to_unsigned(vd, 15)) & std_logic_vector(to_unsigned(va * 256 + vx, 17));
                q_stb <= '1'; wait until rising_edge(clk); q_stb <= '0';
                wait until rising_edge(clk); wait until rising_edge(clk);
            elsif cmd = 'F' then
                qc_stb <= '1'; wait until rising_edge(clk); qc_stb <= '0';
                wait until rising_edge(clk);
            elsif cmd = 'Q' then                   -- after the zero-delay writes drained (4 clocks each)
                for i in 1 to 300 loop wait until rising_edge(clk); end loop;
                write(lo, lines); write(lo, ' '); write(lo, to_integer(unsigned(q_cnt))); writeline(fc, lo);
            end if;
        end loop;
        done <= true;
        wait;
    end process;
end sim;
