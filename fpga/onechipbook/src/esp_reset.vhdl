library ieee;
use ieee.std_logic_1164.all;

-- Software reset for the ESP-01S WiFi module: one write from the OS pulls the
-- module's RST pin low for HOLD_CLKS clocks and releases it -- or holds it
-- low until told to let go.
--
-- WHY. The SLIP link dies after heavy console traffic and, until now, only a
-- power cycle of the whole machine brought the ESP back. Its RST pin is wired
-- to the FPGA (contact 3 of the rear 2# DB9 -> one of FPGA 12..16 through the
-- ribbon's 100 R, see doc/ONECHIPBOOK_PINOUT.md), so the Kronos can reboot the
-- module by itself -- and, just as important, can TELL WHICH SIDE died: if a
-- reset revives the link the fault was in the module, if not it is on our side.
--
-- WHY A MASK OF PINS. The DB9 contact -> FPGA pin map for that connector was
-- a ribbon-order CONVENTION, and the first pulse on FPGA 14 (2026-09-14)
-- produced no boot banner from the module. Rather than one reflash per guess,
-- the register carries a mask over all five spare lines of the 2# DB9 --
-- bit 0 = FPGA 14, 1 = FPGA 12, 2 = FPGA 13, 3 = FPGA 15, 4 = FPGA 16 -- so
-- the wire is found from the shell (`esprst all`, then bisect). Pulling an
-- unconnected DB9 contact low is harmless; the RTC lines (FPGA 8, 11) are
-- deliberately NOT in the mask.
--
-- OPEN DRAIN, never push-pull. The ESP-01S has its own pull-up on RST, and
-- the line is also the module's power-on reset; the FPGA only ever pulls low
-- or lets go ('Z'). During the FPGA's own reset every line is released, so
-- configuring the FPGA does not reboot a module that was happily connected.
--
-- The ESP8266 needs RST low for well under a millisecond; 20 ms is chosen so
-- that a 'scope or a meter can see it and so that the OS, which reads `busy`
-- back, can watch the pulse end. HOLD keeps the line low until a write with
-- an empty mask (a meter on the DB9 then reads 0 V on the driven contact).
-- A second write during the pulse restarts the count.

entity esp_reset is
    generic (
        HOLD_CLKS : integer := 515454;       -- 20 ms at 25.77 MHz; the top computes it from CLK_HZ
        NPINS     : integer := 5
    );
    port (
        clk     : in  std_logic;
        reset   : in  std_logic;
        fire    : in  std_logic;                            -- one-cycle pulse: a register write
        mask_in : in  std_logic_vector(NPINS-1 downto 0);   -- which lines; all zero = release
        hold_in : in  std_logic;                            -- '1' = no automatic release
        busy    : out std_logic;                            -- '1' while any line is held low
        mask_q  : out std_logic_vector(NPINS-1 downto 0);   -- the mask being driven
        rst_n   : out std_logic_vector(NPINS-1 downto 0)    -- to the lines: '0' or 'Z'
    );
end esp_reset;

architecture rtl of esp_reset is
    signal act  : std_logic := '0';
    signal hold : std_logic := '0';
    signal mask : std_logic_vector(NPINS-1 downto 0) := (others => '0');
    signal cnt  : integer range 0 to HOLD_CLKS := 0;
    constant ZEROS : std_logic_vector(NPINS-1 downto 0) := (others => '0');
begin
    drive : for i in 0 to NPINS-1 generate
        rst_n(i) <= '0' when act = '1' and mask(i) = '1' else 'Z';
    end generate;
    busy   <= act;
    mask_q <= mask;

    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                act <= '0'; hold <= '0'; cnt <= 0; mask <= (others => '0');
            elsif fire = '1' then
                if mask_in = ZEROS then
                    act <= '0'; hold <= '0';                -- release (ends a hold too)
                else
                    mask <= mask_in; hold <= hold_in;
                    act  <= '1'; cnt <= HOLD_CLKS;
                end if;
            elsif act = '1' and hold = '0' then
                if cnt = 0 then
                    act <= '0';
                else
                    cnt <= cnt - 1;
                end if;
            end if;
        end if;
    end process;
end rtl;
