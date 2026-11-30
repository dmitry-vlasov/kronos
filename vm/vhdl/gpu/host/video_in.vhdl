-- video_in -- the OneChipBook's end of the video return path (GPU.md 9, step 2c),
-- and the host's vblank interrupt VIRQ (step 2d, 2026-11-24).
--
-- The card sends palette INDEXES with its own pixel clock, centre-aligned
-- (GPU.md 3). Here: PCLK clocks the input registers for HS, VS, VD[7:0]; a
-- 256 x 18 palette RAM (one M4K, written from the CPU side, read in the PCLK
-- domain) turns the index into the 6+6+6-bit DAC value; the syncs ride along
-- two register stages so everything leaves aligned. When no VS edge has arrived
-- for PRESENT_MS the card is absent (unplugged, unconfigured, PCLK dead) and a
-- fallback raster made from the host's own video PLL shows a pattern instead,
-- so the panel never loses sync and "no video card" is visible as such.
--
-- Registers (word offsets inside the block; the top maps the block to the I/O
-- page at 0x040-0x043):
--   0  PAL_ADDR   write: the palette index the next PAL_DATA write goes to;
--                 read: it back
--   1  PAL_DATA   write: bits 17..12 red, 11..6 green, 5..0 blue -> palette[PAL_ADDR],
--                 then PAL_ADDR increments (so 256 writes fill it)
--   2  VSTATUS    read: bit 0 card present, bit 1 in vertical blanking,
--                 bits 15..8 frame counter (the card's VS edges), bit 16 = 1 (this block exists)
--   3  VIRQ       the vblank interrupt (CPU line 4 = trap 14h on the OneChipBook):
--                 write: bit 0 enable, bit 1 acknowledge (clears pending), bit 2 clear
--                 the counter; read: bit 0 enabled, bit 1 pending, bits 31..16 the
--                 interrupts raised. irq = enabled and pending (level), so the OS
--                 never sees the line unless software asked for it.
-- Power-on palette: RGB332 (index = rrrgggbb expanded), which makes the
-- console's 0xFF/0x00 white on black with no software at all.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity video_in is
    generic (
        CLK_HZ     : positive := 21477270;
        PRESENT_MS : positive := 100);
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        -- the slot bundle, card -> host
        pclk      : in  std_logic;
        hs_i      : in  std_logic;
        vs_i      : in  std_logic;
        vd_i      : in  std_logic_vector(7 downto 0);
        -- the host's own ~65 MHz video clock, for the fallback raster
        fclk      : in  std_logic;
        -- registers (system clock)
        reg_adr   : in  std_logic_vector(1 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                        -- one pulse per access
        reg_we    : in  std_logic;
        -- to the DAC / connector
        hsync     : out std_logic;
        vsync     : out std_logic;
        r, g, b   : out std_logic_vector(5 downto 0);
        present   : out std_logic;                        -- system clock domain
        vblank    : out std_logic;                        -- one clk pulse per card frame
        irq       : out std_logic;                        -- VIRQ: enabled and pending
        -- for audio_in (pclk domain): HS and VD one stage after the input registers,
        -- VD out of the palette RAM (see pal_t)
        hs_q      : out std_logic;
        vd_q      : out std_logic_vector(7 downto 0));
end video_in;

architecture rtl of video_in is
    -- ------------------------------------------------------------ palette
    -- bits 17..0 the colour; bits 25..18 the entry's OWN INDEX (written with every
    -- palette write, there from power-on): the palette's output then carries VD as
    -- the M4K's address register sampled it, which is what audio_in reads. vd_r must
    -- stay the RAM's address register and nothing else: on 2026-11-30 a second
    -- fanout (vd_r -> audio_in) moved it into the I/O cells, VD was sampled ~ns
    -- earlier than the picture had always been, and ~1 % of the audio samples failed
    type pal_t is array (0 to 255) of std_logic_vector(25 downto 0);
    function rgb332 return pal_t is
        variable p : pal_t;
        variable rr, gg, bb : unsigned(5 downto 0);
    begin
        for i in 0 to 255 loop
            rr := to_unsigned(i / 32, 3) & to_unsigned(i / 32, 3);            -- 3 bits -> 6
            gg := to_unsigned((i / 4) mod 8, 3) & to_unsigned((i / 4) mod 8, 3);
            bb := to_unsigned(i mod 4, 2) & to_unsigned(i mod 4, 2) & to_unsigned(i mod 4, 2);
            p(i) := std_logic_vector(to_unsigned(i, 8)) & std_logic_vector(rr) & std_logic_vector(gg) & std_logic_vector(bb);
        end loop;
        return p;
    end function;
    signal pal : pal_t := rgb332;
    signal pal_addr : unsigned(7 downto 0) := (others => '0');
    signal pal_we   : std_logic := '0';
    signal pal_wa   : unsigned(7 downto 0) := (others => '0');
    signal pal_wd   : std_logic_vector(25 downto 0) := (others => '0');
    -- ------------------------------------------------------------ pclk domain
    signal hs_r, vs_r, hs_2, vs_2, hs_c, vs_c : std_logic := '1';
    signal vd_r     : std_logic_vector(7 downto 0) := (others => '0');
    signal pal_q    : std_logic_vector(25 downto 0) := (others => '0');
    signal r_c, g_c, b_c : std_logic_vector(5 downto 0) := (others => '0');
    signal vs_tog   : std_logic := '0';                   -- flips at every VS fall
    -- ------------------------------------------------------------ clk domain
    signal tog_s    : std_logic_vector(2 downto 0) := (others => '0');
    signal vs_s     : std_logic_vector(1 downto 0) := (others => '1');
    signal frames   : unsigned(7 downto 0) := (others => '0');
    constant PRESENT_MAX : integer := CLK_HZ / 1000 * PRESENT_MS;
    signal absent_cnt : integer range 0 to PRESENT_MAX := PRESENT_MAX;
    signal present_i : std_logic := '0';
    signal virq_en, virq_pend : std_logic := '0';
    signal virq_cnt : unsigned(15 downto 0) := (others => '0');
    -- ------------------------------------------------------------ fallback (fclk)
    signal fx : integer range 0 to 1343 := 0;
    signal fy : integer range 0 to 805 := 0;
    signal hs_f, vs_f : std_logic := '1';
    signal r_f, g_f, b_f : std_logic_vector(5 downto 0) := (others => '0');
    signal pres_f : std_logic_vector(1 downto 0) := (others => '0');
begin
    -- ---------------------------------------------- card path (pclk)
    process (pclk)
    begin
        if rising_edge(pclk) then
            hs_r <= hs_i; vs_r <= vs_i; vd_r <= vd_i;        -- the input registers
            pal_q <= pal(to_integer(unsigned(vd_r)));         -- palette read, 1 cycle
            hs_2 <= hs_r; vs_2 <= vs_r;
            hs_c <= hs_2; vs_c <= vs_2;                       -- aligned with the colour below
            if hs_2 = '0' then                                -- the sync pulse carries the card's audio
                r_c <= (others => '0'); g_c <= (others => '0'); b_c <= (others => '0');   -- (audio_in): keep it black
            else
                r_c <= pal_q(17 downto 12); g_c <= pal_q(11 downto 6); b_c <= pal_q(5 downto 0);
            end if;
            if vs_2 = '1' and vs_r = '0' then vs_tog <= not vs_tog; end if;
        end if;
    end process;

    -- ---------------------------------------------- palette writes (clk)
    process (clk)
    begin
        if rising_edge(clk) then
            if pal_we = '1' then pal(to_integer(pal_wa)) <= pal_wd; end if;
        end if;
    end process;

    -- ---------------------------------------------- registers, presence (clk)
    process (clk)
    begin
        if rising_edge(clk) then
            pal_we <= '0';
            tog_s <= tog_s(1 downto 0) & vs_tog;
            vs_s  <= vs_s(0) & vs_c;
            vblank <= '0';
            if reset = '1' then
                pal_addr <= (others => '0'); frames <= (others => '0');
                absent_cnt <= PRESENT_MAX; present_i <= '0';
                virq_en <= '0'; virq_pend <= '0'; virq_cnt <= (others => '0');
            else
                if reg_stb = '1' and reg_we = '1' then
                    case reg_adr is
                        when "00" => pal_addr <= unsigned(reg_dat_i(7 downto 0));
                        when "01" => pal_we <= '1'; pal_wa <= pal_addr; pal_wd <= std_logic_vector(pal_addr) & reg_dat_i(17 downto 0);
                                     pal_addr <= pal_addr + 1;
                        when "11" => virq_en <= reg_dat_i(0);
                                     if reg_dat_i(1) = '1' or reg_dat_i(0) = '0' then virq_pend <= '0'; end if;
                                     if reg_dat_i(2) = '1' then virq_cnt <= (others => '0'); end if;
                        when others => null;
                    end case;
                end if;
                if tog_s(2) /= tog_s(1) then                  -- a card frame went by
                    frames <= frames + 1; vblank <= '1';
                    absent_cnt <= 0; present_i <= '1';
                    if virq_en = '1' then                     -- after the acknowledge above: a frame is never lost
                        virq_pend <= '1'; virq_cnt <= virq_cnt + 1;
                    end if;
                elsif absent_cnt /= PRESENT_MAX then
                    absent_cnt <= absent_cnt + 1;
                else
                    present_i <= '0';
                end if;
            end if;
        end if;
    end process;
    reg_dat_o <= x"000000" & std_logic_vector(pal_addr) when reg_adr = "00" else
                 x"0001" & std_logic_vector(frames) & "000000" & (not vs_s(1)) & present_i when reg_adr = "10" else
                 std_logic_vector(virq_cnt) & x"000" & "00" & virq_pend & virq_en when reg_adr = "11" else
                 (others => '0');
    present <= present_i;
    irq <= virq_en and virq_pend;
    hs_q <= hs_2;                                         -- aligned with pal_q
    vd_q <= pal_q(25 downto 18);

    -- ---------------------------------------------- fallback raster (fclk)
    -- the same 1344 x 806 totals; a dim set of eight colour bars with a white
    -- frame: unmistakably "no card", and the panel keeps its lock
    process (fclk)
        variable vis : boolean;
    begin
        if rising_edge(fclk) then
            pres_f <= pres_f(0) & present_i;
            if fx = 1343 then
                fx <= 0;
                if fy = 805 then fy <= 0; else fy <= fy + 1; end if;
            else
                fx <= fx + 1;
            end if;
            if fx >= 1048 and fx < 1184 then hs_f <= '0'; else hs_f <= '1'; end if;
            if fy >= 771 and fy < 777 then vs_f <= '0'; else vs_f <= '1'; end if;
            vis := fx < 1024 and fy < 768;
            if not vis then
                r_f <= (others => '0'); g_f <= (others => '0'); b_f <= (others => '0');
            elsif fx < 2 or fx >= 1022 or fy < 2 or fy >= 766 then
                r_f <= (others => '1'); g_f <= (others => '1'); b_f <= (others => '1');
            else
                r_f <= "00" & std_logic_vector(to_unsigned((fx / 128) / 4, 1)) & "000";
                g_f <= "00" & std_logic_vector(to_unsigned(((fx / 128) / 2) mod 2, 1)) & "000";
                b_f <= "00" & std_logic_vector(to_unsigned((fx / 128) mod 2, 1)) & "000";
            end if;
        end if;
    end process;

    -- ---------------------------------------------- the output choice
    hsync <= hs_c when present_i = '1' else hs_f;
    vsync <= vs_c when present_i = '1' else vs_f;
    r     <= r_c  when present_i = '1' else r_f;
    g     <= g_c  when present_i = '1' else g_f;
    b     <= b_c  when present_i = '1' else b_f;
end rtl;
