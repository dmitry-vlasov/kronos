-- igd_regs -- the IGD480's registers as its 1990 driver sees them (doc/GPU.md 14):
-- the card's memory words 1F0000h-1F00FFh, decoded by the top AHEAD of the SDRAM
-- and independent of GPU_WIN (the driver reads them). Word offsets:
--   00h SHIFT    write: the plane position shown top-left, ((row*512+col) << 10),
--                handed to vid_scan's IGD_SHIFT; read: that value with bit 0 =
--                in vertical blanking (the driver's init waits for a 0, then a 1)
--   0Fh LOCK     a scratch word the driver writes (TRUE/FALSE)              (r/w)
--   10h-1Fh PALET 16 colour words, ptrans-coded nibbles R | G<<4 | B<<8; any
--                write sets the "changed" flag                              (r/w)
--   20h pause    bit 0 = in vertical blanking -- the WHOLE blanking, lines
--                768..805 of the raster (38 lines, 786 us), not just the sync  (r)
--   21h PALSTAT  ours, not the driver's: bit 0 = a PALET word was written since
--                the last clear; any write clears it -- the palette daemon's
--                poll (step 4, the words go to the host's palette RAM)
--   others       read 0
-- stb is one clk pulse per access, like vid_scan's registers.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity igd_regs is
    port (
        clk, reset  : in  std_logic;
        adr         : in  std_logic_vector(7 downto 0);
        dat_i       : in  std_logic_vector(31 downto 0);
        dat_o       : out std_logic_vector(31 downto 0);
        stb         : in  std_logic;
        we          : in  std_logic;
        vblank      : in  std_logic;                        -- from vid_scan, clk domain
        shift_q     : in  std_logic_vector(31 downto 0);    -- vid_scan's IGD_SHIFT, read back
        shift_d     : out std_logic_vector(31 downto 0);    -- a SHIFT write, for vid_scan
        shift_we    : out std_logic;
        pal_changed : out std_logic);
end igd_regs;

architecture rtl of igd_regs is
    type pal_t is array (0 to 15) of std_logic_vector(31 downto 0);
    signal pal     : pal_t := (others => (others => '0'));
    signal lock    : std_logic_vector(31 downto 0) := (others => '0');
    signal changed : std_logic := '0';
    signal a       : integer range 0 to 255;
    signal pi      : integer range 0 to 15;
begin
    a  <= to_integer(unsigned(adr));
    pi <= to_integer(unsigned(adr(3 downto 0)));
    shift_d  <= dat_i;
    shift_we <= '1' when stb = '1' and we = '1' and a = 0 else '0';

    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                changed <= '0'; lock <= (others => '0');
            elsif stb = '1' and we = '1' then
                if a = 16#0F# then
                    lock <= dat_i;
                elsif a >= 16#10# and a <= 16#1F# then
                    pal(pi) <= dat_i; changed <= '1';
                elsif a = 16#21# then
                    changed <= '0';
                end if;
            end if;
        end if;
    end process;
    pal_changed <= changed;

    dat_o <= shift_q(31 downto 1) & vblank      when a = 0 else
             lock                                when a = 16#0F# else
             pal(pi)                             when a >= 16#10# and a <= 16#1F# else
             x"0000000" & "000" & vblank         when a = 16#20# else
             x"0000000" & "000" & changed        when a = 16#21# else
             (others => '0');
end rtl;
