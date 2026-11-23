-- gpu_blt -- the blitter (GPU.md 6: registers 10h-18h of the GPU block; step 2d,
-- second half). Fills and copies rectangles of 8-bit pixels in the SDRAM without
-- the CPU, and draws the console font's glyphs (the text drawer, TXT_CHAR). A row at a time: the source row is read through sdram20k's line port
-- into a 512-word row buffer (BSRAM), then the destination row is written
-- through the write port, each word assembled from the two buffer words its four
-- pixels straddle (any byte shift between source and destination) and each byte
-- enabled only inside the rectangle -- and, for the transparent copy, only where
-- the source pixel is not COLOUR. The SDRAM's DQM lanes do the masking, so there
-- is no read-modify-write. Rows go top-down, or bottom-up when the destination
-- lies above the source in memory, so an overlapping copy is a scroll in either
-- direction; within a row the whole source span is buffered before the first
-- write, so an in-row overlap is safe too (memmove semantics).
--
-- Addresses, strides, width and height are in PIXELS (bytes): a pixel address is
-- 4 x the word address + the byte, byte 0 = the leftmost pixel (GPU.md decision
-- 5). The destination must lie in the GPU's memory [LO, HI) (words); the source
-- may be anywhere in the SDRAM (a C program's buffer in the OS's RAM included).
--
-- Registers (word offsets inside the GPU block; the top maps 10h-17h here):
--   10h BLT_DST     destination pixel address                        (r/w)
--   11h BLT_SRC     source pixel address (copies)                    (r/w)
--   12h BLT_W       width in pixels, 1..2040                         (r/w)
--   13h BLT_H       height in rows, 1..4095                          (r/w)
--   14h BLT_DSTRIDE destination row pitch in pixels                  (r/w)
--   15h BLT_SSTRIDE source row pitch in pixels                       (r/w)
--   16h BLT_COLOUR  bits 7..0: the fill colour / the transparent index (r/w)
--   17h BLT_OP      write: bits 1..0 the operation (0 fill, 1 copy, 2 copy with
--                   COLOUR transparent), bit 31 = go (ignored while busy); the
--                   other registers are latched at go and may be rewritten at once.
--                   read: bit 31 busy, bit 30 the last operation was rejected (W or
--                   H out of range, a row outside the memory -- the rows before it
--                   were done), bits 29..16 the clocks the last operation took /
--                   1024, bits 15..0 operations completed
--   18h TXT_CHAR    write: draw one glyph of the console's 8x14 font (font_rom) at
--                   BLT_DST with BLT_DSTRIDE, then advance BLT_DST by 8 pixels, so
--                   a string is one write per character: bits 7..0 the character
--                   (20h..FFh, the console's set), 15..8 the foreground index,
--                   23..16 the background index, bit 24 = transparent background
--                   (only the set pixels are written). Busy / rejected / count
--                   as BLT_OP's; read: the last word written. ~250 clocks a glyph.
--
-- Time: one clock per word read and one per word written, plus ~10-20 clocks per
-- burst of up to 128 words and per row: a 320x200 copy ~1.2 ms, a 1024x768 fill
-- ~7 ms, before the scanout's share of the SDRAM. The scanout's row fetches are
-- served first at every burst boundary (gpu_arb), so the raster cannot starve.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gpu_blt is
    generic (
        ADDR_BITS : integer := 21;                         -- SDRAM word address bits
        RD_LAT    : natural range 1 to 2 := 1;             -- the row buffer's read latency
        LO        : natural := 16#1B0000#;                 -- destination words in [LO, HI)
        HI        : natural := 16#1F4000#);
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        -- registers
        reg_adr   : in  std_logic_vector(3 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                         -- one pulse per access
        reg_we    : in  std_logic;
        -- the SDRAM's line port (reads), through the arbiter
        ln_req    : out std_logic;
        ln_adr    : out std_logic_vector(ADDR_BITS-1 downto 0);
        ln_len    : out std_logic_vector(7 downto 0);
        ln_ack    : in  std_logic;
        ln_dat    : in  std_logic_vector(31 downto 0);
        ln_vld    : in  std_logic;
        ln_done   : in  std_logic;
        -- the SDRAM's write port, through the arbiter
        wr_req    : out std_logic;
        wr_adr    : out std_logic_vector(ADDR_BITS-1 downto 0);
        wr_len    : out std_logic_vector(7 downto 0);
        wr_dat    : out std_logic_vector(31 downto 0);
        wr_msk    : out std_logic_vector(3 downto 0);      -- byte enables
        wr_vld    : out std_logic;
        wr_ack    : in  std_logic;
        wr_rdy    : in  std_logic;
        wr_done   : in  std_logic;
        busy      : out std_logic);
end gpu_blt;

architecture rtl of gpu_blt is
    constant LO_PX : unsigned(24 downto 0) := to_unsigned(LO * 4, 25);
    constant HI_PX : unsigned(24 downto 0) := to_unsigned(HI * 4, 25);
    constant MEM_PX : unsigned(24 downto 0) := to_unsigned(2 ** (ADDR_BITS + 2), 25);
    type st_t is (B_IDLE, B_SETUP, B_ROW, B_GLYPH, B_RDREQ, B_RDRUN, B_WPREP, B_WREQ, B_WRUN, B_ROWEND, B_END);
    signal st : st_t := B_IDLE;
    -- the registers, and the copies latched at go
    signal r_dst, r_src, r_dstride, r_sstride : unsigned(23 downto 0) := (others => '0');
    signal r_w, r_h : unsigned(11 downto 0) := (others => '0');
    signal r_col : std_logic_vector(7 downto 0) := (others => '0');
    signal c_w : unsigned(11 downto 0) := (others => '0');
    signal c_dstride, c_sstride : unsigned(23 downto 0) := (others => '0');
    signal c_col : std_logic_vector(7 downto 0) := (others => '0');
    signal busy_r, err_r : std_logic := '0';
    signal ops : unsigned(15 downto 0) := (others => '0');
    signal cyc : unsigned(23 downto 0) := (others => '0');
    -- the rectangle in progress
    signal row_dst, row_src : unsigned(23 downto 0) := (others => '0');
    signal rows_left, cnt : unsigned(11 downto 0) := (others => '0');
    signal down, is_fill, is_tr : std_logic := '0';
    -- the glyph operation (TXT_CHAR): the character, its colours, the font row
    signal is_glyph, tbg : std_logic := '0';
    signal gch, fg, bg, frow, font_q : std_logic_vector(7 downto 0) := (others => '0');
    signal grow : unsigned(3 downto 0) := (others => '0');
    signal font_addr : std_logic_vector(11 downto 0);
    signal gbit : std_logic_vector(3 downto 0);
    signal r_txt : std_logic_vector(31 downto 0) := (others => '0');
    -- the row in progress
    signal n_src : unsigned(9 downto 0) := (others => '0');            -- source words (<= 511)
    signal p0 : unsigned(1 downto 0) := "00";                          -- the first pixel's byte in the first word
    signal pend_b : unsigned(11 downto 0) := (others => '0');          -- the last pixel's byte position
    signal sh : unsigned(1 downto 0) := "00";                          -- source byte shift
    -- the read phase
    signal rd_cur : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal rd_left : unsigned(9 downto 0) := (others => '0');
    signal burst : unsigned(7 downto 0) := (others => '0');            -- words - 1
    signal ln_req_r : std_logic := '0';
    signal rb_we : std_logic := '0';
    signal rb_waddr, rb_wcnt : unsigned(8 downto 0) := (others => '0');
    signal rb_wdata : std_logic_vector(31 downto 0) := (others => '0');
    -- the write phase
    signal wr_cur : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal words_left, k : unsigned(9 downto 0) := (others => '0');    -- destination words left; index in the row
    signal run_len : unsigned(7 downto 0) := (others => '0');
    signal wr_req_r : std_logic := '0';
    -- the prefetch FIFO out of the row buffer (as gpu_dma's)
    signal rb_raddr : unsigned(8 downto 0) := (others => '0');
    signal rb_q : std_logic_vector(31 downto 0);
    signal fetch_left : unsigned(9 downto 0) := (others => '0');
    signal pend : std_logic_vector(2 downto 0) := (others => '0');
    type fifo_t is array (0 to 3) of std_logic_vector(31 downto 0);
    signal fifo : fifo_t := (others => (others => '0'));
    signal f_wp, f_rp : unsigned(1 downto 0) := "00";
    signal f_cnt, reserved : unsigned(2 downto 0) := "000";
    signal issue, push, pop, f_vld, take, prime, vld_i, wphase : std_logic;
    signal primed : std_logic := '0';
    signal prev : std_logic_vector(31 downto 0) := (others => '0');
    signal head, outw : std_logic_vector(31 downto 0);
    signal msk : std_logic_vector(3 downto 0);

    function b2s(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
begin
    rb : entity work.kbus_dpram
        generic map (AW => 9, RD_LAT => RD_LAT)
        port map (wclk => clk, we => rb_we, waddr => rb_waddr, wdata => rb_wdata,
                  rclk => clk, raddr => rb_raddr, rdata => rb_q);
    font : entity work.font_rom
        port map (clk => clk, addr => font_addr, data => font_q);
    font_addr <= std_logic_vector(unsigned(gch) - 32) & std_logic_vector(grow);

    ln_req <= ln_req_r;
    ln_adr <= std_logic_vector(rd_cur);
    ln_len <= std_logic_vector(burst);
    wr_req <= wr_req_r;
    wr_adr <= std_logic_vector(wr_cur);
    wr_len <= std_logic_vector(run_len);
    wr_dat <= outw;
    wr_msk <= msk;
    busy   <= busy_r;

    -- the FIFO: filled from the row buffer during the write phase of a copy
    head   <= fifo(to_integer(f_rp));
    f_vld  <= b2s(f_cnt /= 0);
    wphase <= b2s(st = B_WPREP or st = B_WREQ or st = B_WRUN) and not is_fill and not is_glyph;
    issue  <= wphase and b2s(st /= B_WPREP) and b2s(fetch_left /= 0) and b2s(reserved /= 4);
    push   <= pend(RD_LAT-1);
    prime  <= wphase and (not primed) and f_vld;              -- the word before the first (sh /= 0)
    vld_i  <= b2s(st = B_WRUN) and (is_fill or is_glyph or (primed and f_vld));
    wr_vld <= vld_i;
    take   <= vld_i and wr_rdy;
    pop    <= prime or (take and not is_fill and not is_glyph);

    -- the glyph's pixel for byte b: pixel 4k + b - p0 of the eight, MSB first
    process (k, p0, frow)
        variable gi : unsigned(11 downto 0);
    begin
        for b in 0 to 3 loop
            gi := (k & to_unsigned(b, 2)) - resize(p0, 12);
            if gi < 8 and frow(7 - to_integer(gi(2 downto 0))) = '1' then gbit(b) <= '1'; else gbit(b) <= '0'; end if;
        end loop;
    end process;

    -- the destination word: bytes sh..3 of prev, then bytes 0..sh-1 of head
    -- (sh = 0: head alone); a fill is the colour four times; a glyph fg or bg
    process (prev, head, sh, is_fill, is_glyph, c_col, gbit, fg, bg)
        variable i : integer range 0 to 7;
    begin
        for b in 0 to 3 loop
            i := b + to_integer(sh);
            if is_glyph = '1' then
                if gbit(b) = '1' then outw(8*b+7 downto 8*b) <= fg; else outw(8*b+7 downto 8*b) <= bg; end if;
            elsif is_fill = '1' then
                outw(8*b+7 downto 8*b) <= c_col;
            elsif sh = 0 then
                outw(8*b+7 downto 8*b) <= head(8*b+7 downto 8*b);
            elsif i < 4 then
                outw(8*b+7 downto 8*b) <= prev(8*i+7 downto 8*i);
            else
                outw(8*b+7 downto 8*b) <= head(8*(i-4)+7 downto 8*(i-4));
            end if;
        end loop;
    end process;

    -- the byte enables: inside the rectangle, not the transparent colour, and
    -- for a glyph with a transparent background only the set pixels
    process (k, p0, pend_b, outw, is_tr, c_col, is_glyph, tbg, gbit)
        variable pos : unsigned(11 downto 0);
    begin
        for b in 0 to 3 loop
            pos := k & to_unsigned(b, 2);
            if pos >= resize(p0, 12) and pos <= pend_b
               and not (is_tr = '1' and outw(8*b+7 downto 8*b) = c_col)
               and not (is_glyph = '1' and tbg = '1' and gbit(b) = '0') then
                msk(b) <= '1';
            else
                msk(b) <= '0';
            end if;
        end loop;
    end process;

    process (clk)
        variable dend, send : unsigned(24 downto 0);
        variable ok : boolean;
        variable nd : unsigned(9 downto 0);
    begin
        if rising_edge(clk) then
            rb_we <= '0';
            if reset = '1' then
                st <= B_IDLE; busy_r <= '0'; err_r <= '0'; ops <= (others => '0');
                ln_req_r <= '0'; wr_req_r <= '0';
                pend <= (others => '0'); f_wp <= "00"; f_rp <= "00"; f_cnt <= "000"; reserved <= "000";
                fetch_left <= (others => '0'); primed <= '0';
            else
                -- ---------------------------------------------- the registers
                if reg_stb = '1' and reg_we = '1' then
                    case reg_adr is
                        when "0000" => r_dst <= unsigned(reg_dat_i(23 downto 0));
                        when "0001" => r_src <= unsigned(reg_dat_i(23 downto 0));
                        when "0010" => r_w <= unsigned(reg_dat_i(11 downto 0));
                        when "0011" => r_h <= unsigned(reg_dat_i(11 downto 0));
                        when "0100" => r_dstride <= unsigned(reg_dat_i(23 downto 0));
                        when "0101" => r_sstride <= unsigned(reg_dat_i(23 downto 0));
                        when "0110" => r_col <= reg_dat_i(7 downto 0);
                        when "1000" => r_txt <= reg_dat_i;
                        when others => null;                -- OP and TXT_CHAR start below
                    end case;
                end if;
                if busy_r = '1' then cyc <= cyc + 1; end if;
                -- ---------------------------------------------- the FIFO
                pend <= pend(1 downto 0) & issue;
                if issue = '1' then
                    rb_raddr <= rb_raddr + 1; fetch_left <= fetch_left - 1;
                end if;
                if push = '1' then
                    fifo(to_integer(f_wp)) <= rb_q; f_wp <= f_wp + 1;
                end if;
                if pop = '1' then
                    f_rp <= f_rp + 1; prev <= head;
                end if;
                if prime = '1' then primed <= '1'; end if;
                if push = '1' and pop = '0' then f_cnt <= f_cnt + 1;
                elsif push = '0' and pop = '1' then f_cnt <= f_cnt - 1; end if;
                if issue = '1' and pop = '0' then reserved <= reserved + 1;
                elsif issue = '0' and pop = '1' then reserved <= reserved - 1; end if;
                if take = '1' then
                    wr_cur <= wr_cur + 1; k <= k + 1; words_left <= words_left - 1;
                end if;
                -- ---------------------------------------------- the operation
                case st is
                    when B_IDLE =>
                        if reg_stb = '1' and reg_we = '1' and reg_adr = "0111" and reg_dat_i(31) = '1' then
                            if r_w = 0 or r_w > 2040 or r_h = 0 then
                                err_r <= '1';
                            else
                                err_r <= '0'; busy_r <= '1'; cyc <= (others => '0'); is_glyph <= '0';
                                is_fill <= b2s(reg_dat_i(1 downto 0) = "00");
                                is_tr   <= b2s(reg_dat_i(1 downto 0) = "10");
                                c_w <= r_w; c_dstride <= r_dstride; c_sstride <= r_sstride; c_col <= r_col;
                                row_dst <= r_dst; row_src <= r_src; rows_left <= r_h; cnt <= r_h - 1;
                                if reg_dat_i(1 downto 0) /= "00" and r_dst > r_src then
                                    down <= '1'; st <= B_SETUP;        -- walk to the last row first
                                else
                                    down <= '0'; st <= B_ROW;
                                end if;
                            end if;
                        elsif reg_stb = '1' and reg_we = '1' and reg_adr = "1000" then
                            -- a glyph: 8 x 14 at BLT_DST with BLT_DSTRIDE, top-down
                            err_r <= '0'; busy_r <= '1'; cyc <= (others => '0');
                            is_fill <= '0'; is_tr <= '0'; is_glyph <= '1'; down <= '0';
                            gch <= reg_dat_i(7 downto 0); fg <= reg_dat_i(15 downto 8); bg <= reg_dat_i(23 downto 16);
                            tbg <= reg_dat_i(24); grow <= (others => '0');
                            c_w <= to_unsigned(8, 12); c_dstride <= r_dstride; c_sstride <= r_sstride; c_col <= r_col;
                            row_dst <= r_dst; row_src <= r_src; rows_left <= to_unsigned(14, 12);
                            st <= B_ROW;
                        end if;
                    when B_SETUP =>
                        if cnt = 0 then
                            st <= B_ROW;
                        else
                            row_dst <= row_dst + c_dstride; row_src <= row_src + c_sstride; cnt <= cnt - 1;
                        end if;
                    when B_ROW =>
                        -- the row's spans, and the range check
                        dend := ('0' & row_dst) + resize(c_w, 25) - 1;
                        send := ('0' & row_src) + resize(c_w, 25) - 1;
                        ok := ('0' & row_dst) >= LO_PX and dend < HI_PX and (is_fill = '1' or is_glyph = '1' or send < MEM_PX);
                        if not ok then
                            err_r <= '1'; st <= B_END;
                        else
                            nd := resize(dend(24 downto 2) - row_dst(23 downto 2), 10) + 1;
                            n_src <= resize(send(24 downto 2) - row_src(23 downto 2), 10) + 1;
                            p0 <= row_dst(1 downto 0);
                            pend_b <= resize(row_dst(1 downto 0), 12) + c_w - 1;
                            sh <= row_src(1 downto 0) - row_dst(1 downto 0);
                            rd_cur <= row_src(ADDR_BITS+1 downto 2); rd_left <= resize(send(24 downto 2) - row_src(23 downto 2), 10) + 1;
                            rb_wcnt <= (others => '0');
                            wr_cur <= row_dst(ADDR_BITS+1 downto 2); words_left <= nd; k <= (others => '0');
                            -- the FIFO stream: destination words, one more when shifted, from
                            -- buffer word 0, or 511 (= -1) when the source lies behind
                            pend <= (others => '0'); f_wp <= "00"; f_rp <= "00"; f_cnt <= "000"; reserved <= "000";
                            if row_src(1 downto 0) = row_dst(1 downto 0) then
                                fetch_left <= nd; rb_raddr <= (others => '0'); primed <= '1';
                            elsif row_src(1 downto 0) < row_dst(1 downto 0) then
                                fetch_left <= nd + 1; rb_raddr <= (others => '1'); primed <= '0';
                            else
                                fetch_left <= nd + 1; rb_raddr <= (others => '0'); primed <= '0';
                            end if;
                            if is_fill = '1' then st <= B_WREQ;
                            elsif is_glyph = '1' then st <= B_GLYPH;
                            else st <= B_RDREQ; end if;
                        end if;
                    when B_GLYPH =>                                   -- the font row is out of the ROM
                        frow <= font_q; st <= B_WREQ;
                    -- ---- read the source row into the buffer, bursts of <= 128
                    when B_RDREQ =>
                        if rd_left > 128 then burst <= to_unsigned(127, 8);
                        else burst <= resize(rd_left - 1, 8); end if;
                        ln_req_r <= '1'; st <= B_RDRUN;
                    when B_RDRUN =>
                        if ln_ack = '1' then ln_req_r <= '0'; end if;
                        if ln_vld = '1' then
                            rb_we <= '1'; rb_waddr <= rb_wcnt; rb_wdata <= ln_dat; rb_wcnt <= rb_wcnt + 1;
                        end if;
                        if ln_done = '1' then
                            rd_cur <= rd_cur + resize(burst, ADDR_BITS) + 1;
                            rd_left <= rd_left - resize(burst, 10) - 1;
                            if rd_left = resize(burst, 10) + 1 then st <= B_WPREP; else st <= B_RDREQ; end if;
                        end if;
                    when B_WPREP =>                                   -- the last buffer write lands
                        st <= B_WREQ;
                    -- ---- write the destination row, runs of <= 128
                    when B_WREQ =>
                        if words_left > 128 then run_len <= to_unsigned(127, 8);
                        else run_len <= resize(words_left - 1, 8); end if;
                        wr_req_r <= '1'; st <= B_WRUN;
                    when B_WRUN =>
                        if wr_ack = '1' then wr_req_r <= '0'; end if;
                        if wr_done = '1' then
                            if words_left = 0 then st <= B_ROWEND;
                            else st <= B_WREQ; end if;                -- the run ended early (the port's guard)
                        end if;
                    when B_ROWEND =>
                        rows_left <= rows_left - 1;
                        if is_glyph = '1' then grow <= grow + 1; end if;
                        if rows_left = 1 then
                            st <= B_END;
                        else
                            if down = '1' then
                                row_dst <= row_dst - c_dstride; row_src <= row_src - c_sstride;
                            else
                                row_dst <= row_dst + c_dstride; row_src <= row_src + c_sstride;
                            end if;
                            st <= B_ROW;
                        end if;
                    when B_END =>
                        busy_r <= '0';
                        if err_r = '0' then ops <= ops + 1; end if;
                        if is_glyph = '1' then r_dst <= r_dst + 8; end if;   -- the next character's place
                        st <= B_IDLE;
                end case;
            end if;
        end if;
    end process;

    reg_dat_o <= std_logic_vector(resize(r_dst, 32))     when reg_adr = "0000" else
                 std_logic_vector(resize(r_src, 32))     when reg_adr = "0001" else
                 std_logic_vector(resize(r_w, 32))       when reg_adr = "0010" else
                 std_logic_vector(resize(r_h, 32))       when reg_adr = "0011" else
                 std_logic_vector(resize(r_dstride, 32)) when reg_adr = "0100" else
                 std_logic_vector(resize(r_sstride, 32)) when reg_adr = "0101" else
                 x"000000" & r_col                       when reg_adr = "0110" else
                 busy_r & err_r & std_logic_vector(cyc(23 downto 10)) & std_logic_vector(ops) when reg_adr = "0111" else
                 r_txt                                   when reg_adr = "1000" else
                 (others => '0');
end rtl;
