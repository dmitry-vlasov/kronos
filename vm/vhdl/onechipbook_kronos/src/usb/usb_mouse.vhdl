-- usb_mouse: a USB mouse on the OneChipBook's Type-A socket (FPGA 239 = D+, 238 = D-;
-- the socket's pin 1 carries 5 V, measured 2026-11-26), for the CPU as two I/O registers.
--
-- The low-speed host is usb_ukp (nand2mario's usb_hid_host in VHDL). It needs 12 MHz; the
-- host's oscillator reaches only PLL_1 and both of its outputs are taken (the CPU clock and
-- the video clock), so a phase accumulator makes a 12 MHz average CLOCK ENABLE from clk:
-- the jitter is one clk period (39 ns at 25.77 MHz), 6 % of a low-speed bit; the core
-- samples a bit 4 ticks after an edge, so that is harmless.
--
-- Registers (word reads; writes ignored), at the I/O offsets OneChipBook decodes:
--   +0 STATUS  bits 1:0 device type (0 none, 1 keyboard, 2 MOUSE, 3 gamepad)
--              bit 4 conerr (no answer for ~1 s), bits 15:8 buttons (bit 8 left,
--              9 right, 10 middle), bits 23:16 the number of reports so far (wraps)
--   +1 MOTION  bits 15:0 dx, 31:16 dy, signed sums of every report since the last
--              read of this register, which clears them (USB convention: +dy = DOWN)
-- A driver polls MOTION at its own pace (50 Hz is plenty), so no interrupt is needed.
--
-- D+/D- have no 15 kOhm pull-downs on this board as far as is known (and a Cyclone has no
-- weak pull-down): with nothing plugged in the lines float. The core only reacts to a
-- device that pulls D- up (low speed), so a floating bus at worst looks "connected" and
-- times out (conerr) -- the registers then say type 0.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity usb_mouse is
    generic (CLK_HZ : integer := 25772727);
    port (
        clk, reset : in    std_logic;
        usb_dp     : inout std_logic;
        usb_dm     : inout std_logic;
        reg_adr    : in    std_logic;                    -- 0 STATUS, 1 MOTION
        reg_rd     : in    std_logic;                    -- one-cycle read strobe (MOTION: cleared one cycle later)
        reg_dat_o  : out   std_logic_vector(31 downto 0));
end usb_mouse;

architecture rtl of usb_mouse is
    constant CLK_KHZ : integer := CLK_HZ / 1000;
    signal acc    : integer range 0 to CLK_KHZ + 12000 := 0;
    signal ce     : std_logic := '0';
    signal dp_s, dm_s : std_logic_vector(1 downto 0) := "00";
    signal dp_o, dm_o, oe : std_logic;
    signal typ    : std_logic_vector(1 downto 0);
    signal rep, conerr, rst_n : std_logic;
    signal btn    : std_logic_vector(7 downto 0);
    signal dx, dy : signed(7 downto 0);
    signal sx, sy : signed(15 downto 0) := (others => '0');
    signal nrep   : unsigned(7 downto 0) := (others => '0');
    signal clr    : std_logic := '0';
    -- a pull-up reads as '1' in simulation ('H'); synthesis sees only '1'
    function hi(v : std_logic) return std_logic is
    begin if v = '1' or v = 'H' then return '1'; else return '0'; end if; end;
begin
    -- 12 MHz on average: add 12000 every clock, tick and subtract the clock in kHz on overflow
    -- (25772 for 25.772727 MHz: 12.0003 MHz, 0.003 % fast; USB low speed allows 1.5 %)
    process (clk)
    begin
        if rising_edge(clk) then
            if acc + 12000 >= CLK_KHZ then
                acc <= acc + 12000 - CLK_KHZ; ce <= '1';
            else
                acc <= acc + 12000; ce <= '0';
            end if;
            dp_s <= dp_s(0) & hi(usb_dp);                -- two flops against metastability
            dm_s <= dm_s(0) & hi(usb_dm);
        end if;
    end process;

    rst_n <= not reset;
    ukp : entity work.usb_ukp
        port map (clk => clk, ce => ce, rst_n => rst_n,
                  dp_i => dp_s(1), dm_i => dm_s(1), dp_o => dp_o, dm_o => dm_o, oe => oe,
                  typ => typ, rep => rep, btn => btn, dx => dx, dy => dy, conerr => conerr);

    usb_dp <= dp_o when oe = '1' else 'Z';
    usb_dm <= dm_o when oe = '1' else 'Z';

    process (clk)
        variable ax, ay : signed(15 downto 0);
    begin
        if rising_edge(clk) then
            ax := sx; ay := sy;
            -- MOTION is read combinationally in the cycle after the strobe (when io_ack takes
            -- the data) and cleared at the end of that cycle: nothing can slip in between
            clr <= reg_rd and reg_adr;
            if clr = '1' then ax := (others => '0'); ay := (others => '0'); end if;
            -- rep stays '1' for one ce period (several clocks): count it once, on ce
            if rep = '1' and ce = '1' and typ = "10" then
                ax := ax + resize(dx, 16); ay := ay + resize(dy, 16);
                nrep <= nrep + 1;
            end if;
            if reset = '1' then sx <= (others => '0'); sy <= (others => '0'); nrep <= (others => '0');
            else sx <= ax; sy <= ay; end if;
        end if;
    end process;

    reg_dat_o <= x"00" & std_logic_vector(nrep) & btn & "000" & conerr & "00" & typ when reg_adr = '0' else
                 std_logic_vector(sy) & std_logic_vector(sx);
end rtl;
