-- tb_fm -- gpu_fm against fm_model.py: replays fm_stim.txt (fm_model.py gen),
-- one 'go' a PERIOD clocks (the real line at 51 MHz), the writes of sample n
-- before its go, the 'D' writes (registers the engine never reads) WHILE it
-- runs; logs every sample to fm_out.txt and the late count (must stay 0).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_fm is
    generic (PERIOD : natural := 1054);
end tb_fm;

architecture sim of tb_fm is
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal w_stb, c_stb, go : std_logic := '0';
    signal w_dat : std_logic_vector(16 downto 0) := (others => '0');
    signal c_dat : std_logic_vector(8 downto 0) := (others => '0');
    signal out_l, out_r : signed(15 downto 0);
    signal vol_o : std_logic_vector(7 downto 0);
    signal late_o : std_logic_vector(15 downto 0);
    signal done  : boolean := false;
begin
    clk <= not clk after 10 ns when not done else '0';

    dut : entity work.gpu_fm
        port map (clk => clk, reset => reset, w_stb => w_stb, w_dat => w_dat,
                  c_stb => c_stb, c_dat => c_dat, go => go,
                  q_stb => '0', q_dat => (others => '0'), qc_stb => '0', qc_dat => '0',
                  q_cnt => open, a_stb => open, a_dat => open,
                  out_l => out_l, out_r => out_r, vol_o => vol_o, late_o => late_o);

    process
        file fi : text open read_mode is "fm_stim.txt";
        file fo : text open write_mode is "fm_out.txt";
        variable li, lo : line;
        variable cmd : character;
        variable va, vd, k, n, nd, lates : integer;
        type dl_t is array (0 to 19) of integer;
        variable dl, dg : dl_t;
        variable used : integer;
        procedure tick(c : natural) is
        begin
            for i in 1 to c loop wait until rising_edge(clk); end loop;
        end procedure;
        procedure wr(adr, dat : integer) is
        begin
            w_dat <= std_logic_vector(to_unsigned(adr * 256 + dat, 17)); w_stb <= '1';
            tick(1); w_stb <= '0'; tick(2);
        end procedure;
    begin
        n := 0; nd := 0; lates := 0;
        tick(5); reset <= '0'; tick(5);
        while not endfile(fi) loop
            readline(fi, li);
            read(li, cmd);
            if cmd = 'S' then
                read(li, k);
                while n < k loop
                    go <= '1'; tick(1); go <= '0';
                    if nd > 0 then                  -- spread over the run: some meet the engine's writes
                        used := 1;
                        for i in 0 to nd - 1 loop
                            tick(dg(i)); wr(dl(i), 16#5A#); used := used + dg(i) + 3;
                        end loop;
                        tick(PERIOD - used);
                        nd := 0;
                    else
                        tick(PERIOD - 1);
                    end if;
                    write(lo, to_integer(out_l)); write(lo, ' '); write(lo, to_integer(out_r));
                    writeline(fo, lo);
                    n := n + 1;
                end loop;
            elsif cmd = 'W' then
                read(li, va); read(li, vd);
                wr(va, vd);
            elsif cmd = 'C' then
                read(li, vd);
                lates := lates + to_integer(unsigned(late_o));
                c_dat <= std_logic_vector(to_unsigned(vd, 9)); c_stb <= '1';
                tick(1); c_stb <= '0'; tick(2);
            elsif cmd = 'D' then
                read(li, va); read(li, vd);
                if nd < 20 then dl(nd) := va; dg(nd) := vd; nd := nd + 1; end if;
            end if;
        end loop;
        lates := lates + to_integer(unsigned(late_o));
        report "samples " & integer'image(n) & ", late " & integer'image(lates);
        done <= true;
        wait;
    end process;
end sim;
