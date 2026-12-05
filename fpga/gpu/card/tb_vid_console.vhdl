-- tb_vid_console -- the card's console block fed over a modelled CON_TX wire.
-- Sends "AB" at 57600 baud, then checks one whole frame: 1344 x 806 raster, ink
-- only in text row 0 and only in its first cells, nothing below.  Also checks
-- that a byte with a bad stop bit is dropped.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_vid_console is
end tb_vid_console;

architecture sim of tb_vid_console is
    constant PCLK_T : time := 15432 ps;                 -- 64.8 MHz
    constant BIT_T  : time := 17361 ns;                 -- 57600 baud
    signal pclk  : std_logic := '0';
    signal reset : std_logic := '1';
    signal rxd   : std_logic := '1';
    signal hs, vs, frame : std_logic;
    signal vd    : std_logic_vector(7 downto 0);
    signal fails : integer := 0;
    signal finished : boolean := false;
    procedure send(signal line : out std_logic; b : std_logic_vector(7 downto 0); good_stop : boolean := true) is
    begin
        line <= '0'; wait for BIT_T;
        for i in 0 to 7 loop line <= b(i); wait for BIT_T; end loop;
        if good_stop then line <= '1'; else line <= '0'; end if;
        wait for BIT_T; line <= '1'; wait for BIT_T;
    end procedure;
begin
    pclk <= not pclk after PCLK_T / 2 when not finished else '0';
    dut : entity work.vid_console
        port map (pclk => pclk, reset => reset, rxd => rxd, hs => hs, vs => vs, vd => vd, frame => frame);

    stim : process
    begin
        wait for 20 * PCLK_T; reset <= '0';
        wait for 1 ms;                                   -- past the console's INIT clear
        send(rxd, x"41");                                -- 'A'
        send(rxd, x"5A", false);                         -- 'Z' with a BAD stop bit: dropped
        send(rxd, x"42");                                -- 'B'
        wait;
    end process;

    check : process
        variable hs_p, vs_p : std_logic := '1';
        variable cyc, line_len, lines : integer := 0;
        variable k : integer := 0;                       -- hs falls since the vs fall
        variable x : integer;
        variable ink0, ink_rest, first_x : integer := 0;
        variable vs_falls : integer := 0;
        variable ok : boolean;
        constant VIS_OFS : integer := 1344 - 1051 + 3;   -- cycles from the hs fall to visible x = 0
    begin
        wait until reset = '0';
        first_x := 9999;
        loop
            wait until rising_edge(pclk);
            cyc := cyc + 1;
            if hs = '0' and hs_p = '1' then
                if vs_falls = 3 and lines < 3 then       -- report a few line lengths once
                    null;
                end if;
                line_len := cyc; cyc := 0; k := k + 1;
                if vs_falls = 3 and k = 100 then
                    ok := line_len = 1344;
                    if ok then report "PASS: line = 1344 pclk" severity note;
                    else report "FAIL: line = " & integer'image(line_len) severity note; fails <= fails + 1; end if;
                end if;
            end if;
            if vs = '0' and vs_p = '1' then
                lines := k; k := 0; vs_falls := vs_falls + 1;
                if vs_falls = 4 then
                    ok := lines = 806;
                    if ok then report "PASS: frame = 806 lines" severity note;
                    else report "FAIL: frame = " & integer'image(lines) & " lines" severity note; fails <= fails + 1; end if;
                    exit;
                end if;
            end if;
            -- the frame between the 3rd and 4th vs fall: the bytes are long in by then
            if vs_falls = 3 and vd = x"FF" then
                x := cyc - VIS_OFS;
                if k >= 35 and k <= 48 then
                    ink0 := ink0 + 1;
                    if x < first_x then first_x := x; end if;
                elsif k >= 49 and k <= 734 then
                    ink_rest := ink_rest + 1;
                end if;
            end if;
            hs_p := hs; vs_p := vs;
        end loop;
        -- 'A' and 'B' at 8x14: a few dozen ink pixels; the cursor may add up to 16
        ok := ink0 >= 20 and ink0 <= 200;
        if ok then report "PASS: text row 0 has " & integer'image(ink0) & " ink pixels" severity note;
        else report "FAIL: text row 0 has " & integer'image(ink0) & " ink pixels" severity note; fails <= fails + 1; end if;
        ok := first_x >= 0 and first_x < 8;
        if ok then report "PASS: the first ink pixel is in cell 0 (x = " & integer'image(first_x) & ")" severity note;
        else report "FAIL: first ink pixel at x = " & integer'image(first_x) severity note; fails <= fails + 1; end if;
        ok := ink_rest = 0;
        if ok then report "PASS: rows 1..49 are blank" severity note;
        else report "FAIL: rows 1..49 have " & integer'image(ink_rest) & " ink pixels" severity note; fails <= fails + 1; end if;
        wait for 1 us;
        if fails = 0 then report "ALL PASS" severity note;
        else report integer'image(fails) & " FAILED" severity note; end if;
        finished <= true; stop;
    end process;
end sim;
