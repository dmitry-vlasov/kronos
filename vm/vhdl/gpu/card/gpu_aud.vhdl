-- gpu_aud -- the card's sound (GPU.md 8, step 2e): a source of stereo samples,
-- one per raster line, sent to the host INSIDE the video stream.
--
-- The transport: in every horizontal sync pulse, where VD carries no picture,
-- six bytes go out on VD at fixed offsets after HS falls (the host's end and the
-- byte layout: ../host/audio_in.vhdl) -- A5h, left low/high, right low/high,
-- 5Ah xor the four. 1344 x 806 at 64.8 MHz = 48,363 lines = samples a second.
-- HS and VS pass untouched and VD keeps today's shape (register -> mux -> pad);
-- the host frames the payload only with PCLK at 247.5-0 degrees (315 since
-- 2026-11-30, GPU.md 8).
--
-- The sources, chosen by ACTL (all in the CPU clock domain; the pixel side
-- latches the current sample at the HS fall and asks for the next one, through a
-- toggle, right after the payload -- ~20 us before it is needed):
--   1  a test sine: 256 points, 1/4 of full scale, phase step TONE per line
--      (596 = 439.8 Hz), on the channels ACTL bits 2 (left) / 3 (right) select
--   2  the stream FIFO: 512 stereo samples the CPU pushes, popped at SSTEP per
--      line in 16.16 (10000h = 48,363 Hz, 3A5Ch = 11,025 Hz); an empty FIFO
--      repeats the last sample and counts an underrun
--   3  the MIXER (step 2e (2), 2026-12-01): eight voices from the SDRAM plus
--      the stream FIFO, summed and clamped. A voice plays 8-bit unsigned PCM
--      (DOOM's DMX lumps as they lie in the card's memory) from VSTART up to
--      VEND, advancing VSTEP (16.16 bytes) a line, at its own left and right
--      volume (0-255: 255 = a full-scale voice). Once a line the mixer walks
--      the voices one after another: their state is eight words each in one
--      block RAM (read word by word, ~20 clocks a voice of the ~1,050 a line);
--      the byte at the position (each voice keeps the last word it read, so at
--      11,025 Hz it reads the SDRAM every ~17 lines, through the line port,
--      ahead of the blitter), times the volumes, into the sums; then the
--      position moves on, and at VEND a voice stops -- or, looping, starts
--      again at VSTART. A mix not finished by the next line is counted (MSTAT)
--      and the next one starts as soon as it is (one line can wait; the host
--      hears one sample twice). The voices read the SDRAM: the CPU cleans its
--      cache first (I/O 058h). They advance only while the mixer is the source.
--      The FM synthesizer's sample (gpu_fm.vhdl, DOOM's music: 18 OPL-style
--      two-operator channels, computed once a line beside the voices) goes
--      into the same sum, a line late.
-- Source 0 sends no marker at all: the host holds its last sample.
--
-- Registers (word offsets in the block; the top maps them at I/O 120h-13Fh):
--   0  ACTL   r/w  bits 1..0 the source, bit 2 left on, bit 3 right on (sine)
--   1  TONE   r/w  the sine's phase step per line, 16 bits
--   2  SPUSH  w    a stereo sample into the FIFO: bits 15..0 left, 31..16 right
--                  (signed); dropped when the FIFO is full
--   3  SSTAT  r    bits 9..0 the FIFO's fill (0-512), bits 31..16 underruns;
--             w    clears the underruns
--   4  SSTEP  r/w  FIFO pops per line, 16.16, at most 10000h
--   5  LINES  r    lines (= samples) sent since reset, 32 bits
--   6  MSTAT  r    bits 7..0 the voices on, bits 31..16 late mixes (saturating);
--             w    clears the late count
--   8  VSEL   r/w  the voice (0-7) registers 9-13 address
--   9  VSTART w    the first sample's byte address (4 x word + byte, byte 0 =
--                  bits 7..0); the voice (re)starts there at its next mix
--  10  VEND   w    the byte address after the last sample
--  11  VSTEP  w    bytes per line, 16.16, at most 3FFFFh (11,025 Hz = 3A5Ch)
--  12  VVOL   w    bits 7..0 left, 15..8 right
--  13  VCTL   r/w  bit 0 on (the mixer clears it at a one-shot's end), bit 1 loop
--  14  FMW    w    an FM register: bits 16..8 the register (bank 1 = bit 16:
--                  channels 9-17), bits 7..0 its value (gpu_fm.vhdl)
--  15  FMCTL  r/w  bits 7..0 the FM volume (64 = x1, after reset), bit 8 (w) =
--                  silence every operator; r: bits 31..16 late FM samples
--                  (saturating; a write clears them)
--  16  FMQ    w    a TIMED FM register write: bits 16..0 as FMW, bits 31..17 the
--                  lines to wait first (after the write queued before it): DOOM's
--                  sequencer queues the music ~0.2 s ahead, the notes keep time
--  17  FMQS   r    bits 10..0 the queued writes not yet made (512 + the head)
--             w    bit 0: flush the queue
-- One block RAM write per register write: VSTART writes the start word and a
-- restart flag, the mixer puts the position there when it next loads the voice.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gpu_aud is
    generic (
        OFF       : natural := 8;                         -- the marker's offset, = audio_in's
        ADDR_BITS : natural := 22);                       -- the line port's word address
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        reg_adr   : in  std_logic_vector(4 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                        -- one pulse per access
        reg_we    : in  std_logic;
        -- the voices' reads: one word at a time through the line port (sdram20k)
        ln_req    : out std_logic;
        ln_adr    : out std_logic_vector(ADDR_BITS-1 downto 0);
        ln_len    : out std_logic_vector(7 downto 0);
        ln_ack    : in  std_logic;
        ln_dat    : in  std_logic_vector(31 downto 0);
        ln_vld    : in  std_logic;
        -- the pixel side: the scanout's bundle in, the slot's out
        pclk      : in  std_logic;
        hs_i      : in  std_logic;
        vd_i      : in  std_logic_vector(7 downto 0);
        vd_o      : out std_logic_vector(7 downto 0));
end gpu_aud;

architecture rtl of gpu_aud is
    -- ------------------------------------------------------------ the sine
    type sine_t is array (0 to 63) of signed(15 downto 0);
    function quarter return sine_t is
        variable t : sine_t;
    begin
        for i in 0 to 63 loop
            t(i) := to_signed(integer(round(8191.0 * sin(MATH_PI / 2.0 * (real(i) + 0.5) / 64.0))), 16);
        end loop;
        return t;
    end function;
    constant SINE : sine_t := quarter;
    -- ------------------------------------------------------------ clk domain
    signal actl     : std_logic_vector(3 downto 0) := "0000";
    signal tone     : unsigned(15 downto 0) := to_unsigned(596, 16);
    signal phase    : unsigned(15 downto 0) := (others => '0');
    signal sstep    : unsigned(16 downto 0) := to_unsigned(65536, 17);
    signal sacc     : unsigned(15 downto 0) := (others => '0');
    signal lines    : unsigned(31 downto 0) := (others => '0');
    signal underruns : unsigned(15 downto 0) := (others => '0');
    signal wr_ptr, rd_ptr, wp_1, wp_2, wp_3 : unsigned(9 downto 0) := (others => '0');
    signal f_we     : std_logic := '0';
    signal f_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal f_q      : std_logic_vector(31 downto 0);
    signal line_s   : std_logic_vector(2 downto 0) := (others => '0');
    signal strm_l, strm_r : signed(15 downto 0) := (others => '0');
    signal sin_v    : signed(15 downto 0) := (others => '0');
    signal smp_l, smp_r : signed(15 downto 0) := (others => '0');   -- read by the pixel side
    signal send     : std_logic := '0';                               -- ditto
    -- ------------------------------------------------------------ the mixer
    -- the voice RAM: voice v at words 8v + (F_POS, F_FRAC, F_START, F_END,
    -- F_STEP, F_VOL, F_WORD, F_TAG); one write port, the CPU's writes first
    constant BA : natural := ADDR_BITS + 2;                           -- a byte address
    constant F_POS : natural := 0; constant F_FRAC : natural := 1; constant F_START : natural := 2;
    constant F_END : natural := 3; constant F_STEP : natural := 4; constant F_VOL   : natural := 5;
    constant F_WORD : natural := 6; constant F_TAG : natural := 7;
    signal vr_we    : std_logic := '0';
    signal vr_wa, vr_ra : unsigned(8 downto 0) := (others => '0');
    signal vr_wd, vr_q : std_logic_vector(31 downto 0);
    signal v_on, v_loop, v_cv, v_rst : std_logic_vector(7 downto 0) := (others => '0');
    signal v_touch  : std_logic_vector(7 downto 0) := (others => '0');   -- the CPU wrote it during its mix
    signal vsel     : unsigned(2 downto 0) := (others => '0');
    type m_t is (M_IDLE, M_LOAD, M_READ, M_CHECK, M_WAIT, M_MAC, M_ACC, M_WB, M_DONE);
    signal mst      : m_t := M_IDLE;
    signal mv       : unsigned(2 downto 0) := (others => '0');
    signal rc       : unsigned(3 downto 0) := (others => '0');        -- M_READ's clock
    signal wc       : unsigned(1 downto 0) := (others => '0');        -- M_WB's word
    signal w_pos, w_start, w_end : unsigned(BA-1 downto 0) := (others => '0');
    signal w_frac   : unsigned(15 downto 0) := (others => '0');
    signal w_step   : unsigned(17 downto 0) := (others => '0');
    signal w_vl, w_vr : unsigned(7 downto 0) := (others => '0');
    signal w_word   : std_logic_vector(31 downto 0) := (others => '0');
    signal w_tag    : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    signal w_on, w_fetched : std_logic := '0';
    signal prod_l, prod_r : signed(17 downto 0) := (others => '0');
    signal acc_l, acc_r : signed(20 downto 0) := (others => '0');
    signal mix_l, mix_r : signed(15 downto 0) := (others => '0');
    signal fx_l, fx_r : signed(16 downto 0) := (others => '0');       -- the FIFO's + FM's sample of this mix
    signal fm_go, fm_wstb, fm_cstb, fm_qstb, fm_qcstb : std_logic := '0';
    signal fm_qcnt  : std_logic_vector(10 downto 0);
    signal fm_l, fm_r : signed(15 downto 0);
    signal fm_vol   : std_logic_vector(7 downto 0);
    signal fm_late  : std_logic_vector(15 downto 0);
    signal pending  : std_logic := '0';
    signal late     : unsigned(15 downto 0) := (others => '0');
    signal ln_req_r : std_logic := '0';
    signal ln_adr_r : unsigned(ADDR_BITS-1 downto 0) := (others => '0');
    -- ------------------------------------------------------------ pclk domain
    signal hs_d     : std_logic := '1';
    signal pos      : unsigned(3 downto 0) := (others => '1');       -- the NEXT pclk's offset, saturating
    signal tx_l, tx_r : std_logic_vector(15 downto 0) := (others => '0');
    signal tx_on    : std_logic := '0';
    signal ins      : std_logic := '0';
    signal pbyte    : std_logic_vector(7 downto 0) := (others => '0');
    signal line_tog : std_logic := '0';
begin
    -- ================================================================ CPU side
    fifo : entity work.kbus_dpram
        generic map (AW => 9, RD_LAT => 1)
        port map (wclk => clk, we => f_we, waddr => wr_ptr(8 downto 0), wdata => f_wdata,
                  rclk => clk, raddr => rd_ptr(8 downto 0), rdata => f_q);
    -- the voices (64 of the 512 words: 512 so that it is a block RAM, not LUTs)
    vram : entity work.kbus_dpram
        generic map (AW => 9, RD_LAT => 1)
        port map (wclk => clk, we => vr_we, waddr => vr_wa, wdata => vr_wd,
                  rclk => clk, raddr => vr_ra, rdata => vr_q);

    -- the FM synthesizer (DOOM's music): a sample a line, beside the voices
    fm_wstb <= reg_stb and reg_we when reg_adr = "01110" else '0';
    fm_cstb <= reg_stb and reg_we when reg_adr = "01111" else '0';
    fm_qstb <= reg_stb and reg_we when reg_adr = "10000" else '0';
    fm_qcstb <= reg_stb and reg_we when reg_adr = "10001" else '0';
    fm : entity work.gpu_fm
        port map (clk => clk, reset => reset, w_stb => fm_wstb, w_dat => reg_dat_i(16 downto 0),
                  c_stb => fm_cstb, c_dat => reg_dat_i(8 downto 0),
                  q_stb => fm_qstb, q_dat => reg_dat_i, qc_stb => fm_qcstb, qc_dat => reg_dat_i(0),
                  q_cnt => fm_qcnt, a_stb => open, a_dat => open, go => fm_go,
                  out_l => fm_l, out_r => fm_r, vol_o => fm_vol, late_o => fm_late);

    process (clk)
        variable sum : unsigned(16 downto 0);
        variable ph  : unsigned(7 downto 0);
        variable q   : integer range 0 to 63;
        variable smp : signed(8 downto 0);
        variable nxt : unsigned(BA+15 downto 0);
        variable t_l, t_r : signed(21 downto 0);
        variable cpu_w : boolean;
        variable k   : integer range 0 to 7;
        function clamp(t : signed(21 downto 0)) return signed is
        begin
            if t > 32767 then return to_signed(32767, 16);
            elsif t < -32768 then return to_signed(-32768, 16);
            else return t(15 downto 0); end if;
        end function;
    begin
        if rising_edge(clk) then
            f_we <= '0';
            vr_we <= '0';
            fm_go <= '0';
            line_s <= line_s(1 downto 0) & line_tog;
            wp_1 <= wr_ptr; wp_2 <= wp_1; wp_3 <= wp_2;      -- "not empty" lags a write by three clocks (BSRAM latency)
            if f_we = '1' then wr_ptr <= wr_ptr + 1; end if;
            -- a register write that goes into the voice RAM takes its write port this clock
            cpu_w := reg_stb = '1' and reg_we = '1' and reg_adr(4 downto 3) = "01" and
                     unsigned(reg_adr(2 downto 0)) >= 1 and unsigned(reg_adr(2 downto 0)) <= 4;
            if reset = '1' then
                actl <= "0000"; tone <= to_unsigned(596, 16); sstep <= to_unsigned(65536, 17);
                phase <= (others => '0'); sacc <= (others => '0'); lines <= (others => '0');
                underruns <= (others => '0'); wr_ptr <= (others => '0'); rd_ptr <= (others => '0');
                wp_1 <= (others => '0'); wp_2 <= (others => '0'); wp_3 <= (others => '0');
                strm_l <= (others => '0'); strm_r <= (others => '0');
                smp_l <= (others => '0'); smp_r <= (others => '0'); send <= '0';
                mst <= M_IDLE; pending <= '0'; late <= (others => '0'); ln_req_r <= '0';
                v_on <= (others => '0'); v_cv <= (others => '0'); v_touch <= (others => '0'); v_rst <= (others => '0');
                mix_l <= (others => '0'); mix_r <= (others => '0');
            else
                -- ======== the mixer: once a line, the eight voices one after another
                k := to_integer(mv);
                case mst is
                    when M_IDLE =>
                        if pending = '1' then
                            pending <= '0'; mv <= "000"; acc_l <= (others => '0'); acc_r <= (others => '0');
                            fx_l <= resize(strm_l, 17) + fm_l; fx_r <= resize(strm_r, 17) + fm_r;
                            mst <= M_LOAD;
                        end if;
                    when M_LOAD =>
                        if v_on(k) = '0' then
                            if mv = 7 then mst <= M_DONE; else mv <= mv + 1; end if;
                        else
                            v_touch(k) <= '0'; rc <= (others => '0'); w_on <= '1'; w_fetched <= '0';
                            mst <= M_READ;
                        end if;
                    when M_READ =>                      -- the eight words: an address a clock, data two later
                        vr_ra <= "000" & mv & rc(2 downto 0);
                        rc <= rc + 1;
                        case to_integer(rc) - 2 is
                            when F_POS   => w_pos <= unsigned(vr_q(BA-1 downto 0));
                            when F_FRAC  => w_frac <= unsigned(vr_q(15 downto 0));
                            when F_START => w_start <= unsigned(vr_q(BA-1 downto 0));
                                            if v_rst(k) = '1' then               -- a new start: the position too
                                                w_pos <= unsigned(vr_q(BA-1 downto 0)); w_frac <= (others => '0');
                                            end if;
                            when F_END   => w_end <= unsigned(vr_q(BA-1 downto 0));
                            when F_STEP  => w_step <= unsigned(vr_q(17 downto 0));
                            when F_VOL   => w_vl <= unsigned(vr_q(7 downto 0)); w_vr <= unsigned(vr_q(15 downto 8));
                            when F_WORD  => w_word <= vr_q;
                            when F_TAG   => w_tag <= unsigned(vr_q(ADDR_BITS-1 downto 0)); mst <= M_CHECK;
                            when others  => null;
                        end case;
                    when M_CHECK =>
                        if v_cv(k) = '1' and v_rst(k) = '0' and w_tag = w_pos(BA-1 downto 2) then
                            mst <= M_MAC;
                        else
                            ln_req_r <= '1'; ln_adr_r <= w_pos(BA-1 downto 2); mst <= M_WAIT;
                        end if;
                    when M_WAIT =>
                        if ln_ack = '1' then ln_req_r <= '0'; end if;
                        if ln_vld = '1' then
                            w_word <= ln_dat; w_tag <= w_pos(BA-1 downto 2); w_fetched <= '1'; mst <= M_MAC;
                        end if;
                    when M_MAC =>
                        case to_integer(w_pos(1 downto 0)) is
                            when 0      => smp := signed('0' & w_word(7 downto 0)) - 128;
                            when 1      => smp := signed('0' & w_word(15 downto 8)) - 128;
                            when 2      => smp := signed('0' & w_word(23 downto 16)) - 128;
                            when others => smp := signed('0' & w_word(31 downto 24)) - 128;
                        end case;
                        prod_l <= smp * signed('0' & w_vl);
                        prod_r <= smp * signed('0' & w_vr);
                        nxt := (w_pos & w_frac) + resize(w_step, BA + 16);
                        w_frac <= nxt(15 downto 0);
                        if nxt(BA+15 downto 16) >= w_end then
                            if v_loop(k) = '1' then w_pos <= w_start;
                            else w_pos <= nxt(BA+15 downto 16); w_on <= '0'; end if;
                        else
                            w_pos <= nxt(BA+15 downto 16);
                        end if;
                        mst <= M_ACC;
                    when M_ACC =>
                        acc_l <= acc_l + prod_l; acc_r <= acc_r + prod_r;
                        wc <= "00"; mst <= M_WB;
                    when M_WB =>                        -- position, fraction, word, tag -- unless the CPU came first
                        if v_touch(k) = '1' then
                            if mv = 7 then mst <= M_DONE; else mv <= mv + 1; mst <= M_LOAD; end if;
                        elsif not cpu_w then
                            vr_we <= '1';
                            case wc is
                                when "00"   => vr_wa <= "000" & mv & "000"; vr_wd <= std_logic_vector(resize(w_pos, 32));
                                when "01"   => vr_wa <= "000" & mv & "001"; vr_wd <= x"0000" & std_logic_vector(w_frac);
                                when "10"   => vr_wa <= "000" & mv & "110"; vr_wd <= w_word;
                                when others => vr_wa <= "000" & mv & "111"; vr_wd <= std_logic_vector(resize(w_tag, 32));
                            end case;
                            wc <= wc + 1;
                            if wc = 3 or (wc = 1 and w_fetched = '0') then
                                v_on(k) <= w_on; v_rst(k) <= '0';
                                if w_fetched = '1' then v_cv(k) <= '1'; end if;
                                if mv = 7 then mst <= M_DONE; else mv <= mv + 1; mst <= M_LOAD; end if;
                            end if;
                        end if;
                    when M_DONE =>
                        t_l := resize(acc_l, 22) + resize(fx_l, 22);
                        t_r := resize(acc_r, 22) + resize(fx_r, 22);
                        mix_l <= clamp(t_l); mix_r <= clamp(t_r);
                        mst <= M_IDLE;
                end case;

                if reg_stb = '1' and reg_we = '1' then
                    case to_integer(unsigned(reg_adr)) is
                        when 0 => actl <= reg_dat_i(3 downto 0);
                        when 1 => tone <= unsigned(reg_dat_i(15 downto 0));
                        when 2 => if wr_ptr - rd_ptr /= 512 then f_we <= '1'; f_wdata <= reg_dat_i; end if;
                        when 3 => underruns <= (others => '0');
                        when 4 => if unsigned(reg_dat_i(16 downto 0)) > 65536 then sstep <= to_unsigned(65536, 17);
                                  else sstep <= unsigned(reg_dat_i(16 downto 0)); end if;
                        when 6 => late <= (others => '0');
                        when 8 => vsel <= unsigned(reg_dat_i(2 downto 0));
                        when 9 => vr_we <= '1'; vr_wa <= "000" & vsel & "010"; vr_wd <= reg_dat_i;
                                  v_rst(to_integer(vsel)) <= '1'; v_cv(to_integer(vsel)) <= '0';
                                  v_touch(to_integer(vsel)) <= '1';
                        when 10 => vr_we <= '1'; vr_wa <= "000" & vsel & "011"; vr_wd <= reg_dat_i;
                        when 11 => vr_we <= '1'; vr_wa <= "000" & vsel & "100";
                                   if unsigned(reg_dat_i(31 downto 18)) /= 0 then vr_wd <= x"0003FFFF";
                                   else vr_wd <= reg_dat_i; end if;
                        when 12 => vr_we <= '1'; vr_wa <= "000" & vsel & "101"; vr_wd <= reg_dat_i;
                        when 13 => v_on(to_integer(vsel)) <= reg_dat_i(0); v_loop(to_integer(vsel)) <= reg_dat_i(1);
                                   v_touch(to_integer(vsel)) <= '1';
                        when others => null;
                    end case;
                end if;

                -- the sine's next value (one clock of table lookup; phase moves once a line)
                ph := phase(15 downto 8);
                if ph(6) = '0' then q := to_integer(ph(5 downto 0)); else q := 63 - to_integer(ph(5 downto 0)); end if;
                if ph(7) = '0' then sin_v <= SINE(q); else sin_v <= -SINE(q); end if;

                -- a line went out: the next sample
                if line_s(2) /= line_s(1) then
                    lines <= lines + 1;
                    phase <= phase + tone;
                    sum := ('0' & sacc) + sstep;
                    sacc <= sum(15 downto 0);
                    if actl(1 downto 0) = "11" then             -- the mixer's line
                        fm_go <= '1';
                        if mst /= M_IDLE or pending = '1' then
                            if late /= x"FFFF" then late <= late + 1; end if;
                        end if;
                        pending <= '1';
                    end if;
                    if sum(16) = '1' and actl(1) = '1' then
                        if wp_3 /= rd_ptr then
                            strm_l <= signed(f_q(15 downto 0)); strm_r <= signed(f_q(31 downto 16));
                            rd_ptr <= rd_ptr + 1;
                        else
                            if underruns /= x"FFFF" then underruns <= underruns + 1; end if;
                        end if;
                    end if;
                end if;
                -- what the pixel side sends next (it latches at the next HS fall, ~20 us away)
                case actl(1 downto 0) is
                    when "01" =>
                        if actl(2) = '1' then smp_l <= sin_v; else smp_l <= (others => '0'); end if;
                        if actl(3) = '1' then smp_r <= sin_v; else smp_r <= (others => '0'); end if;
                        send <= '1';
                    when "10" =>
                        smp_l <= strm_l; smp_r <= strm_r; send <= '1';
                    when "11" =>
                        smp_l <= mix_l; smp_r <= mix_r; send <= '1';
                    when others =>
                        smp_l <= (others => '0'); smp_r <= (others => '0'); send <= '0';
                end case;
            end if;
        end if;
    end process;

    -- the read data is a register (the I/O page acks a clock after the address):
    -- nothing of this block sits on the CPU's read-data path
    process (clk)
    begin
        if rising_edge(clk) then
            case reg_adr is
                when "00000" => reg_dat_o <= x"0000000" & actl;
                when "00001" => reg_dat_o <= x"0000" & std_logic_vector(tone);
                when "00011" => reg_dat_o <= std_logic_vector(underruns) & "000000" & std_logic_vector(wr_ptr - rd_ptr);
                when "00100" => reg_dat_o <= "000000000000000" & std_logic_vector(sstep);
                when "00101" => reg_dat_o <= std_logic_vector(lines);
                when "00110" => reg_dat_o <= std_logic_vector(late) & x"00" & v_on;
                when "01000" => reg_dat_o <= x"0000000" & '0' & std_logic_vector(vsel);
                when "01101" => reg_dat_o <= x"0000000" & "00" & v_loop(to_integer(vsel)) & v_on(to_integer(vsel));
                when "01111" => reg_dat_o <= fm_late & x"00" & fm_vol;
                when "10001" => reg_dat_o <= x"00000" & '0' & fm_qcnt;
                when others  => reg_dat_o <= (others => '0');
            end case;
        end if;
    end process;

    -- ================================================================ pixel side
    -- pos/ins/pbyte are registers computed for the NEXT pclk, so the pad sees
    -- register -> mux -> pad, as before; offset 0 = the first pclk HS is low.
    process (pclk)
        variable k : integer range 0 to 15;
        variable n : integer range 0 to 16;
        variable c : std_logic_vector(7 downto 0);
    begin
        if rising_edge(pclk) then
            hs_d <= hs_i;
            if hs_d = '1' and hs_i = '0' then
                k := 0;
                tx_l <= std_logic_vector(smp_l); tx_r <= std_logic_vector(smp_r); tx_on <= send;   -- stable for ~20 us
            else
                k := to_integer(pos);
            end if;
            n := k + 1;
            if n < 15 then pos <= to_unsigned(n, 4); else pos <= to_unsigned(15, 4); end if;
            ins <= '0';
            if tx_on = '1' then
                c := x"5A" xor tx_l(7 downto 0) xor tx_l(15 downto 8) xor tx_r(7 downto 0) xor tx_r(15 downto 8);
                if n = OFF then ins <= '1'; pbyte <= x"A5";
                elsif n = OFF + 1 then ins <= '1'; pbyte <= tx_l(7 downto 0);
                elsif n = OFF + 2 then ins <= '1'; pbyte <= tx_l(15 downto 8);
                elsif n = OFF + 3 then ins <= '1'; pbyte <= tx_r(7 downto 0);
                elsif n = OFF + 4 then ins <= '1'; pbyte <= tx_r(15 downto 8);
                elsif n = OFF + 5 then ins <= '1'; pbyte <= c;
                end if;
            end if;
            if n = OFF + 6 and k /= 15 then line_tog <= not line_tog; end if;   -- ask for the next sample
        end if;
    end process;
    vd_o <= pbyte when ins = '1' else vd_i;

    ln_req <= ln_req_r;
    ln_adr <= std_logic_vector(ln_adr_r);
    ln_len <= (others => '0');                            -- one word
end rtl;
