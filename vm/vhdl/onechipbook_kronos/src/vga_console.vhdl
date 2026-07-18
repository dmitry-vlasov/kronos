library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- VGA text console for the OneChipBook: renders the OS console byte stream
-- (the DL11 TX bytes) as 64x30 characters of 8x16 white-on-black text.
--
-- WHY a text console and not the 5.0 framebuffer: 5.0/vga/ADV7125 scans an
-- 800x600 24bpp framebuffer out of main memory, which needs ~86 MB/s. This
-- board's 16-bit SDRAM at 21.5 MHz peaks near 43 MB/s and is already busy
-- serving the CPU, so that design cannot fit here. Rendering the console byte
-- stream instead costs no memory bandwidth at all, needs no change to the OS,
-- and gives us the thing we actually lack: somewhere to READ the console. (The
-- board's DB9s are a dead end -- capacitive crosstalk, see the uart_beacon
-- commit -- so this is the only usable console output.)
--
-- CLOCKING: the 21.47727 MHz system clock is used DIRECTLY as the pixel clock,
-- with no PLL. 640x480@60 would need 25.175 MHz, but a PLL would put the SDRAM
-- clock at risk (read_lat=3 was tuned by hand on this board and the capture
-- window is narrow), and GHDL cannot elaborate altpll. Instead the line is
-- timed to STANDARD VGA rates with a narrower active area:
--     line  = 682 px @ 21.47727 MHz -> 31.49 kHz  (VGA spec 31.469 kHz)
--     frame = 525 lines             -> 59.98 Hz   (VGA spec 59.94 Hz)
--     hsync = 82 px = 3.82 us       (VGA spec 3.813 us)
-- Both rates and the sync width are within ~0.1% of spec, so any VGA monitor
-- locks; only the visible width differs (512 px instead of 640). Sync polarity
-- is negative on both, as 640x480@60 requires.
--
-- The horizontal counter starts 2 pixels BEFORE the visible area so the
-- character/glyph fetch pipeline (text RAM -> font ROM, one registered cycle
-- each) is already primed when the first pixel is due.

entity vga_console is
    generic (
        COLS : integer := 64;
        ROWS : integer := 30);
    port (
        clk    : in  std_logic;                     -- 21.47727 MHz = pixel clock
        reset  : in  std_logic;
        ch     : in  std_logic_vector(7 downto 0);  -- console byte
        ch_stb : in  std_logic;                     -- 1-cycle strobe with ch
        hsync  : out std_logic;
        vsync  : out std_logic;
        r      : out std_logic_vector(5 downto 0);
        g      : out std_logic_vector(5 downto 0);
        b      : out std_logic_vector(5 downto 0));
end vga_console;

architecture Behaviour of vga_console is

    -- horizontal: 3 warm-up + 512 visible + 15 front + 82 sync + 70 back = 682
    -- (the warm-up pixels are the tail of the back porch, so the real back
    -- porch is 73 -- they exist only to prime the fetch pipeline)
    --
    -- H_VIS_S is 3, not 2, because the glyph byte is REGISTERED into `shifter`:
    -- the load happens at fx(2:0)="010" (fx=8k+2) so column k's first pixel only
    -- emerges at fx=8k+3. Declaring the window from 2 would blank the final
    -- pixel column of character 63 (it would land on fx=514, one past the end).
    -- Verified against the rendered pixel dump in tb_vga_console.
    constant H_VIS_S : integer := 3;
    constant H_VIS_E : integer := 515;
    constant H_SYN_S : integer := 530;
    constant H_SYN_E : integer := 612;
    constant H_TOT   : integer := 682;
    -- vertical: 480 visible + 10 front + 2 sync + 33 back = 525
    constant V_VIS_E : integer := 480;
    constant V_SYN_S : integer := 490;
    constant V_SYN_E : integer := 492;
    constant V_TOT   : integer := 525;

    signal fx      : std_logic_vector(9 downto 0) := (others => '0');  -- 0..681
    signal vy      : std_logic_vector(9 downto 0) := (others => '0');  -- 0..524
    signal frame   : std_logic_vector(5 downto 0) := (others => '0');  -- cursor blink

    -- text RAM: 2048 x 8 (only COLS*ROWS used) -- one write port, one read port
    type text_ram_t is array(0 to 2047) of std_logic_vector(7 downto 0);
    signal tram    : text_ram_t;
    signal char_q  : std_logic_vector(7 downto 0);
    signal rd_addr : std_logic_vector(10 downto 0);
    signal wr_addr : std_logic_vector(10 downto 0);
    signal wr_data : std_logic_vector(7 downto 0);
    signal wr_en   : std_logic;

    signal font_addr : std_logic_vector(10 downto 0);
    signal font_q    : std_logic_vector(7 downto 0);
    signal shifter   : std_logic_vector(7 downto 0) := (others => '0');

    -- scroll is a circular row window: screen row s shows physical row
    -- (top_row + s) mod ROWS, so scrolling costs ONE increment plus clearing
    -- the row that rotates in -- never a 1920-byte copy.
    signal top_row   : std_logic_vector(4 downto 0) := (others => '0');
    signal cur_row   : std_logic_vector(4 downto 0) := (others => '0');  -- PHYSICAL row
    signal cur_col   : std_logic_vector(5 downto 0) := (others => '0');
    signal phys_row  : std_logic_vector(4 downto 0);
    signal scr_row   : std_logic_vector(4 downto 0);

    -- ANSI/CSI parser. The OS's terminal driver (sys/drvvm/TT2ANSI.m) drives
    -- the console with escape sequences; without a parser they printed as
    -- literal "[50H" litter all over the screen.
    type estate_t is (E_NONE, E_ESC, E_CSI);
    signal estate    : estate_t := E_NONE;
    signal p0, p1    : integer range 0 to 255 := 0;
    signal pn        : integer range 0 to 1 := 0;   -- which parameter
    signal erase_end : std_logic_vector(6 downto 0) := (others => '0');

    type wstate_t is (INIT, IDLE, CLEAR, ERASE);
    signal wstate    : wstate_t := INIT;
    signal clr_addr  : std_logic_vector(10 downto 0) := (others => '0');
    signal clr_col   : std_logic_vector(6 downto 0) := (others => '0');
    signal clr_row   : std_logic_vector(4 downto 0) := (others => '0');
    -- a byte arriving while a row is being cleared is held here (64 clear
    -- cycles = 3 us, versus ~175 us per byte at 57600 baud, so this is
    -- essentially never used -- but dropping console output is not acceptable)
    signal pend      : std_logic_vector(7 downto 0) := (others => '0');
    signal pend_v    : std_logic := '0';

    signal col_disp : std_logic_vector(9 downto 0);   -- pixel column being SHOWN
    signal h_active, v_active, active : std_logic;
    signal pix, cursor_on : std_logic;
    signal cur_scr   : integer range 0 to 63;
    signal ch_in     : std_logic_vector(7 downto 0);

    -- screen row -> physical row through the scroll window
    function scr_to_phys_f(s_row, t_row : integer) return integer is
        variable r : integer;
    begin
        r := s_row + t_row;
        if r >= ROWS then r := r - ROWS; end if;
        return r;
    end function;
    signal ch_go     : std_logic;

begin

    -- ---------------------------------------------------------------- timing
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                fx <= (others => '0'); vy <= (others => '0');
            elsif fx = H_TOT - 1 then
                fx <= (others => '0');
                if vy = V_TOT - 1 then
                    vy <= (others => '0');
                    frame <= frame + 1;
                else
                    vy <= vy + 1;
                end if;
            else
                fx <= fx + 1;
            end if;
        end if;
    end process;

    hsync <= '0' when (fx >= H_SYN_S and fx < H_SYN_E) else '1';   -- negative
    vsync <= '0' when (vy >= V_SYN_S and vy < V_SYN_E) else '1';   -- negative

    h_active <= '1' when (fx >= H_VIS_S and fx < H_VIS_E) else '0';
    v_active <= '1' when vy < V_VIS_E else '0';
    active   <= h_active and v_active;

    -- ------------------------------------------------------ fetch pipeline
    -- screen row -> physical row through the circular scroll window
    scr_row  <= vy(8 downto 4);
    phys_row <= scr_row + top_row when (scr_row + top_row) < ROWS
                else (scr_row + top_row) - ROWS;

    -- fx(8 downto 3) is the column being FETCHED; its glyph is loaded into the
    -- shifter at fx(2 downto 0)="010", exactly when that column becomes visible.
    rd_addr <= phys_row & fx(8 downto 3);

    -- fold anything outside 0x20..0x7E to a space, so the ROM is never indexed
    -- out of its 95-glyph range
    font_addr <= (char_q(6 downto 0) - 32) & vy(3 downto 0)
                 when (char_q >= x"20" and char_q <= x"7E")
                 else (others => '0');

    process (clk)
    begin
        if rising_edge(clk) then
            if wr_en = '1' then
                tram(conv_integer(wr_addr)) <= wr_data;
            end if;
            -- read-during-write on the same address is undefined on an M4K, but
            -- here it can only mis-colour one character for one frame
            char_q <= tram(conv_integer(rd_addr));
        end if;
    end process;

    font : entity work.font_rom
        port map (clk => clk, addr => font_addr, data => font_q);

    process (clk)
    begin
        if rising_edge(clk) then
            if fx(2 downto 0) = "010" then
                shifter <= font_q;
            else
                shifter <= shifter(6 downto 0) & '0';
            end if;
        end if;
    end process;

    -- blinking underline cursor on the cell the next character will occupy.
    -- Compare against the DISPLAYED column, not fx(8 downto 3): fx runs to 681,
    -- so fx(8 downto 3) drops bit 9 and matches again 512 pixels later -- which
    -- put a second cursor at the right-hand edge of the screen (fx 512..514 are
    -- still inside the visible window). Subtracting H_VIS_S first keeps the
    -- comparison inside 0..511 for the whole visible line, so it is unique.
    -- fx < H_VIS_S underflows here, but `active` masks those pixels anyway.
    col_disp  <= fx - H_VIS_S;
    cursor_on <= '1' when frame(5) = '1' and phys_row = cur_row and
                          col_disp(8 downto 3) = cur_col and vy(3 downto 0) >= 14
                 else '0';

    pix <= (shifter(7) or cursor_on) and active;

    r <= (others => pix);
    g <= (others => pix);
    b <= (others => pix);

    -- ------------------------------------------------------- console writer
    -- take a new byte, or the one held while a row was being cleared
    ch_in <= pend when pend_v = '1' else ch;
    ch_go <= '1' when (wstate = IDLE and (ch_stb = '1' or pend_v = '1')) else '0';

    -- cursor's SCREEN row (escape sequences address the screen, while cur_row
    -- is a PHYSICAL row inside the circular scroll window)
    cur_scr <= conv_integer(cur_row) - conv_integer(top_row) when cur_row >= top_row
               else conv_integer(cur_row) - conv_integer(top_row) + ROWS;

    process (clk)
        variable nrow : std_logic_vector(4 downto 0);
        variable nl   : boolean;
        variable scr  : integer range 0 to 63;
        variable col  : integer range 0 to 63;
    begin
        if rising_edge(clk) then
            if reset = '1' then
                wstate <= INIT; clr_addr <= (others => '0');
                top_row <= (others => '0'); cur_row <= (others => '0');
                cur_col <= (others => '0'); pend_v <= '0';
                wr_en <= '0';
            else
                wr_en <= '0';
                -- hold a byte that arrives while we are busy clearing
                if ch_stb = '1' and wstate /= IDLE then
                    pend <= ch; pend_v <= '1';
                end if;

                case wstate is
                    when INIT =>
                        -- blank the whole RAM once at reset
                        wr_en <= '1'; wr_addr <= clr_addr; wr_data <= x"20";
                        if clr_addr = 2047 then
                            wstate <= IDLE;
                        else
                            clr_addr <= clr_addr + 1;
                        end if;

                    when CLEAR =>
                        -- blank the single row that just rotated in
                        wr_en <= '1';
                        wr_addr <= clr_row & clr_col(5 downto 0);
                        wr_data <= x"20";
                        if clr_col = COLS - 1 then
                            wstate <= IDLE;
                        else
                            clr_col <= clr_col + 1;
                        end if;

                    when ERASE =>
                        -- blank cur_col..erase_end on the cursor's row (ESC[K,
                        -- ESC[nX). One column per cycle, like CLEAR.
                        wr_en <= '1';
                        wr_addr <= cur_row & clr_col(5 downto 0);
                        wr_data <= x"20";
                        if clr_col + 1 >= erase_end or clr_col = COLS - 1 then
                            wstate <= IDLE;
                        else
                            clr_col <= clr_col + 1;
                        end if;

                    when IDLE =>
                        if ch_go = '1' then
                            pend_v <= '0';
                            nl := false;
                            -- ---------- escape sequence parsing ----------
                            if estate = E_ESC then
                                if ch_in = x"5B" then          -- '['
                                    estate <= E_CSI; p0 <= 0; p1 <= 0; pn <= 0;
                                elsif ch_in = x"4A" then       -- ESC J = erase
                                    estate <= E_NONE;
                                    clr_addr <= (others => '0');
                                    cur_col <= (others => '0');
                                    wstate <= INIT;            -- blank everything
                                else
                                    estate <= E_NONE;          -- ESC=, etc: ignore
                                end if;
                            elsif estate = E_CSI then
                                if ch_in >= x"30" and ch_in <= x"39" then
                                    if pn = 0 then
                                        p0 <= (p0 * 10 + conv_integer(ch_in(3 downto 0))) mod 256;
                                    else
                                        p1 <= (p1 * 10 + conv_integer(ch_in(3 downto 0))) mod 256;
                                    end if;
                                elsif ch_in = x"3B" then       -- ';'
                                    pn <= 1;
                                else
                                    estate <= E_NONE;          -- final byte
                                    case ch_in is
                                        when x"48" =>          -- 'H' set position (1-based)
                                            scr := 0;
                                            if p0 > 0 then scr := p0 - 1; end if;
                                            if scr > ROWS - 1 then scr := ROWS - 1; end if;
                                            col := 0;
                                            if p1 > 0 then col := p1 - 1; end if;
                                            if col > COLS - 1 then col := COLS - 1; end if;
                                            cur_row <= conv_std_logic_vector(scr_to_phys_f(scr, conv_integer(top_row)), 5);
                                            cur_col <= conv_std_logic_vector(col, 6);
                                        when x"41" =>          -- 'A' up
                                            scr := cur_scr;
                                            if scr > 0 then scr := scr - 1; end if;
                                            cur_row <= conv_std_logic_vector(scr_to_phys_f(scr, conv_integer(top_row)), 5);
                                        when x"42" =>          -- 'B' down
                                            scr := cur_scr;
                                            if scr < ROWS - 1 then scr := scr + 1; end if;
                                            cur_row <= conv_std_logic_vector(scr_to_phys_f(scr, conv_integer(top_row)), 5);
                                        when x"43" =>          -- 'C' right
                                            if cur_col < COLS - 1 then cur_col <= cur_col + 1; end if;
                                        when x"44" =>          -- 'D' left
                                            if cur_col /= 0 then cur_col <= cur_col - 1; end if;
                                        when x"4B" =>          -- 'K' erase to end of line
                                            clr_col <= '0' & cur_col;
                                            erase_end <= conv_std_logic_vector(COLS, 7);
                                            wstate <= ERASE;
                                        when x"58" =>          -- 'X' erase n chars
                                            clr_col <= '0' & cur_col;
                                            if p0 = 0 then
                                                erase_end <= ('0' & cur_col) + 1;
                                            else
                                                erase_end <= ('0' & cur_col) + conv_std_logic_vector(p0, 7);
                                            end if;
                                            wstate <= ERASE;
                                        when others =>
                                            null;              -- @ P L M T r u: ignored
                                    end case;
                                end if;
                            elsif ch_in = x"1B" then           -- ESC
                                estate <= E_ESC;
                            elsif ch_in = x"0D" then           -- CR
                                cur_col <= (others => '0');
                            elsif ch_in = x"0A" then           -- LF
                                nl := true;
                            elsif ch_in = x"08" then           -- BS
                                if cur_col /= 0 then cur_col <= cur_col - 1; end if;
                            elsif ch_in >= x"20" and ch_in <= x"7E" then
                                wr_en   <= '1';
                                wr_addr <= cur_row & cur_col;
                                wr_data <= ch_in;
                                if cur_col = COLS - 1 then
                                    cur_col <= (others => '0');
                                    nl := true;
                                else
                                    cur_col <= cur_col + 1;
                                end if;
                            end if;   -- other control codes ignored

                            if nl then
                                if cur_row = ROWS - 1 then nrow := (others => '0');
                                else nrow := cur_row + 1; end if;
                                cur_row <= nrow;
                                cur_col <= (others => '0');
                                -- wrapping onto the top line means the window
                                -- must scroll and that row must be blanked
                                if nrow = top_row then
                                    if top_row = ROWS - 1 then
                                        top_row <= (others => '0');
                                    else
                                        top_row <= top_row + 1;
                                    end if;
                                    clr_row <= nrow;
                                    clr_col <= (others => '0');
                                    wstate  <= CLEAR;
                                end if;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;

end architecture Behaviour;
