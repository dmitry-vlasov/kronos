-- kbus_alive -- is the bus master's clock running? A card must drive NOTHING on the
-- bus unless it is: with the host powered off, or running a bitstream without the
-- bus, a card that keeps driving its lines high pushes current through them into
-- the host's unpowered pins and half-powers the host (seen 2026-10-24). So a card
-- gates every output enable with `alive` and holds its bus logic in reset while
-- it is '0'.
--   alive = '1' while BCLK has toggled within the last LIMIT cycles of clk (the
--   card's own crystal clock), '0' from power-up until it does. BCLK runs at
--   1 to 13 MHz, so any LIMIT of a few microseconds' worth of clk is safe;
--   the default (256 clocks of a 27 MHz crystal = 9.5 us) ignores a missing
--   edge or two and reacts to a stopped clock within ten microseconds.
library ieee;
use ieee.std_logic_1164.all;

entity kbus_alive is
    generic (LIMIT : positive := 256);
    port (
        clk   : in  std_logic;
        bclk  : in  std_logic;                -- straight from the pin
        alive : out std_logic);
end kbus_alive;

architecture rtl of kbus_alive is
    signal s1, s2, s3 : std_logic := '0';
    signal cnt : integer range 0 to LIMIT := LIMIT;
    -- the synchronizer starts at '0' while the pin idles high on its pull-up:
    -- the 0->1 that walks through it on the third clock is not a BCLK edge
    -- (counting it made a card "alive" and drive REQ# for LIMIT clocks after
    -- every power-up, host on or off -- found by tb_kronos20k, 2026-10-25)
    signal warm : integer range 0 to 3 := 0;
begin
    process (clk)
    begin
        if rising_edge(clk) then
            s1 <= to_X01(bclk); s2 <= s1; s3 <= s2;
            if warm /= 3 then
                warm <= warm + 1;
            elsif s2 /= s3 then
                cnt <= 0;
            elsif cnt /= LIMIT then
                cnt <= cnt + 1;
            end if;
        end if;
    end process;
    alive <= '1' when cnt /= LIMIT else '0';
end rtl;
