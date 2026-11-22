-- tb_walk -- walk_ocb -> a modelled carrier -> walk_20k. The model wires every host
-- line to its 20K pad as in doc/BUS.md 5b, with VLD# on contact 37 -> pad 48 OPEN,
-- contact 39 (177) and contact 3 (124) unconnected. Prints the 20K's lines.
library ieee;
use ieee.std_logic_1164.all;

entity tb_walk is
end tb_walk;

architecture sim of tb_walk is
    signal clk0, clk1 : std_logic := '0';
    signal finished : boolean := false;
    signal hw : std_logic_vector(27 downto 0);                -- host lines
    signal p  : std_logic_vector(33 downto 0);                -- 20K pads, order of walk_20k PADS
    signal tx0, tx1 : std_logic;
begin
    clk0 <= not clk0 after 23280 ps when not finished else '0';
    clk1 <= not clk1 after 18518 ps when not finished else '0';
    host : entity work.walk_ocb
        generic map (BAUD => 57600, STEP => 21477270 / 100)    -- 10 ms steps
        port map (clk => clk0, led => open, uart_txd => tx0, w => hw);
    -- PADS = (77, 76, 75, 74, 73, 72, 71, 27, 28, 29, 30, 31, 41, 42, 48, 86)
    -- host PINS = (144, 162..169, 175, 176, 177, 178, 122, 123, 124)
    p(0)  <= hw(0);                       -- 77  <- 144 BCLK
    p(1)  <= hw(12);                      -- 76  <- 178 FRAME#
    p(2)  <= 'H';                         -- 75  <- (nothing now)
    p(3)  <= hw(10);                      -- 74  <- 176 RDY#
    p(4)  <= hw(1); p(5) <= hw(2); p(6) <= hw(3);           -- 73 72 71 <- 162 163 164
    p(7)  <= hw(4); p(8) <= hw(5); p(9) <= hw(6); p(10) <= hw(7); p(11) <= hw(8);  -- 27..31 <- 165..169
    p(12) <= hw(13);                      -- 41  <- 122 REQ1#
    p(13) <= hw(14);                      -- 42  <- 123 GNT1#
    p(14) <= 'H';                         -- 48  <- 175 VLD#: OPEN (the fault)
    p(15) <= 'H';                         -- 86  <- 153 RESET, not driven
    -- the video return path + CON_TX, CARRIER-WIRING.md 1: pads 26 49 15 16 17 18 19 20 25 79 54 55
    -- <- host 128 131 132 133 134 135 136 137 138 139 140 141, all present; VD3 and VD4 SWAPPED on purpose
    vid : for i in 16 to 27 generate
        p(i) <= hw(i) when i /= 21 and i /= 22 else hw(43 - i);   -- 21<->22: pads 18/19 cross-wired
    end generate;
    p(33 downto 28) <= (others => 'H');                        -- the spare pads: nothing on them
    dut : entity work.walk_20k
        generic map (SETTLE => 27000000 / 2000)
        port map (clk => clk1, w => p, uart_tx => tx1);
    rx : process
        constant B : time := 1 sec / 115200;
        variable v : integer; variable l : string(1 to 80); variable k : integer := 0;
    begin
        wait until falling_edge(tx1);
        wait for B / 2; v := 0;
        for i in 0 to 7 loop wait for B; if tx1 = '1' then v := v + 2 ** i; end if; end loop;
        wait for B / 2;
        if v = 10 then report "20K: " & l(1 to k) severity note; k := 0;
        elsif v /= 13 and k < 80 then k := k + 1; l(k) := character'val(v); end if;
    end process;
    stop : process
    begin
        wait for 720 ms; finished <= true; wait;
    end process;
end sim;
