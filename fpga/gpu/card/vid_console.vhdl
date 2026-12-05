-- vid_console -- the text console as a video SOURCE on the card (GPU.md 4, step 2c).
--
-- The OneChipBook's vga_console, moved here unchanged, fed by con_rx from the
-- host's CON_TX wire, and its pixels turned into palette INDEXES for the return
-- path: the console draws white on black, so VD is 0xFF for ink and 0x00 for
-- background (RGB332 packing of its 6-bit outputs; the host's default palette
-- is RGB332, so no software is needed for the picture to be right). HS, VS and
-- VD leave through one register stage so they share the same alignment to the
-- pixel clock; the host samples them on the centre-aligned PCLK (GPU.md 3).
library ieee;
use ieee.std_logic_1164.all;

entity vid_console is
    generic (
        CLK_HZ : positive := 64800000;
        BAUD   : positive := 57600);
    port (
        pclk   : in  std_logic;
        reset  : in  std_logic;
        rxd    : in  std_logic;                        -- CON_TX from the host
        hs     : out std_logic;
        vs     : out std_logic;
        vd     : out std_logic_vector(7 downto 0);
        -- for the heartbeat / status: a frame pulse (one pclk, at the start of vsync)
        frame  : out std_logic);
end vid_console;

architecture rtl of vid_console is
    signal ch      : std_logic_vector(7 downto 0);
    signal ch_tog  : std_logic;
    signal hsync, vsync : std_logic;
    signal r, g, b : std_logic_vector(5 downto 0);
    signal vs_d    : std_logic := '1';
begin
    rx : entity work.con_rx
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => pclk, reset => reset, rxd => rxd, byte => ch, tog => ch_tog);

    con : entity work.vga_console
        port map (pclk => pclk, reset => reset, ch => ch, ch_tog => ch_tog,
                  hsync => hsync, vsync => vsync, r => r, g => g, b => b);

    process (pclk)
    begin
        if rising_edge(pclk) then
            hs <= hsync;
            vs <= vsync;
            vd <= r(5 downto 3) & g(5 downto 3) & b(5 downto 4);
            vs_d <= vsync;
            frame <= vs_d and not vsync;               -- vsync is negative: its falling edge
        end if;
    end process;
end rtl;
