library ieee;
use ieee.std_logic_1164.all;

-- Software reset for the ESP-01S WiFi module: one write from the OS pulls the
-- module's RST pin low for HOLD_CLKS clocks and releases it.
--
-- WHY. The SLIP link dies after heavy console traffic and, until now, only a
-- power cycle of the whole machine brought the ESP back. Its RST pin is wired
-- to the FPGA (contact 3 of the rear 2# DB9 -> FPGA 14 through the ribbon's
-- 100 R, see doc/ONECHIPBOOK_PINOUT.md), so the Kronos can reboot the module
-- by itself -- and, just as important, can TELL WHICH SIDE died: if a reset
-- revives the link the fault was in the module, if not it is on our side.
--
-- OPEN DRAIN, never push-pull. The ESP-01S has its own pull-up on RST, and
-- the line is also the module's power-on reset; the FPGA only ever pulls low
-- or lets go ('Z'). During the FPGA's own reset the line is released, so
-- configuring the FPGA does not reboot a module that was happily connected.
--
-- The ESP8266 needs RST low for well under a millisecond; 20 ms is chosen so
-- that a 'scope or a meter can see it and so that the OS, which reads `busy`
-- back, can watch the pulse end. A second write during the pulse restarts
-- the count (the pulse is extended, never shortened).

entity esp_reset is
    generic (
        HOLD_CLKS : integer := 515454        -- 20 ms at 25.77 MHz; the top computes it from CLK_HZ
    );
    port (
        clk   : in  std_logic;
        reset : in  std_logic;
        fire  : in  std_logic;               -- one-cycle pulse: start (or restart) a reset
        busy  : out std_logic;               -- '1' while RST is being held low
        rst_n : out std_logic                -- to the module: '0' or 'Z'
    );
end esp_reset;

architecture rtl of esp_reset is
    signal act : std_logic := '0';
    signal cnt : integer range 0 to HOLD_CLKS := 0;
begin
    rst_n <= '0' when act = '1' else 'Z';
    busy  <= act;

    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                act <= '0'; cnt <= 0;
            elsif fire = '1' then
                act <= '1'; cnt <= HOLD_CLKS;
            elsif act = '1' then
                if cnt = 0 then
                    act <= '0';
                else
                    cnt <= cnt - 1;
                end if;
            end if;
        end if;
    end process;
end rtl;
