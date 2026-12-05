-- audio_in -- the OneChipBook's end of the card's audio (GPU.md 8, step 2e).
--
-- The GPU card sends its sound INSIDE the video stream: every raster line, in
-- the horizontal sync pulse (where VD carries no picture), it puts six bytes on
-- VD at fixed offsets after HS falls -- 48,363 lines a second = one stereo
-- sample per line. No wire beyond the twelve the video already uses, no
-- soldering, no FIFO: the sample clock IS the line clock, at both ends.
--
--   offset OFF+0   A5h                 marker: "this line carries audio"
--          OFF+1   left  bits 7..0     signed 16-bit
--          OFF+2   left  bits 15..8
--          OFF+3   right bits 7..0
--          OFF+4   right bits 15..8
--          OFF+5   check = 5Ah xor the four data bytes
--
-- Offset 0 is the first PCLK whose HS register reads low. A line with the
-- marker and a wrong check (a flipped bit on the slot: the link measured ~1 in
-- 10^9 pixels) keeps the previous sample and counts as rejected; a line without
-- the marker (a card bitstream without audio) is simply not audio.
--
-- The output: the laptop's own 6-bit resistor-ladder DACs (TR p.7: SR5..0 =
-- FPGA 120..115, SL5..0 = 114 113 108 107 106 105) feed its amplifier, speakers
-- and volume knob. A first-order error-feedback modulator turns the top SBITS
-- of each sample into 6-bit codes, updated every 2**DIV_LOG2 PCLKs (~4 MHz):
-- the quantisation noise is pushed far above the audio band, where the
-- amplifier's input filter removes it.
--
-- Registers (word offsets; the top maps them at the I/O page's 0x046-0x047):
--   0  ACTL   r/w  bits 1..0 the source: 0 silence, 1 the test tone, 2 the card
--                  (the reset value: card audio needs no host software at all);
--                  bit 2 tone on the left, bit 3 tone on the right (source 1).
--                  The test tone is a ~440 Hz square at 1/8 of full scale,
--                  made from the card's line rate (48,363 / 110).
--   1  ASTAT  r    bits 15..0 good samples received (wraps; 48,363 a second),
--                  bits 23..16 rejected samples (saturates at 255)
--             w    clears both counters
--
-- Everything sound-related runs on the card's PCLK, so the speakers are quiet
-- whenever the card's video is absent. ACTL crosses into PCLK as a quasi-static
-- value (written by hand, a glitch of one PCLK at worst); the counters cross
-- back through toggles and two-flop synchronisers.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity audio_in is
    generic (
        OFF      : natural  := 8;          -- the marker's offset in the sync pulse
        SBITS    : positive := 12;         -- sample bits the modulator uses (9..16)
        DIV_LOG2 : positive := 4;          -- modulator update = PCLK / 2**DIV_LOG2
        TONE_HALF : positive := 55);       -- lines per half period of the test tone
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        reg_adr   : in  std_logic;
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                        -- one pulse per access
        reg_we    : in  std_logic;
        -- video_in's input registers (pclk domain)
        pclk      : in  std_logic;
        hs_q      : in  std_logic;
        vd_q      : in  std_logic_vector(7 downto 0);
        -- the DACs
        dac_l     : out std_logic_vector(5 downto 0);
        dac_r     : out std_logic_vector(5 downto 0));
end audio_in;

architecture rtl of audio_in is
    constant LO_BITS : natural := SBITS - 8;                       -- bits kept from a low byte
    -- ------------------------------------------------------------ clk domain
    signal actl      : std_logic_vector(3 downto 0) := "0010";
    signal good_s, bad_s : std_logic_vector(2 downto 0) := (others => '0');
    signal good_cnt  : unsigned(15 downto 0) := (others => '0');
    signal bad_cnt   : unsigned(7 downto 0) := (others => '0');
    -- ------------------------------------------------------------ pclk domain
    signal hs_d      : std_logic := '1';
    signal pos       : unsigned(3 downto 0) := (others => '1');      -- the byte's offset, saturating
    signal mark_ok   : std_logic := '0';
    signal chk       : std_logic_vector(7 downto 0) := (others => '0');
    signal st_l, st_r, held_l, held_r : signed(SBITS-1 downto 0) := (others => '0');
    signal good_tog, bad_tog : std_logic := '0';
    signal tone_cnt  : integer range 0 to TONE_HALF - 1 := 0;
    signal tone_ph   : std_logic := '0';
    signal div       : unsigned(DIV_LOG2-1 downto 0) := (others => '0');
    signal err_l, err_r : unsigned(SBITS-7 downto 0) := (others => '0');
    signal out_l, out_r : std_logic_vector(5 downto 0) := "100000";

    -- one modulator step: the sample (offset to unsigned) plus the last error;
    -- the top six bits go to the ladder, the rest is the next error
    procedure step (s : in signed; signal e : inout unsigned; signal o : out std_logic_vector) is
        variable u   : unsigned(SBITS-1 downto 0);
        variable acc : unsigned(SBITS downto 0);
    begin
        u := unsigned(s); u(SBITS-1) := not u(SBITS-1);
        acc := ('0' & u) + resize(e, SBITS + 1);
        if acc(SBITS) = '1' then
            o <= "111111";                                    -- full scale: clamp
        else
            o <= std_logic_vector(acc(SBITS-1 downto SBITS-6));
        end if;
        e <= acc(SBITS-7 downto 0);
    end procedure;
begin
    -- ---------------------------------------------- registers (clk)
    process (clk)
    begin
        if rising_edge(clk) then
            good_s <= good_s(1 downto 0) & good_tog;
            bad_s  <= bad_s(1 downto 0) & bad_tog;
            if reset = '1' then
                actl <= "0010"; good_cnt <= (others => '0'); bad_cnt <= (others => '0');
            else
                if good_s(2) /= good_s(1) then good_cnt <= good_cnt + 1; end if;
                if bad_s(2) /= bad_s(1) and bad_cnt /= 255 then bad_cnt <= bad_cnt + 1; end if;
                if reg_stb = '1' and reg_we = '1' then
                    if reg_adr = '0' then
                        actl <= reg_dat_i(3 downto 0);
                    else
                        good_cnt <= (others => '0'); bad_cnt <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;
    -- the read data is a register (the I/O page acks a clock after the address):
    -- nothing of this block sits on the CPU's read-data path
    process (clk)
    begin
        if rising_edge(clk) then
            if reg_adr = '0' then reg_dat_o <= x"0000000" & actl;
            else reg_dat_o <= x"00" & std_logic_vector(bad_cnt) & std_logic_vector(good_cnt); end if;
        end if;
    end process;

    -- ---------------------------------------------- the receiver (pclk)
    process (pclk)
        variable b : std_logic_vector(7 downto 0);
    begin
        if rising_edge(pclk) then
            hs_d <= hs_q;
            b := vd_q;
            if hs_d = '1' and hs_q = '0' then
                pos <= to_unsigned(1, 4);                     -- this PCLK is offset 0
                -- the test tone runs on the line rate
                if tone_cnt = TONE_HALF - 1 then tone_cnt <= 0; tone_ph <= not tone_ph;
                else tone_cnt <= tone_cnt + 1; end if;
            elsif pos /= 15 then
                pos <= pos + 1;
            end if;
            if hs_q = '0' then
                if pos = OFF then
                    if b = x"A5" then mark_ok <= '1'; else mark_ok <= '0'; end if;
                    chk <= x"5A";
                elsif pos = OFF + 1 then
                    chk <= chk xor b;
                    st_l(LO_BITS-1 downto 0) <= signed(b(7 downto 8-LO_BITS));
                elsif pos = OFF + 2 then
                    chk <= chk xor b;
                    st_l(SBITS-1 downto LO_BITS) <= signed(b);
                elsif pos = OFF + 3 then
                    chk <= chk xor b;
                    st_r(LO_BITS-1 downto 0) <= signed(b(7 downto 8-LO_BITS));
                elsif pos = OFF + 4 then
                    chk <= chk xor b;
                    st_r(SBITS-1 downto LO_BITS) <= signed(b);
                elsif pos = OFF + 5 and mark_ok = '1' then
                    if chk = b then
                        held_l <= st_l; held_r <= st_r; good_tog <= not good_tog;
                    else
                        bad_tog <= not bad_tog;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- ---------------------------------------------- the modulators (pclk)
    process (pclk)
        variable sl, sr, tone : signed(SBITS-1 downto 0);
    begin
        if rising_edge(pclk) then
            div <= div + 1;
            if div = 0 then
                tone := (others => '0');
                tone(SBITS-4) := '1';                         -- 1/8 of full scale
                if tone_ph = '1' then tone := -tone; end if;
                case actl(1 downto 0) is
                    when "01" =>
                        sl := (others => '0'); sr := (others => '0');
                        if actl(2) = '1' then sl := tone; end if;
                        if actl(3) = '1' then sr := tone; end if;
                    when "10" =>
                        sl := held_l; sr := held_r;
                    when others =>
                        sl := (others => '0'); sr := (others => '0');
                end case;
                step(sl, err_l, out_l);
                step(sr, err_r, out_r);
            end if;
        end if;
    end process;
    dac_l <= out_l;
    dac_r <= out_r;
end rtl;
