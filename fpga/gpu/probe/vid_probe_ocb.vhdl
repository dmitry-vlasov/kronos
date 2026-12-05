library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- vid_probe_ocb -- the host (Cyclone EP1C12) half of the video-return-path probe
-- (doc/GPU.md, step 2b). It is what the host will keep for good, minus the
-- palette RAM: it samples PCLK, HS, VS and VD[7:0] from the slot on PCLK's rising
-- edge (centre-aligned at the source) and puts the picture straight onto the
-- resistor DAC as grey (VD[7:2] on all three channels), so the panel shows what
-- crosses the slot -- that is the real path, and sparkle on the fine bands is the
-- failure mode this probe exists to see.
--
-- Beside the picture it CHECKS every pixel. The transmitter's four bands are
-- self-predicting sequences (vid_probe_20k.vhdl): pixel k must equal f(pixel k-1),
-- f = complement / rotate-left / LFSR by band. The band is known from the row,
-- the row from counting HS edges after VS, and the visible pixels from counting
-- PCLKs after the HS edge: the row after an HS rising edge has its pixels at
-- samples 160..1183, rows are l-29 for l = HS edges since the VS rising edge.
-- Two pixels at each end of a row and one row at each end of the frame are not
-- compared, so an off-by-one in that arithmetic costs nothing; what remains is
-- compared from the first VS edge after reset onwards.
--
-- Once a second, on the DB9 console UART (57600 8N1):
--   VP l=0540 f=0326 n=XXXXXXXX e=XXXXXXXX XXXXXXXX XXXXXXXX XXXXXXXX
-- l = PCLKs per line (0540 = 1344), f = lines per frame (0326 = 806), n = pixels
-- compared, e = mismatches per band 0..3, all hex, since the last reset. A clean
-- link reads n climbing by ~2F000000 per minute and e all zero; one wrong bit
-- shows as two mismatches. LED1 = frames arriving, LED9 = PCLK present,
-- LED2..5 = a band with mismatches. The board reset button zeroes the counters.
--
-- Pins (provisional plan of doc/GPU.md 10): PCLK on contact 8 = DPCLK5 (131),
-- the dedicated clock input; the rest plain inputs. Nothing drives a slot line.

entity vid_probe_ocb is
    generic (
        CLK_HZ      : positive := 21477270;
        BAUD        : positive := 57600;
        REPORT_CLKS : positive := 21477270);          -- one report per second
    port (
        clk       : in  std_logic;                     -- PIN_28, 21.47727 MHz
        rst_n     : in  std_logic;                     -- PIN_153, zeroes the counters
        pclk      : in  std_logic;                     -- contact 8
        hs_i      : in  std_logic;
        vs_i      : in  std_logic;
        vd_i      : in  std_logic_vector(7 downto 0);
        vga_hsync : out std_logic;
        vga_vsync : out std_logic;
        vga_r     : out std_logic_vector(5 downto 0);
        vga_g     : out std_logic_vector(5 downto 0);
        vga_b     : out std_logic_vector(5 downto 0);
        uart_txd  : out std_logic;
        led       : out std_logic_vector(8 downto 0));
end vid_probe_ocb;

architecture rtl of vid_probe_ocb is
    constant X_CMP_S : integer := 162;      -- first compared sample after the HS edge
    constant X_CMP_E : integer := 1181;     -- last one (the row spans 160..1183)
    constant L_ROW0  : integer := 29;       -- HS edges from VS to row 0
    constant V_CMP_S : integer := 1;
    constant V_CMP_E : integer := 766;

    -- pclk domain
    signal rst_s     : std_logic_vector(2 downto 0) := "000";
    signal hs_r, vs_r, hs_p, vs_p : std_logic := '1';
    signal vd_r, vd_p : std_logic_vector(7 downto 0) := (others => '0');
    signal x         : unsigned(11 downto 0) := (others => '0');
    signal l         : unsigned(10 downto 0) := (others => '0');
    signal synced    : std_logic := '0';
    signal line_len, frame_lines : unsigned(15 downto 0) := (others => '0');
    signal err0, err1, err2, err3, ncmp : unsigned(31 downto 0) := (others => '0');
    signal ftog, ptog : std_logic := '0';
    signal pdiv      : unsigned(15 downto 0) := (others => '0');
    signal req_s     : std_logic_vector(2 downto 0) := "000";
    signal ack       : std_logic := '0';
    signal s_err0, s_err1, s_err2, s_err3, s_ncmp : unsigned(31 downto 0) := (others => '0');
    signal s_ll, s_fl : unsigned(15 downto 0) := (others => '0');

    -- clk domain
    signal req       : std_logic := '0';
    signal ack_s, ftog_s, ptog_s : std_logic_vector(2 downto 0) := "000";
    signal v_alive, p_alive : unsigned(23 downto 0) := (others => '0');
    signal rep_ctr   : integer range 0 to REPORT_CLKS - 1 := 0;
    type st_t is (IDLE, WAIT_ACK, SEND);
    signal st        : st_t := IDLE;
    signal pos       : integer range 0 to 67 := 0;
    signal tx_stb, tx_busy : std_logic := '0';
    signal tx_data   : std_logic_vector(7 downto 0) := (others => '0');
    signal bad       : std_logic_vector(3 downto 0) := "0000";

    function lfsr8(s : std_logic_vector(7 downto 0)) return std_logic_vector is
    begin
        return s(6 downto 0) & (s(7) xor s(5) xor s(4) xor s(3));
    end function;

    function hexc(n : unsigned(3 downto 0)) return std_logic_vector is
    begin
        if n < 10 then return std_logic_vector(to_unsigned(48 + to_integer(n), 8));
        else return std_logic_vector(to_unsigned(55 + to_integer(n), 8)); end if;
    end function;

    -- hex digit i (0 = most significant) of a 32-bit counter: a mux, not a slice
    function nib(v : unsigned(31 downto 0); i : integer) return unsigned is
    begin
        case i is
            when 0 => return v(31 downto 28);
            when 1 => return v(27 downto 24);
            when 2 => return v(23 downto 20);
            when 3 => return v(19 downto 16);
            when 4 => return v(15 downto 12);
            when 5 => return v(11 downto 8);
            when 6 => return v(7 downto 4);
            when others => return v(3 downto 0);
        end case;
    end function;
begin
    -- ------------------------------------------------------------ pclk domain
    process (pclk)
        variable xk    : unsigned(11 downto 0);
        variable li    : integer range 0 to 2047;
        variable v     : integer range 0 to 2047;
        variable band  : integer range 0 to 3;
        variable expct : std_logic_vector(7 downto 0);
        variable hs_rise, vs_rise : boolean;
    begin
        if rising_edge(pclk) then
            rst_s <= rst_s(1 downto 0) & rst_n;
            hs_r <= hs_i; vs_r <= vs_i; vd_r <= vd_i;
            hs_p <= hs_r; vs_p <= vs_r; vd_p <= vd_r;
            hs_rise := (hs_r = '1') and (hs_p = '0');
            vs_rise := (vs_r = '1') and (vs_p = '0');

            -- x: this sample's distance from the HS rising edge (0 at the edge)
            if hs_rise then
                xk := (others => '0');
                line_len <= resize(x, 16);
            else
                xk := x;
            end if;
            x <= xk + 1;

            -- l: HS rising edges since the VS rising edge
            if vs_rise then
                l <= (others => '0');
                frame_lines <= resize(l, 16);
                ftog <= not ftog;
                synced <= '1';
            elsif hs_rise then
                l <= l + 1;
            end if;

            -- the comparison (the HS edge of a row precedes its pixels, so l is
            -- already this row's count when xk reaches 162)
            li := to_integer(l);
            if synced = '1' and li >= L_ROW0 + V_CMP_S and li <= L_ROW0 + V_CMP_E
               and xk >= X_CMP_S and xk <= X_CMP_E then
                v := li - L_ROW0;
                if    v < 192 then band := 0;
                elsif v < 384 then band := 1;
                elsif v < 576 then band := 2;
                else               band := 3; end if;
                case band is
                    when 0 | 1  => expct := not vd_p;
                    when 2      => expct := vd_p(6 downto 0) & vd_p(7);
                    when others => expct := lfsr8(vd_p);
                end case;
                ncmp <= ncmp + 1;
                if vd_r /= expct then
                    case band is
                        when 0      => err0 <= err0 + 1;
                        when 1      => err1 <= err1 + 1;
                        when 2      => err2 <= err2 + 1;
                        when others => err3 <= err3 + 1;
                    end case;
                end if;
            end if;

            -- PCLK-present toggle, ~1 kHz
            pdiv <= pdiv + 1;
            if pdiv = 65535 then ptog <= not ptog; end if;

            -- snapshot for the report
            req_s <= req_s(1 downto 0) & req;
            if req_s(2) /= req_s(1) then
                s_err0 <= err0; s_err1 <= err1; s_err2 <= err2; s_err3 <= err3;
                s_ncmp <= ncmp; s_ll <= line_len; s_fl <= frame_lines;
                ack <= not ack;
            end if;

            if rst_s(2) = '0' then
                err0 <= (others => '0'); err1 <= (others => '0');
                err2 <= (others => '0'); err3 <= (others => '0');
                ncmp <= (others => '0'); synced <= '0';
            end if;
        end if;
    end process;

    -- the picture, registered on PCLK, grey
    vga_hsync <= hs_r;
    vga_vsync <= vs_r;
    vga_r <= vd_r(7 downto 2);
    vga_g <= vd_r(7 downto 2);
    vga_b <= vd_r(7 downto 2);

    -- ------------------------------------------------------------- clk domain
    utx : entity work.probe_uart_tx
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => clk, data => tx_data, stb => tx_stb, busy => tx_busy, txd => uart_txd);

    process (clk)
        variable c : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk) then
            ack_s  <= ack_s(1 downto 0) & ack;
            ftog_s <= ftog_s(1 downto 0) & ftog;
            ptog_s <= ptog_s(1 downto 0) & ptog;
            if ftog_s(2) /= ftog_s(1) then v_alive <= (others => '1');
            elsif v_alive /= 0 then v_alive <= v_alive - 1; end if;
            if ptog_s(2) /= ptog_s(1) then p_alive <= (others => '1');
            elsif p_alive /= 0 then p_alive <= p_alive - 1; end if;

            tx_stb <= '0';
            case st is
                when IDLE =>
                    if rep_ctr = REPORT_CLKS - 1 then
                        rep_ctr <= 0; req <= not req; st <= WAIT_ACK;
                    else
                        rep_ctr <= rep_ctr + 1;
                    end if;
                when WAIT_ACK =>
                    if ack_s(2) = req then
                        st <= SEND; pos <= 0;
                        if s_err0 /= 0 then bad(0) <= '1'; else bad(0) <= '0'; end if;
                        if s_err1 /= 0 then bad(1) <= '1'; else bad(1) <= '0'; end if;
                        if s_err2 /= 0 then bad(2) <= '1'; else bad(2) <= '0'; end if;
                        if s_err3 /= 0 then bad(3) <= '1'; else bad(3) <= '0'; end if;
                    end if;
                when SEND =>
                    if tx_busy = '0' and tx_stb = '0' then
                        if pos = 67 then
                            st <= IDLE;
                        else
                            case pos is
                                when 0  => c := x"56";                      -- V
                                when 1  => c := x"50";                      -- P
                                when 2  => c := x"20";
                                when 3  => c := x"6C";                      -- l
                                when 4  => c := x"3D";                      -- =
                                when 5  => c := hexc(s_ll(15 downto 12));
                                when 6  => c := hexc(s_ll(11 downto 8));
                                when 7  => c := hexc(s_ll(7 downto 4));
                                when 8  => c := hexc(s_ll(3 downto 0));
                                when 9  => c := x"20";
                                when 10 => c := x"66";                      -- f
                                when 11 => c := x"3D";
                                when 12 => c := hexc(s_fl(15 downto 12));
                                when 13 => c := hexc(s_fl(11 downto 8));
                                when 14 => c := hexc(s_fl(7 downto 4));
                                when 15 => c := hexc(s_fl(3 downto 0));
                                when 16 => c := x"20";
                                when 17 => c := x"6E";                      -- n
                                when 18 => c := x"3D";
                                when 19 to 26 => c := hexc(nib(s_ncmp, pos - 19));
                                when 27 => c := x"20";
                                when 28 => c := x"65";                      -- e
                                when 29 => c := x"3D";
                                when 30 to 37 => c := hexc(nib(s_err0, pos - 30));
                                when 38 => c := x"20";
                                when 39 to 46 => c := hexc(nib(s_err1, pos - 39));
                                when 47 => c := x"20";
                                when 48 to 55 => c := hexc(nib(s_err2, pos - 48));
                                when 56 => c := x"20";
                                when 57 to 64 => c := hexc(nib(s_err3, pos - 57));
                                when 65 => c := x"0D";
                                when others => c := x"0A";
                            end case;
                            tx_data <= c; tx_stb <= '1'; pos <= pos + 1;
                        end if;
                    end if;
            end case;
        end if;
    end process;

    led(0) <= '1' when v_alive /= 0 else '0';
    led(4 downto 1) <= bad;
    led(7 downto 5) <= (others => '0');
    led(8) <= '1' when p_alive /= 0 else '0';
end rtl;
