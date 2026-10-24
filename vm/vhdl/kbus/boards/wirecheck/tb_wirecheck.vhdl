-- tb_wirecheck -- the wire-check against a modelled beacon: 13 lines carry the
-- right Cyclone number, one (pin 27) a WRONG one, one (pin 30) is stuck low;
-- pin 86 is idle as it should be. Reads the 20K's UART and checks the line.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_wirecheck is
end tb_wirecheck;

architecture sim of tb_wirecheck is
    signal clk : std_logic := '0';
    signal w   : std_logic_vector(14 downto 0) := (others => '1');
    signal txd : std_logic;
    signal finished : boolean := false;
    constant BIT_T : time := 1 sec / 2400;
    type int_arr is array (0 to 14) of integer;
    -- what the model puts on each 20K pin: the Cyclone number, 0 = idle, -1 = stuck low
    constant SEND : int_arr := (144, 178, 177, 176, 162, 163, 164, 999, 166, 167, -1, 169, 122, 123, 0);
    signal got : string(1 to 1000) := (others => ' ');
    signal got_len : integer := 0;
begin
    clk <= not clk after 18518 ps when not finished else '0';       -- 27 MHz

    g : for i in 0 to 14 generate
        beacon : process
            variable n : integer := SEND(i);
            variable msg : string(1 to 6);
            procedure send_byte(b : integer) is
            begin
                w(i) <= '0'; wait for BIT_T;
                for k in 0 to 7 loop
                    if (b / 2 ** k) mod 2 = 1 then w(i) <= '1'; else w(i) <= '0'; end if;
                    wait for BIT_T;
                end loop;
                w(i) <= '1'; wait for BIT_T;
            end procedure;
        begin
            if n = -1 then
                w(i) <= '0'; wait;
            elsif n = 0 then
                w(i) <= '1'; wait;
            else
                msg := "P" & character'val(48 + n / 100) & character'val(48 + (n / 10) mod 10)
                       & character'val(48 + n mod 10) & CR & LF;
                loop
                    for c in 1 to 6 loop
                        send_byte(character'pos(msg(c)));
                    end loop;
                    wait for 2 * BIT_T;
                    exit when finished;
                end loop;
                wait;
            end if;
        end process;
    end generate;

    dut : entity work.wirecheck_20k
        generic map (PERIOD_CLKS => 27000000 / 10)                  -- a report every 100 ms
        port map (clk => clk, w => w, uart_tx => txd);

    rx : process
        constant B : time := 1 sec / 115200;
        variable v : integer;
    begin
        wait until falling_edge(txd);
        wait for B / 2;
        v := 0;
        for k in 0 to 7 loop
            wait for B;
            if txd = '1' then v := v + 2 ** k; end if;
        end loop;
        wait for B / 2;
        if got_len < 1000 then
            got_len <= got_len + 1;
            got(got_len + 1) <= character'val(v);
        end if;
    end process;

    main : process
        variable l : string(1 to 1000);
        variable n : integer;
        constant WANT : string := "77:144 ok 76:178 ok 75:177 ok 74:176 ok 73:162 ok 72:163 ok 71:164 ok "
            & "27:999 !! 28:166 ok 29:167 ok 30:LOW !! 31:169 ok 41:122 ok 42:123 ok 86:--- ok | 02 WRONG" & CR & LF;
        variable found : boolean;
    begin
        wait for 350 ms;                                            -- reports at 100, 200, 300 ms
        n := got_len; l := got;
        for k in 1 to n loop                                        -- show it on one line
            if l(k) = CR or l(k) = LF then l(k) := '|'; end if;
        end loop;
        report "UART: " & l(1 to n) severity note;
        l := got;
        assert l(1 to n) /= (1 to n => ' ') report "FAIL: nothing on the UART" severity failure;
        found := false;
        for s in 1 to n - WANT'length + 1 loop
            if l(s to s + WANT'length - 1) = WANT then found := true; end if;
        end loop;
        assert found report "FAIL: the expected report line was not seen" severity failure;
        report "*** PASS (wire-check)" severity note;
        finished <= true;
        wait;
    end process;
end sim;
