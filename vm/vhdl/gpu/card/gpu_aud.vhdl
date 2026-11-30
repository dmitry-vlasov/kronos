-- gpu_aud -- the card's sound (GPU.md 8, step 2e): a source of stereo samples,
-- one per raster line, sent to the host INSIDE the video stream.
--
-- The transport: in every horizontal sync pulse, where VD carries no picture,
-- six bytes go out on VD at fixed offsets after HS falls (the host's end and the
-- byte layout: ../host/audio_in.vhdl) -- A5h, left low/high, right low/high,
-- 5Ah xor the four. 1344 x 806 at 64.8 MHz = 48,363 lines = samples a second.
-- HS and VS pass untouched and VD keeps today's shape (register -> mux -> pad):
-- the slot's measured eye (PCLK at 202.5 degrees) stays valid.
--
-- The sources, chosen by ACTL (all in the CPU clock domain; the pixel side
-- latches the current sample at the HS fall and asks for the next one, through a
-- toggle, right after the payload -- ~20 us before it is needed):
--   1  a test sine: 256 points, 1/4 of full scale, phase step TONE per line
--      (596 = 439.8 Hz), on the channels ACTL bits 2 (left) / 3 (right) select
--   2  the stream FIFO: 512 stereo samples the CPU pushes, popped at SSTEP per
--      line in 16.16 (10000h = 48,363 Hz, 3A5Ch = 11,025 Hz); an empty FIFO
--      repeats the last sample and counts an underrun
-- Source 0 sends no marker at all: the host holds its last sample.
--
-- Registers (word offsets in the block; the top maps them at I/O 120h-12Fh):
--   0  ACTL   r/w  bits 1..0 the source, bit 2 left on, bit 3 right on (sine)
--   1  TONE   r/w  the sine's phase step per line, 16 bits
--   2  SPUSH  w    a stereo sample into the FIFO: bits 15..0 left, 31..16 right
--                  (signed); dropped when the FIFO is full
--   3  SSTAT  r    bits 9..0 the FIFO's fill (0-512), bits 31..16 underruns;
--             w    clears the underruns
--   4  SSTEP  r/w  FIFO pops per line, 16.16, at most 10000h
--   5  LINES  r    lines (= samples) sent since reset, 32 bits
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gpu_aud is
    generic (
        OFF : natural := 8);                              -- the marker's offset, = audio_in's
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        reg_adr   : in  std_logic_vector(3 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                        -- one pulse per access
        reg_we    : in  std_logic;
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

    process (clk)
        variable sum : unsigned(16 downto 0);
        variable ph  : unsigned(7 downto 0);
        variable q   : integer range 0 to 63;
    begin
        if rising_edge(clk) then
            f_we <= '0';
            line_s <= line_s(1 downto 0) & line_tog;
            wp_1 <= wr_ptr; wp_2 <= wp_1; wp_3 <= wp_2;      -- "not empty" lags a write by three clocks (BSRAM latency)
            if f_we = '1' then wr_ptr <= wr_ptr + 1; end if;
            if reset = '1' then
                actl <= "0000"; tone <= to_unsigned(596, 16); sstep <= to_unsigned(65536, 17);
                phase <= (others => '0'); sacc <= (others => '0'); lines <= (others => '0');
                underruns <= (others => '0'); wr_ptr <= (others => '0'); rd_ptr <= (others => '0');
                wp_1 <= (others => '0'); wp_2 <= (others => '0'); wp_3 <= (others => '0');
                strm_l <= (others => '0'); strm_r <= (others => '0');
                smp_l <= (others => '0'); smp_r <= (others => '0'); send <= '0';
            else
                if reg_stb = '1' and reg_we = '1' then
                    case to_integer(unsigned(reg_adr)) is
                        when 0 => actl <= reg_dat_i(3 downto 0);
                        when 1 => tone <= unsigned(reg_dat_i(15 downto 0));
                        when 2 => if wr_ptr - rd_ptr /= 512 then f_we <= '1'; f_wdata <= reg_dat_i; end if;
                        when 3 => underruns <= (others => '0');
                        when 4 => if unsigned(reg_dat_i(16 downto 0)) > 65536 then sstep <= to_unsigned(65536, 17);
                                  else sstep <= unsigned(reg_dat_i(16 downto 0)); end if;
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
                    if sum(16) = '1' and actl(1 downto 0) = "10" then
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
                when x"0" => reg_dat_o <= x"0000000" & actl;
                when x"1" => reg_dat_o <= x"0000" & std_logic_vector(tone);
                when x"3" => reg_dat_o <= std_logic_vector(underruns) & "000000" & std_logic_vector(wr_ptr - rd_ptr);
                when x"4" => reg_dat_o <= "000000000000000" & std_logic_vector(sstep);
                when x"5" => reg_dat_o <= std_logic_vector(lines);
                when others => reg_dat_o <= (others => '0');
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
end rtl;
