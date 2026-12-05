-- vid_scan -- the framebuffer scanout engine (GPU.md 4, step 2d, first half).
--
-- One raster, two sources: the text console (vid_console's pixels, mode 0) or a
-- framebuffer in the 20K's SDRAM (mode 1), shown on the fixed 1024x768 raster
-- with nearest-neighbour scaling by exact rational steps: a horizontal
-- accumulator adds SRC_W per raster pixel and steps a source pixel when it
-- passes 1024 (320/1024 = 5/16 for DOOM), a vertical one adds SRC_H per raster
-- line against 768 (200/768 = 25/96). No multiplier, no drift. SRC_W = 1024 and
-- SRC_H = 768 is the unscaled full-resolution framebuffer.
--
-- Memory: a source row is read from the SDRAM through sdram20k's line port
-- (one word per clock) into one half of a 2 x 256-word line buffer (BSRAM,
-- written on the CPU clock, read on the pixel clock), while the other half is
-- being shown. The pixel side asks for the next row the moment a row starts
-- (toggle + row number across the clocks); row 0 of the next frame is asked for
-- during vertical blanking, after FB_NEXT has become FB_BASE. A row takes at most
-- ~9 us to fetch against 20.7 us of display, and the line port is served ahead
-- of the CPU, so the CPU's load cannot starve the raster. Four pixels per word,
-- byte 0 in bits 7..0 (the Kronos/Excelsior byte order, LXB index 0) unless
-- BYTE0_HIGH says otherwise -- decision 5 of GPU.md, to be settled by the first
-- pixel poke.
--
-- Registers (word offsets in the block; the top maps it at I/O page 100h-13Fh):
--   00h VMODE     bits 1..0: 0 text console, 1 framebuffer, 2 IGD480 (r/w)
--   01h FB_BASE   word address of the frame being shown               (r/w; also set by the flip)
--   02h FB_NEXT   becomes FB_BASE at the next vblank                  (r/w; write sets "flip pending")
--   03h FB_STRIDE words per source row (256 full, 80 DOOM)            (r/w)
--   04h SRC_W     source width in pixels, a multiple of 4, <= 1024    (r/w)
--   05h SRC_H     source height in rows, <= 768                       (r/w)
--   06h STATUS    bit 0 in vertical blanking, bit 1 flip pending, bit 2 a row was shown
--                 before its fetch finished (sticky, cleared by a VMODE write),
--                 bits 31..16 frame counter                            (r)
--   07h IRQ       bit 0: a one-cycle interrupt pulse at every vblank    (r/w)
--   08h GPU_WIN   bit 0: the CPU may READ the SDRAM above RAM_TOP (writes always
--                 land there; reads return 0 while closed so the boot-time memory
--                 probe still finds RAM_TOP)                           (r/w)
--   09h PLANE_BASE word address of IGD480 plane 0 (plane p at + p * 2000h), default
--                 1F8000h, the original's                              (r/w)
--   0Ah IGD_SHIFT  the IGD480's SHIFT word as its driver writes it: bits 27..19 the
--                 first plane row shown, 18..10 the first column; read: the written
--                 value with bit 0 = in vertical blanking (the driver polls that) (r/w)
--   0Bh IGD_PAUSE  read: bit 0 = in vertical blanking (the driver's `pause` word) (r)
-- "In vertical blanking" for the IGD480 registers is the WHOLE blanking, raster
-- lines 768..805 (38 lines, 786 us), the window the driver has for its palette
-- and SHIFT writes; STATUS bit 0 stays the sync pulse. The driver's own registers
-- live at memory 1F0000h.. in igd_regs, which writes IGD_SHIFT through the second
-- port (igd_we/igd_dat) and reads it and the blanking back (igd_shift_o, vblank).
--
-- Mode 2, the IGD480 (GPU.md 13): four 512x512 bit planes, 16 words a line, the
-- visible 480x360 window at (row, col) of SHIFT with wrap-around, shown doubled
-- and centred: raster lines 24..743, pixels 32..991; black (index 0) around.
-- Per source row the fetcher reads the whole 16-word line of each plane (four
-- 16-word bursts, 64 words a row) into the half's offsets 0/16/32/48 of the
-- line buffer and into four 2x16-word plane RAMs; the pixel side reads the four
-- plane RAMs at word (col+x)/32, picks bit (col+x) MOD 32 of each (LSB first,
-- the CPU's bit order) and emits the 4-bit index twice.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vid_scan is
    generic (
        ADDR_BITS  : integer := 21;
        BYTE0_HIGH : boolean := false);
    port (
        -- the CPU's side
        clk       : in  std_logic;
        reset     : in  std_logic;
        reg_adr   : in  std_logic_vector(5 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                       -- one pulse per access
        reg_we    : in  std_logic;
        irq       : out std_logic;                       -- one clk pulse per frame when enabled
        win_open  : out std_logic;
        -- the IGD480's memory-mapped registers (igd_regs): a second way to write
        -- IGD_SHIFT, its value for read-back, and the vertical blanking flag
        igd_we    : in  std_logic := '0';
        igd_dat   : in  std_logic_vector(31 downto 0) := (others => '0');
        igd_shift_o : out std_logic_vector(31 downto 0);
        vblank    : out std_logic;                       -- in vertical blanking (lines 768..805), clk domain
        -- the SDRAM's line port
        ln_req    : out std_logic;
        ln_adr    : out std_logic_vector(ADDR_BITS-1 downto 0);
        ln_len    : out std_logic_vector(7 downto 0);
        ln_ack    : in  std_logic;
        ln_dat    : in  std_logic_vector(31 downto 0);
        ln_vld    : in  std_logic;
        ln_done   : in  std_logic;
        -- the pixel side
        pclk      : in  std_logic;
        prst      : in  std_logic;
        con_hs    : in  std_logic;                       -- the text console's output
        con_vs    : in  std_logic;
        con_vd    : in  std_logic_vector(7 downto 0);
        hs        : out std_logic;
        vs        : out std_logic;
        vd        : out std_logic_vector(7 downto 0));
end vid_scan;

architecture rtl of vid_scan is
    -- the raster, vga_console's numbers exactly
    constant H_VIS_S : integer := 3;
    constant H_VIS_E : integer := 1027;
    constant H_SYN_S : integer := 1051;
    constant H_SYN_E : integer := 1187;
    constant H_TOT   : integer := 1344;
    constant V_VIS_E : integer := 768;
    constant V_SYN_S : integer := 771;
    constant V_SYN_E : integer := 777;
    constant V_TOT   : integer := 806;
    constant V_PREFETCH : integer := 790;                -- the line that asks for row 0 of the next frame

    -- ---------------------------------------------------------------- registers (clk)
    signal mode_r    : std_logic_vector(1 downto 0) := "00";
    signal fb_base  : unsigned(ADDR_BITS-1 downto 0) := to_unsigned(16#1C0000#, ADDR_BITS);
    signal fb_next  : unsigned(ADDR_BITS-1 downto 0) := to_unsigned(16#1C0000#, ADDR_BITS);
    signal stride   : unsigned(15 downto 0) := to_unsigned(256, 16);
    signal src_w    : unsigned(10 downto 0) := to_unsigned(1024, 11);
    signal src_h    : unsigned(9 downto 0)  := to_unsigned(768, 10);
    signal irq_en, win_en, flip_pend : std_logic := '0';
    signal plane_base : unsigned(ADDR_BITS-1 downto 0) := to_unsigned(16#1F8000#, ADDR_BITS);
    signal igd_shift  : std_logic_vector(31 downto 0) := (others => '0');
    signal frames   : unsigned(15 downto 0) := (others => '0');
    signal underrun_c : std_logic := '0';
    -- ---------------------------------------------------------------- fetcher (clk)
    type fstate_t is (F_IDLE, F_REQ, F_RUN);
    signal fstate   : fstate_t := F_IDLE;
    signal req_s    : std_logic_vector(2 downto 0) := (others => '0');   -- the pixel side's request toggle, synced
    signal done_tog : std_logic := '0';
    signal row_adr  : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal last_row : unsigned(9 downto 0) := (others => '1');
    signal f_row    : unsigned(9 downto 0) := (others => '0');
    signal f_half   : std_logic := '0';
    signal f_off    : unsigned(8 downto 0) := (others => '0');          -- words done so far in this row
    signal f_total  : unsigned(8 downto 0) := (others => '0');          -- words in a row
    signal f_mode   : std_logic_vector(1 downto 0) := "00";             -- the mode the row is fetched for
    signal f_add    : unsigned(ADDR_BITS-1 downto 0);                    -- the burst's offset from row_adr
    signal f_chunk  : unsigned(7 downto 0) := (others => '0');          -- words - 1 of the current run
    signal wr_cnt   : unsigned(8 downto 0) := (others => '0');          -- write pointer within the half
    signal lb_we    : std_logic := '0';
    signal lb_waddr : unsigned(8 downto 0) := (others => '0');
    signal lb_wdata : std_logic_vector(31 downto 0) := (others => '0');   -- registered WITH lb_we: ln_dat moves on every clock
    -- the IGD480's plane RAMs: 2 halves x 16 words each, written beside the line buffer
    type pl_q_t is array (0 to 3) of std_logic_vector(31 downto 0);
    signal pl_we    : std_logic_vector(3 downto 0) := (others => '0');
    signal pl_waddr : unsigned(4 downto 0) := (others => '0');
    signal pl_raddr : unsigned(4 downto 0) := (others => '0');
    signal pl_q     : pl_q_t;
    signal vs_s     : std_logic_vector(2 downto 0) := (others => '0');  -- the pixel side's frame toggle, synced
    signal und_s    : std_logic_vector(2 downto 0) := (others => '0');
    -- ---------------------------------------------------------------- pixel side (pclk)
    signal fx       : integer range 0 to H_TOT - 1 := 0;
    signal vy       : integer range 0 to V_TOT - 1 := 0;
    signal px       : integer range 0 to 1023 := 0;
    signal acc_h    : unsigned(11 downto 0) := (others => '0');
    signal acc_v    : unsigned(10 downto 0) := (others => '0');
    signal src_x    : unsigned(9 downto 0) := (others => '0');
    signal src_row  : unsigned(9 downto 0) := (others => '0');
    signal show_half : std_logic := '0';
    signal req_tog  : std_logic := '0';
    signal req_row  : unsigned(9 downto 0) := (others => '0');
    signal req_half : std_logic := '0';
    signal req_pend : std_logic := '0';                               -- a request is out
    signal done_s   : std_logic_vector(2 downto 0) := (others => '0');
    signal frame_tog, und_tog : std_logic := '0';
    signal mode_p   : std_logic_vector(1 downto 0) := "00";          -- the mode this frame runs in
    signal srcw_p   : unsigned(10 downto 0) := to_unsigned(1024, 11);
    signal srch_p   : unsigned(9 downto 0)  := to_unsigned(768, 10);
    signal vmode_x  : std_logic_vector(1 downto 0);                  -- crossing copies (quasi-static)
    signal srcw_x   : unsigned(10 downto 0);
    signal srch_x   : unsigned(9 downto 0);
    signal lb_raddr : unsigned(8 downto 0) := (others => '0');
    signal lb_q     : std_logic_vector(31 downto 0);
    signal bsel_1, bsel_2 : unsigned(1 downto 0) := (others => '0');
    -- mode 2
    signal col_x    : unsigned(8 downto 0);                           -- SHIFT's column, crossing (quasi-static)
    signal col_p    : unsigned(8 downto 0) := (others => '0');        -- ... sampled once per frame
    signal pos      : unsigned(8 downto 0) := (others => '0');        -- the plane bit shown: col + source x
    signal ix       : integer range 0 to 1024 := 0;                   -- the raster pixel within the visible line (1024 after the last)
    signal igd_on   : std_logic := '0';                               -- inside the 960x720 window
    signal bit_1, bit_2 : unsigned(4 downto 0) := (others => '0');    -- the bit within the plane word
    signal igd_on_2 : std_logic := '0';
    signal vis_1, vis_2, hs_1, vs_1, hs_2, vs_2, hs_3, vs_3 : std_logic := '0';   -- three stages: address, RAM, byte mux
    signal fb_vd    : std_logic_vector(7 downto 0) := (others => '0');
    signal vs_sync  : std_logic_vector(1 downto 0) := (others => '1');   -- the output vsync, in the clk domain
    signal vbl_p    : std_logic := '0';                                   -- in vertical blanking, pclk domain
    signal vbl_sync : std_logic_vector(1 downto 0) := (others => '0');   -- ... in the clk domain
begin
    -- ================================================================ registers
    process (clk)
    begin
        if rising_edge(clk) then
            irq <= '0'; lb_we <= '0';
            req_s <= req_s(1 downto 0) & req_tog;
            vs_sync <= vs_sync(0) & vs_3;
            vbl_sync <= vbl_sync(0) & vbl_p;
            vs_s  <= vs_s(1 downto 0) & frame_tog;
            und_s <= und_s(1 downto 0) & und_tog;
            if reset = '1' then
                mode_r <= "00"; irq_en <= '0'; win_en <= '0'; flip_pend <= '0';
                frames <= (others => '0'); underrun_c <= '0';
                fb_base <= to_unsigned(16#1C0000#, ADDR_BITS); fb_next <= to_unsigned(16#1C0000#, ADDR_BITS);
                stride <= to_unsigned(256, 16); src_w <= to_unsigned(1024, 11); src_h <= to_unsigned(768, 10);
                fstate <= F_IDLE; done_tog <= '0'; last_row <= (others => '1');
            else
                -- a frame went by (the pixel side's vsync start)
                if vs_s(2) /= vs_s(1) then
                    frames <= frames + 1;
                    irq <= irq_en;
                    if flip_pend = '1' then fb_base <= fb_next; flip_pend <= '0'; end if;
                end if;
                if und_s(2) /= und_s(1) then underrun_c <= '1'; end if;
                if reg_stb = '1' and reg_we = '1' then
                    case to_integer(unsigned(reg_adr)) is
                        when 0 => mode_r <= reg_dat_i(1 downto 0); underrun_c <= '0';
                        when 1 => fb_base <= unsigned(reg_dat_i(ADDR_BITS-1 downto 0));
                        when 2 => fb_next <= unsigned(reg_dat_i(ADDR_BITS-1 downto 0)); flip_pend <= '1';
                        when 3 => stride <= unsigned(reg_dat_i(15 downto 0));
                        when 4 => src_w <= unsigned(reg_dat_i(10 downto 0));
                        when 5 => src_h <= unsigned(reg_dat_i(9 downto 0));
                        when 7 => irq_en <= reg_dat_i(0);
                        when 8 => win_en <= reg_dat_i(0);
                        when 9 => plane_base <= unsigned(reg_dat_i(ADDR_BITS-1 downto 0));
                        when 10 => igd_shift <= reg_dat_i;
                        when others => null;
                    end case;
                end if;
                if igd_we = '1' then igd_shift <= igd_dat; end if;   -- the driver's SHIFT, through igd_regs
                -- ---------------------------------------------- the fetcher
                case fstate is
                    when F_IDLE =>
                        if req_s(2) /= req_s(1) then
                            f_row <= req_row; f_half <= req_half;
                            if req_row = 0 then f_mode <= mode_r; end if;    -- a frame runs in one mode
                            if mode_r = "10" or (req_row /= 0 and f_mode = "10") then
                                -- IGD480: plane row (SHIFT row + 1 + source row) MOD 512, 16 words a line;
                                -- the original showed rows SHIFT+1..SHIFT+360 (BMG's row = H-1-y, VG
                                -- writes SHIFT 511 for its 360-row bitmap, the driver 151 for 512 rows)
                                row_adr <= plane_base
                                           + resize((unsigned(igd_shift(27 downto 19)) + resize(req_row, 9) + 1) & "0000", ADDR_BITS);
                                f_total <= to_unsigned(64, 9);     -- four planes x 16 words
                            else
                                if req_row = 0 then
                                    row_adr <= fb_base;
                                elsif req_row = last_row + 1 then
                                    row_adr <= row_adr + resize(stride, ADDR_BITS);
                                else
                                    row_adr <= fb_base;        -- cannot happen; show row 0 rather than garbage
                                end if;
                                f_total <= src_w(10 downto 2);     -- words per row
                            end if;
                            last_row <= req_row;
                            f_off <= (others => '0'); wr_cnt <= (others => '0');
                            fstate <= F_REQ;
                        end if;
                    when F_REQ =>
                        if f_off >= f_total then
                            done_tog <= not done_tog; fstate <= F_IDLE;
                        else
                            if f_mode = "10" then f_chunk <= to_unsigned(15, 8);          -- one plane's line
                            elsif f_total - f_off > 128 then f_chunk <= to_unsigned(127, 8);
                            else f_chunk <= resize(f_total - f_off - 1, 8); end if;
                            ln_req <= '1'; fstate <= F_RUN;
                        end if;
                    when F_RUN =>
                        if ln_ack = '1' then ln_req <= '0'; end if;
                        if ln_vld = '1' then
                            lb_we <= '1'; lb_waddr <= f_half & wr_cnt(7 downto 0); lb_wdata <= ln_dat; wr_cnt <= wr_cnt + 1;
                        end if;
                        if ln_done = '1' then
                            f_off <= f_off + resize(f_chunk, 9) + 1;
                            fstate <= F_REQ;
                        end if;
                end case;
            end if;
        end if;
    end process;
    -- the burst's address: the next words of the row, or the next plane's line (plane p at + p * 2000h)
    f_add  <= resize(f_off(5 downto 4) & "0000000000000", ADDR_BITS) when f_mode = "10" else resize(f_off, ADDR_BITS);
    ln_adr <= std_logic_vector(row_adr + f_add);
    -- the plane RAMs take the words beside the line buffer: plane p = words 16p..16p+15 of the row
    pl_waddr <= f_half & lb_waddr(3 downto 0);
    pl_we(0) <= lb_we when lb_waddr(5 downto 4) = "00" else '0';
    pl_we(1) <= lb_we when lb_waddr(5 downto 4) = "01" else '0';
    pl_we(2) <= lb_we when lb_waddr(5 downto 4) = "10" else '0';
    pl_we(3) <= lb_we when lb_waddr(5 downto 4) = "11" else '0';
    ln_len <= std_logic_vector(f_chunk);
    win_open <= win_en;

    reg_dat_o <= x"0000000" & "00" & mode_r                      when reg_adr = "000000" else
                 std_logic_vector(resize(fb_base, 32))           when reg_adr = "000001" else
                 std_logic_vector(resize(fb_next, 32))           when reg_adr = "000010" else
                 std_logic_vector(resize(stride, 32))            when reg_adr = "000011" else
                 std_logic_vector(resize(src_w, 32))             when reg_adr = "000100" else
                 std_logic_vector(resize(src_h, 32))             when reg_adr = "000101" else
                 std_logic_vector(frames) & x"000" & '0' & underrun_c & flip_pend & (not vs_sync(1))
                                                                 when reg_adr = "000110" else
                 x"0000000" & "000" & irq_en                     when reg_adr = "000111" else
                 x"0000000" & "000" & win_en                     when reg_adr = "001000" else
                 std_logic_vector(resize(plane_base, 32))        when reg_adr = "001001" else
                 igd_shift(31 downto 1) & vbl_sync(1)            when reg_adr = "001010" else
                 x"0000000" & "000" & vbl_sync(1)                when reg_adr = "001011" else
                 (others => '0');
    igd_shift_o <= igd_shift;
    vblank      <= vbl_sync(1);

    -- ================================================================ the line buffer
    lb : entity work.kbus_dpram
        generic map (AW => 9, RD_LAT => 1)
        port map (wclk => clk, we => lb_we, waddr => lb_waddr, wdata => lb_wdata,
                  rclk => pclk, raddr => lb_raddr, rdata => lb_q);

    planes : for p in 0 to 3 generate
        pr : entity work.kbus_dpram
            generic map (AW => 5, RD_LAT => 1)
            port map (wclk => clk, we => pl_we(p), waddr => pl_waddr, wdata => lb_wdata,
                      rclk => pclk, raddr => pl_raddr, rdata => pl_q(p));
    end generate;

    -- ================================================================ the pixel side
    vmode_x <= mode_r; srcw_x <= src_w; srch_x <= src_h;      -- quasi-static, sampled once per frame
    col_x   <= unsigned(igd_shift(18 downto 10));
    process (pclk)
        variable new_row : boolean;
        variable acc_vn  : unsigned(10 downto 0);
    begin
        if rising_edge(pclk) then
            done_s <= done_s(1 downto 0) & done_tog;
            if prst = '1' then
                fx <= 0; vy <= 0; req_tog <= '0'; req_pend <= '0'; frame_tog <= '0'; und_tog <= '0';
                mode_p <= "00"; src_row <= (others => '0'); show_half <= '0';
            else
                -- the raster
                if fx = H_TOT - 1 then
                    fx <= 0;
                    if vy = V_TOT - 1 then vy <= 0; else vy <= vy + 1; end if;
                else
                    fx <= fx + 1;
                end if;
                if req_pend = '1' and done_s(2) /= done_s(1) then req_pend <= '0'; end if;

                -- line starts: the vertical scaler and the row requests
                if fx = 0 then
                    if vy = V_SYN_S then
                        frame_tog <= not frame_tog;
                    end if;
                    if vy = V_PREFETCH then
                        -- next frame: its parameters, and row 0 into half 0
                        mode_p <= vmode_x; srcw_p <= srcw_x; srch_p <= srch_x; col_p <= col_x;
                        acc_v <= (others => '0'); src_row <= (others => '0'); show_half <= '0';
                        if vmode_x = "01" or vmode_x = "10" then
                            req_row <= (others => '0'); req_half <= '0';
                            req_tog <= not req_tog; req_pend <= '1';
                        end if;
                    elsif vy >= 24 and vy < 744 and mode_p = "10" then
                        -- the IGD480: a source row every two lines, 360 rows from line 24
                        if (vy - 24) mod 2 = 0 then
                            if vy /= 24 then src_row <= src_row + 1; show_half <= not show_half; end if;
                            if req_pend = '1' and done_s(2) = done_s(1) then und_tog <= not und_tog; end if;
                            if vy = 24 then
                                req_row <= to_unsigned(1, 10); req_half <= '1';
                                req_tog <= not req_tog; req_pend <= '1';
                            elsif src_row + 2 < 360 then
                                req_row <= src_row + 2; req_half <= show_half;   -- show_half = the OLD half
                                req_tog <= not req_tog; req_pend <= '1';
                            end if;
                        end if;
                    elsif vy < V_VIS_E and mode_p = "01" then
                        if vy = 0 then
                            new_row := true;
                        else
                            acc_vn := acc_v + resize(srch_p, 11);
                            if acc_vn >= 768 then
                                acc_v <= acc_vn - 768; new_row := true;
                            else
                                acc_v <= acc_vn; new_row := false;
                            end if;
                        end if;
                        if vy /= 0 and new_row then
                            src_row <= src_row + 1; show_half <= not show_half;
                        end if;
                        if new_row then
                            -- the row that starts now must be in; ask for the one after it
                            if req_pend = '1' and done_s(2) = done_s(1) then und_tog <= not und_tog; end if;
                            if vy = 0 then
                                if srch_p > 1 then
                                    req_row <= to_unsigned(1, 10); req_half <= '1';
                                    req_tog <= not req_tog; req_pend <= '1';
                                end if;
                            elsif src_row + 2 < srch_p + 1 then     -- src_row+1 is the new row; ask for +2
                                req_row <= src_row + 2; req_half <= show_half;   -- show_half = the OLD half (toggled above)
                                req_tog <= not req_tog; req_pend <= '1';
                            end if;
                        end if;
                    end if;
                end if;

                -- the horizontal scaler and the line-buffer read
                if fx = H_VIS_S - 1 then
                    acc_h <= (others => '0'); src_x <= (others => '0'); px <= 0;
                    vis_1 <= '0'; igd_on <= '0'; ix <= 0; pos <= col_p;
                elsif fx >= H_VIS_S and fx < H_VIS_E then
                    if acc_h + resize(srcw_p, 12) >= 1024 then
                        acc_h <= acc_h + resize(srcw_p, 12) - 1024;
                        src_x <= src_x + 1;
                    else
                        acc_h <= acc_h + resize(srcw_p, 12);
                    end if;
                    if vy < V_VIS_E then vis_1 <= '1'; else vis_1 <= '0'; end if;
                    -- the IGD480's window: pixels 32..991 doubled, lines 24..743
                    if ix >= 32 and ix < 992 and vy >= 24 and vy < 744 then igd_on <= '1'; else igd_on <= '0'; end if;
                    if ix >= 33 and (ix - 33) mod 2 = 0 then pos <= pos + 1; end if;    -- after a pixel pair
                    ix <= ix + 1;
                else
                    vis_1 <= '0'; igd_on <= '0';
                end if;
                -- stage 1: the address of the word holding src_x goes to the RAM
                lb_raddr <= show_half & src_x(9 downto 2);
                bsel_1 <= src_x(1 downto 0);
                pl_raddr <= show_half & pos(8 downto 5);
                bit_1 <= pos(4 downto 0);
                if fx >= H_SYN_S and fx < H_SYN_E then hs_1 <= '0'; else hs_1 <= '1'; end if;
                if vy >= V_SYN_S and vy < V_SYN_E then vs_1 <= '0'; else vs_1 <= '1'; end if;
                if vy >= V_VIS_E then vbl_p <= '1'; else vbl_p <= '0'; end if;   -- the whole blanking
                -- stage 2: the word is out; pick the byte
                bsel_2 <= bsel_1; vis_2 <= vis_1; hs_2 <= hs_1; vs_2 <= vs_1; bit_2 <= bit_1; igd_on_2 <= igd_on;
                hs_3 <= hs_2; vs_3 <= vs_2;                      -- level with fb_vd below
                if mode_p = "10" then
                    if vis_2 = '1' and igd_on_2 = '1' then
                        fb_vd <= "0000" & pl_q(3)(to_integer(bit_2)) & pl_q(2)(to_integer(bit_2))
                                        & pl_q(1)(to_integer(bit_2)) & pl_q(0)(to_integer(bit_2));
                    else
                        fb_vd <= (others => '0');
                    end if;
                elsif vis_2 = '1' then
                    case bsel_2 is
                        when "00" => if BYTE0_HIGH then fb_vd <= lb_q(31 downto 24); else fb_vd <= lb_q(7 downto 0); end if;
                        when "01" => if BYTE0_HIGH then fb_vd <= lb_q(23 downto 16); else fb_vd <= lb_q(15 downto 8); end if;
                        when "10" => if BYTE0_HIGH then fb_vd <= lb_q(15 downto 8); else fb_vd <= lb_q(23 downto 16); end if;
                        when others => if BYTE0_HIGH then fb_vd <= lb_q(7 downto 0); else fb_vd <= lb_q(31 downto 24); end if;
                    end case;
                else
                    fb_vd <= (others => '0');
                end if;
            end if;
        end if;
    end process;

    -- the source choice (mode_p changes only in vertical blanking)
    hs <= con_hs when mode_p = "00" else hs_3;
    vs <= con_vs when mode_p = "00" else vs_3;
    vd <= con_vd when mode_p = "00" else fb_vd;
end rtl;
