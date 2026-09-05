library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;

-- ESP-01S <-> console-DB9 wire-through bridge (Cyclone EP1C12 / Quartus 11.0).
--
-- Standalone bring-up bitstream. It connects the console DB9 straight to the
-- ESP socket P15 with NO logic in between -- not a UART, a WIRE. Consequences:
--
--   * there is no baud rate to get wrong. 74880, 115200, anything: it passes.
--   * the PC's terminal, esptool, slattach and telnet all reach the ESP
--     THROUGH the OneChipBook, exactly as if it were plugged into the PC.
--   * the module sits in P15, so it runs off the board's own VCC33 rail --
--     the supply a USB-serial adapter's 3V3 pin cannot deliver during
--     association.
--
-- It also settles the last inferred fact in the chain, and the two directions
-- are settled INDEPENDENTLY, which is what makes the result readable:
--
--   ESP -> PC  FPGA 237. Confirmed from the netlist (NLUSBP1 = {P15.2 = TXD,
--              R184.2, U1.237}), so this pin is an ESP OUTPUT and the FPGA only
--              ever reads it. Seeing the ESP's boot banner proves this half.
--   PC -> ESP  FPGA 236. Inferred from naming symmetry only. If the inference
--              is wrong the pin simply goes nowhere, so driving it is harmless
--              -- the bridge just stays deaf in this direction, and the next
--              step is finding which pin really reaches P15 pin 7, not guessing.
--
-- There is deliberately NO "swap the pins" mode. 237 is a confirmed ESP output
-- and P15's lines carry no series resistance (R184/R185 are 10k pulls), so
-- driving it would put the FPGA and the ESP's transmitter in direct contention.
--
-- LED0 heartbeat, LED1 traffic from the PC, LED2 traffic from the ESP.

entity esp_bridge is
    port (
        clk      : in    std_logic;                     -- PIN_28, 21.47727 MHz
        rst_n    : in    std_logic;                     -- PIN_153
        led      : out   std_logic_vector(8 downto 0);
        uart_txd : out   std_logic;                     -- PIN_3,  DB9 -> PC
        uart_rxd : in    std_logic;                     -- PIN_2,  PC  -> DB9
        esp_rxd  : out   std_logic;                     -- PIN_236, ESP RXD (we drive)
        esp_txd  : in    std_logic                      -- PIN_237, ESP TXD (we read)
    );
end esp_bridge;

architecture rtl of esp_bridge is
    signal from_pc : std_logic;
    signal to_pc   : std_logic;
    signal hb      : std_logic_vector(23 downto 0) := (others => '0');
    -- 2**24 clocks at 21.47 MHz = ~780 ms: long enough for a human to see a
    -- single packet go past. 2**20 (~49 ms) was not.
    signal act_pc  : std_logic_vector(23 downto 0) := (others => '0');
    signal act_esp : std_logic_vector(23 downto 0) := (others => '0');
begin

    from_pc  <= uart_rxd;
    esp_rxd  <= from_pc;                                -- PC  -> ESP
    to_pc    <= esp_txd;                                -- ESP -> PC
    uart_txd <= to_pc;

    -- Stretch the idle-low periods so a human can see traffic on the LEDs;
    -- both lines idle HIGH, so a start bit is what lights them.
    process (clk)
    begin
        if rising_edge(clk) then
            hb <= hb + 1;
            if rst_n = '0' then
                act_pc <= (others => '0'); act_esp <= (others => '0');
            else
                if from_pc = '0' then act_pc <= (others => '1');
                elsif act_pc /= 0 then act_pc <= act_pc - 1; end if;
                if to_pc = '0' then act_esp <= (others => '1');
                elsif act_esp /= 0 then act_esp <= act_esp - 1; end if;
            end if;
        end if;
    end process;

    led(0) <= hb(22);
    led(1) <= '1' when act_pc  /= 0 else '0';
    led(2) <= '1' when act_esp /= 0 else '0';
    led(8 downto 3) <= (others => '0');

end rtl;
