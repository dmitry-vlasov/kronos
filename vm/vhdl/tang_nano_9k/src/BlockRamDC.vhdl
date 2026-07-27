library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Dual-CLOCK true dual-port block RAM for Gowin BSRAM.
--
-- src/BlockRam.vhdl is single-clock: DataCacheFM drives both its ports from the
-- same clock. psram_controller's burst buffer cannot -- one port belongs to the
-- 27 MHz CPU domain and the other to the 82.93 MHz PSRAM domain.
--
-- WHY THIS EXISTS AT ALL: the burst buffer was originally plain registers
-- indexed by entry and word, which made every access a 16:1 32-bit mux and cost
-- ~2,448 logic units -- pushing the phase-3 fit to 106% of the device. Moving
-- the same 512 bits into one BSRAM block removes the arrays and every mux over
-- them. It is the area version of the lesson phase 1 learned about timing
-- (doc/DESIGN.md section 4b): do not do wide indexed work in fabric.
--
-- SAFETY OF THE CROSSING: the two ports are never used at the same time. The
-- controller's req/ack handshake hands ownership of an entry to exactly one
-- domain at a time -- the CPU side waits in C_WAIT while the fast side works,
-- and the fast side sits in P_IDLE otherwise. There is no simultaneous access
-- to reconcile, so no mixed-port read-during-write hazard arises. That is a
-- PROTOCOL guarantee, not a hardware one: if the handshake is ever changed so
-- both sides can touch a line at once, this becomes undefined on Gowin exactly
-- as it is on Cyclone.
--
-- Read latency is one cycle per port (address registered, output unregistered),
-- matching src/BlockRam.vhdl. Write mode is output-held, the only mode Gowin's
-- DPB implements alongside write-through -- see the note in BlockRam.vhdl.

entity BlockRamDC is
    generic (
        ADDR_W : integer := 4;
        DATA_W : integer := 32
    );
    port (
        clka  : in  std_logic;
        ena   : in  std_logic;
        wea   : in  std_logic;
        aa    : in  std_logic_vector(ADDR_W-1 downto 0);
        dia   : in  std_logic_vector(DATA_W-1 downto 0);
        doa   : out std_logic_vector(DATA_W-1 downto 0);

        clkb  : in  std_logic;
        enb   : in  std_logic;
        web   : in  std_logic;
        ab    : in  std_logic_vector(ADDR_W-1 downto 0);
        dib   : in  std_logic_vector(DATA_W-1 downto 0);
        dob   : out std_logic_vector(DATA_W-1 downto 0)
    );
end BlockRamDC;

architecture gowin of BlockRamDC is
    type ram_t is array (0 to 2**ADDR_W - 1) of std_logic_vector(DATA_W-1 downto 0);
    shared variable ram : ram_t;
begin

    port_a : process (clka)
    begin
        if rising_edge(clka) then
            if ena = '1' then
                if wea = '1' then
                    ram(to_integer(unsigned(aa))) := dia;
                else
                    doa <= ram(to_integer(unsigned(aa)));
                end if;
            end if;
        end if;
    end process;

    port_b : process (clkb)
    begin
        if rising_edge(clkb) then
            if enb = '1' then
                if web = '1' then
                    ram(to_integer(unsigned(ab))) := dib;
                else
                    dob <= ram(to_integer(unsigned(ab)));
                end if;
            end if;
        end if;
    end process;

end architecture gowin;
