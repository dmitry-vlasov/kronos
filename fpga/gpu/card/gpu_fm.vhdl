-- gpu_fm -- the card's FM synthesizer: DOOM's music (GPU.md 8). Built to the
-- spec fm_model.py; tb_fm + run_fm_sim.sh compare every sample.
--
-- An OPL-style engine: 18 channels of two operators (a modulator and a
-- carrier), programmed through two OPL2 register banks (bank 0 = channels 0-8,
-- bank 1 = 9-17, the OPL3's layout) -- so the GENMIDI patches in DOOM's WAD
-- (OPL2 register images) load as they are. Per operator: multiplier, KSR,
-- sustain type, vibrato, tremolo (20h-35h), KSL + total level (40h-55h),
-- attack/decay (60h-75h), sustain level/release (80h-95h), waveform 0-3
-- (E0h-F5h); per channel: F-number + block + key-on (A0h-A8h, B0h-B8h),
-- feedback, FM or additive, and OPL3's left (bit 4) / right (bit 5) outputs
-- (C0h-C8h: a channel with neither is silent); globally BDh bits 7/6
-- (tremolo / vibrato depth) and 08h bit 6 (NTS). No rhythm mode, no timers,
-- no 4-operator modes. The phase generator, the envelope (a 10-bit
-- attenuation, ymfm's rate patterns, exponential attack), KSL, tremolo,
-- vibrato and the log-sin/exponent output follow the OPL: the F-number is
-- relative to THIS rate, f = fnum x 48,363 / 2^(20-block).
--
-- One sample a line (go), computed serially: each channel's three registers
-- and feedback word, then each operator's five registers and state word, out
-- of ONE block RAM (512 words: the registers at their OPL addresses, bank x
-- 256 + register; an operator's state at its slot's address 00h-15h, a
-- channel's feedback pair at D0h-D8h -- the CPU's writes to 00h-1Fh and
-- D0h-DFh never reach it); then about ten clocks of arithmetic (the log-sin
-- and exponent tables: one ROM). ~850 clocks a sample of the ~1,050 a line at
-- 51 MHz. The CPU's writes take the RAM's write port first. Its output: the
-- sum of the channels, clamped to 18 bits, times VOL/64, clamped to 16.
--
-- The interface (gpu_aud maps it at registers 14-17):
--   w_stb/w_dat  FMW: bits 16..8 the register (bank = bit 16), 7..0 the data
--   c_stb/c_dat  FMCTL: bits 7..0 the volume (64 = x1), bit 8 = clear: the next
--                sample silences every operator (also after reset)
--   q_stb/q_dat  FMQ: a TIMED write -- bits 16..0 as FMW, bits 31..17 the lines
--                to wait before it, counted from the write before it (or from
--                its arrival in an empty queue). 512 entries (a push into a full
--                queue is dropped). DOOM's sequencer runs ~0.2 s ahead of the
--                music and the notes land on the line they belong to, whatever
--                the frame rate. Lines count only while the mixer is the source.
--   qc_stb/qc_dat FMQS write: bit 0 = flush the queue
--   q_cnt        FMQS read: the queued writes not yet made (0-513)
--   a_stb/a_dat  a queued write made (for the bench)
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gpu_fm is
    port (
        clk    : in  std_logic;
        reset  : in  std_logic;
        w_stb  : in  std_logic;
        w_dat  : in  std_logic_vector(16 downto 0);
        c_stb  : in  std_logic;
        c_dat  : in  std_logic_vector(8 downto 0);
        q_stb  : in  std_logic;
        q_dat  : in  std_logic_vector(31 downto 0);
        qc_stb : in  std_logic;
        qc_dat : in  std_logic;
        q_cnt  : out std_logic_vector(10 downto 0);
        a_stb  : out std_logic;
        a_dat  : out std_logic_vector(16 downto 0);
        go     : in  std_logic;                       -- a line: the next sample
        out_l  : out signed(15 downto 0);
        out_r  : out signed(15 downto 0);
        vol_o  : out std_logic_vector(7 downto 0);
        late_o : out std_logic_vector(15 downto 0));
end gpu_fm;

architecture rtl of gpu_fm is
    -- ------------------------------------------------------------ the tables
    type rom_t is array (0 to 511) of unsigned(11 downto 0);
    function mkrom return rom_t is
        variable t : rom_t;
    begin
        for i in 0 to 255 loop        -- log-sin (a quarter wave, 4.8 attenuation), then 2^x mantissas
            t(i) := to_unsigned(integer(floor(-log2(sin((real(i) + 0.5) * MATH_PI / 512.0)) * 256.0 + 0.5)), 12);
            t(256 + i) := to_unsigned(integer(floor((2.0 ** (real(i) / 256.0) - 1.0) * 1024.0 + 0.5)), 12);
        end loop;
        return t;
    end function;
    constant ROM : rom_t := mkrom;
    attribute syn_romstyle : string;
    signal rom_a : unsigned(8 downto 0) := (others => '0');
    signal rom_q : unsigned(11 downto 0) := (others => '0');
    attribute syn_romstyle of rom_q : signal is "block_rom";
    type i16_t is array (0 to 15) of natural range 0 to 64;
    constant MT     : i16_t := (1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30);
    constant KSLROM : i16_t := (0, 32, 40, 45, 48, 51, 53, 55, 56, 58, 59, 60, 61, 62, 63, 64);
    type i9_t is array (0 to 8) of natural range 0 to 18;
    constant OFFS   : i9_t := (0, 1, 2, 8, 9, 10, 16, 17, 18);
    type pat_t is array (0 to 3) of std_logic_vector(7 downto 0);
    constant LOWPAT : pat_t := ("10101010", "10111010", "11101110", "11111110");
    constant HIPAT  : pat_t := ("00000000", "10001000", "10101010", "11101110");
    constant ST_ATT : unsigned(1 downto 0) := "00"; constant ST_DEC : unsigned(1 downto 0) := "01";
    constant ST_SUS : unsigned(1 downto 0) := "10"; constant ST_REL : unsigned(1 downto 0) := "11";
    -- ------------------------------------------------------------ the RAM
    type ram_t is array (0 to 511) of std_logic_vector(31 downto 0);
    signal mem : ram_t := (others => (others => '0'));
    signal we : std_logic := '0';
    signal wa, ra : unsigned(8 downto 0) := (others => '0');
    signal wd, q : std_logic_vector(31 downto 0) := (others => '0');
    -- ------------------------------------------------------------ the timed queue
    type qram_t is array (0 to 511) of std_logic_vector(31 downto 0);
    signal qmem : qram_t := (others => (others => '0'));
    signal qwe  : std_logic := '0';
    signal qwa, qra : unsigned(8 downto 0) := (others => '0');
    signal qwd, qq : std_logic_vector(31 downto 0) := (others => '0');
    signal qwp, qrp, qwp1, qwp2, qwp3 : unsigned(9 downto 0) := (others => '0');
    signal ql   : unsigned(1 downto 0) := "00";          -- the head's load: 0 idle, 1-2 reading
    signal pend : std_logic := '0';                       -- the head: waiting out its lines
    signal pdelay : unsigned(14 downto 0) := (others => '0');
    signal pw   : std_logic_vector(16 downto 0) := (others => '0');
    signal app  : std_logic := '0';
    signal app_d : std_logic_vector(16 downto 0) := (others => '0');
    -- ------------------------------------------------------------ CPU side
    signal kon, trig : std_logic_vector(31 downto 0) := (others => '0');   -- by bank & channel
    signal am_deep, vib_deep, nts : std_logic := '0';
    signal vol  : unsigned(7 downto 0) := to_unsigned(64, 8);
    signal clr, pending : std_logic := '1';
    signal late : unsigned(15 downto 0) := (others => '0');
    -- ------------------------------------------------------------ the engine
    type e_t is (E_IDLE, E_CH, E_OP, E_X1, E_X2, E_X3, E_X4, E_X5, E_X6, E_X7, E_X8, E_X9, E_X10,
                 E_X11, E_WR, E_FBW, E_CW, E_F1, E_F2, E_F3);
    signal est  : e_t := E_IDLE;
    signal bk   : std_logic := '0';
    signal cc   : unsigned(3 downto 0) := (others => '0');
    signal k    : std_logic := '0';
    signal rc   : unsigned(2 downto 0) := (others => '0');
    signal tmr  : unsigned(15 downto 0) := (others => '0');
    signal am_pos : unsigned(7 downto 0) := (others => '0');
    signal trem : unsigned(4 downto 0) := (others => '0');
    signal ch_a0, ch_b0, ch_c0 : std_logic_vector(7 downto 0) := (others => '0');
    signal fb0, fb1, mout, outv : signed(13 downto 0) := (others => '0');
    signal trg, konq : std_logic := '0';
    signal r20, r40, r60, r80, re0 : std_logic_vector(7 downto 0) := (others => '0');
    signal s_ph, ph0, ph_n : unsigned(18 downto 0) := (others => '0');
    signal s_att, a_t, a_n, etot, kslr_u : unsigned(9 downto 0) := (others => '0');
    signal s_st, st_t : unsigned(1 downto 0) := (others => '0');
    signal fn   : unsigned(10 downto 0) := (others => '0');
    signal rof  : unsigned(3 downto 0) := (others => '0');
    signal kslr : unsigned(8 downto 0) := (others => '0');
    signal ksl9 : unsigned(8 downto 0) := (others => '0');
    signal tot9 : unsigned(9 downto 0) := (others => '0');
    signal mod10 : unsigned(9 downto 0) := (others => '0');
    signal bf   : unsigned(16 downto 0) := (others => '0');
    signal pinc : unsigned(21 downto 0) := (others => '0');
    signal rate_ar, rate : unsigned(5 downto 0) := (others => '0');
    signal inc  : unsigned(3 downto 0) := (others => '0');
    signal ls   : unsigned(11 downto 0) := (others => '0');
    signal sh   : unsigned(4 downto 0) := (others => '0');
    signal mag  : unsigned(12 downto 0) := (others => '0');
    signal wz, wn : std_logic := '0';
    signal chv  : signed(14 downto 0) := (others => '0');
    signal acc_l, acc_r : signed(19 downto 0) := (others => '0');
    signal cl_l, cl_r : signed(17 downto 0) := (others => '0');
    signal pr_l, pr_r : signed(26 downto 0) := (others => '0');
    signal o_l, o_r : signed(15 downto 0) := (others => '0');

    function erate(r : std_logic_vector(3 downto 0); rof : unsigned(3 downto 0)) return unsigned is
        variable t : unsigned(6 downto 0);
    begin
        if r = "0000" then return to_unsigned(0, 6); end if;
        t := resize(unsigned(r) & "00", 7) + rof;
        if t > 63 then return to_unsigned(63, 6); end if;
        return t(5 downto 0);
    end function;

    function eginc(rate : unsigned(5 downto 0); egc : unsigned(15 downto 0)) return unsigned is
        variable rs : integer range 0 to 15;
        variable q  : integer range 0 to 3;
        variable s  : integer range 0 to 15;
        variable x  : unsigned(15 downto 0);
        variable i  : integer range 0 to 7;
    begin
        rs := to_integer(rate(5 downto 2)); q := to_integer(rate(1 downto 0));
        if rs = 0 then return "0000"; end if;
        if rs < 12 then
            s := 11 - rs;
            x := shift_right(egc, s);
            for b in 0 to 10 loop
                if b < s and egc(b) = '1' then return "0000"; end if;
            end loop;
            i := to_integer(x(2 downto 0));
            if LOWPAT(q)(i) = '1' then return "0001"; else return "0000"; end if;
        end if;
        if rs = 15 then return "1000"; end if;
        i := to_integer(egc(2 downto 0));
        case rs is
            when 12     => if HIPAT(q)(i) = '1' then return "0010"; else return "0001"; end if;
            when 13     => if HIPAT(q)(i) = '1' then return "0100"; else return "0010"; end if;
            when others => if HIPAT(q)(i) = '1' then return "1000"; else return "0100"; end if;
        end case;
    end function;

    function clamp(x : signed; b : natural) return signed is
    begin
        if x > 2 ** (b - 1) - 1 then return to_signed(2 ** (b - 1) - 1, b);
        elsif x < -(2 ** (b - 1)) then return to_signed(-(2 ** (b - 1)), b);
        else return resize(x, b); end if;
    end function;
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if we = '1' then mem(to_integer(wa)) <= wd; end if;
            q <= mem(to_integer(ra));
            rom_q <= ROM(to_integer(rom_a));
            if qwe = '1' then qmem(to_integer(qwa)) <= qwd; end if;
            qq <= qmem(to_integer(qra));
        end if;
    end process;

    process (clk)
        variable lo     : unsigned(7 downto 0);
        variable cpu_w  : boolean;
        variable ci     : integer range 0 to 31;
        variable slot   : unsigned(7 downto 0);
        variable fnum   : unsigned(9 downto 0);
        variable blk    : integer range 0 to 7;
        variable fbk    : integer range 0 to 7;
        variable vr     : unsigned(2 downto 0);
        variable t9     : integer range -256 to 256;
        variable fbs, m15 : signed(14 downto 0);
        variable p      : unsigned(9 downto 0);
        variable st     : unsigned(1 downto 0);
        variable a      : unsigned(9 downto 0);
        variable sl10   : unsigned(9 downto 0);
        variable rr     : std_logic_vector(3 downto 0);
        variable a11    : unsigned(14 downto 0);
        variable ts     : unsigned(12 downto 0);
        variable x11    : unsigned(10 downto 0);
        variable x12    : unsigned(11 downto 0);
        variable tri    : unsigned(7 downto 0);
        variable es     : std_logic;                       -- this clock's register write: the CPU's,
        variable ew     : std_logic_vector(16 downto 0);   -- else the queue's when its head is due
    begin
        if rising_edge(clk) then
            we <= '0';
            qwe <= '0';
            app <= '0';
            es := w_stb; ew := w_dat;
            if w_stb = '0' and pend = '1' and pdelay = 0 then
                es := '1'; ew := pw; pend <= '0'; app <= '1'; app_d <= pw;
            end if;
            lo := unsigned(ew(15 downto 8));
            cpu_w := es = '1' and lo >= x"20" and lo(7 downto 4) /= "1101";
            ci := to_integer(unsigned(bk & std_logic_vector(cc)));
            slot := to_unsigned(OFFS(to_integer(cc)), 8);
            if k = '1' then slot := slot + 3; end if;
            fnum := unsigned(ch_b0(1 downto 0)) & unsigned(ch_a0);
            blk := to_integer(unsigned(ch_b0(4 downto 2)));
            fbk := to_integer(unsigned(ch_c0(3 downto 1)));
            if reset = '1' then
                est <= E_IDLE; pending <= '0'; clr <= '1'; late <= (others => '0');
                vol <= to_unsigned(64, 8); o_l <= (others => '0'); o_r <= (others => '0');
                kon <= (others => '0'); trig <= (others => '0');
                qwp <= (others => '0'); qrp <= (others => '0'); qwp1 <= (others => '0');
                qwp2 <= (others => '0'); qwp3 <= (others => '0'); ql <= "00"; pend <= '0';
                am_deep <= '0'; vib_deep <= '0'; nts <= '0';
                tmr <= (others => '0'); am_pos <= (others => '0');
            else
                case est is
                    when E_IDLE =>
                        if pending = '1' then
                            pending <= '0'; bk <= '0'; cc <= (others => '0'); rc <= (others => '0');
                            acc_l <= (others => '0'); acc_r <= (others => '0');
                            if am_pos < 105 then tri := am_pos; else tri := 210 - am_pos; end if;
                            if am_deep = '1' then trem <= resize(tri(7 downto 2), 5);
                            else trem <= resize(tri(7 downto 4), 5); end if;
                            est <= E_CH;
                        end if;
                    when E_CH =>                            -- A0, B0, C0 and the feedback pair
                        rc <= rc + 1;
                        case to_integer(rc) is
                            when 0 => trg <= trig(ci); konq <= kon(ci); trig(ci) <= '0'; k <= '0';
                                      ra <= unsigned(bk & std_logic_vector(unsigned'(x"A0") + cc));
                                      if clr = '1' then est <= E_CW; end if;
                            when 1 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"B0") + cc));
                            when 2 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"C0") + cc)); ch_a0 <= q(7 downto 0);
                            when 3 => ra <= unsigned(std_logic_vector'(bk & x"D" & std_logic_vector(cc))); ch_b0 <= q(7 downto 0);
                            when 4 => ch_c0 <= q(7 downto 0);
                            when others =>
                                fb0 <= signed(q(13 downto 0)); fb1 <= signed(q(27 downto 14));
                                rc <= (others => '0'); est <= E_OP;
                        end case;
                    when E_OP =>                            -- the operator's registers and state
                        rc <= rc + 1;
                        case to_integer(rc) is
                            when 0 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"20") + slot));
                            when 1 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"40") + slot));
                            when 2 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"60") + slot)); r20 <= q(7 downto 0);
                            when 3 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"80") + slot)); r40 <= q(7 downto 0);
                            when 4 => ra <= unsigned(bk & std_logic_vector(unsigned'(x"E0") + slot)); r60 <= q(7 downto 0);
                            when 5 => ra <= unsigned(bk & std_logic_vector(slot)); r80 <= q(7 downto 0);
                            when 6 => re0 <= q(7 downto 0);
                            when others =>
                                s_ph <= unsigned(q(18 downto 0)); s_att <= unsigned(q(28 downto 19));
                                s_st <= unsigned(q(30 downto 29)); est <= E_X1;
                        end case;
                    when E_X1 =>
                        -- vibrato
                        vr := fnum(9 downto 7);
                        if r20(6) = '0' or tmr(11 downto 10) = "00" then vr := "000";
                        elsif tmr(10) = '1' then vr := '0' & vr(2 downto 1); end if;
                        if vib_deep = '0' then vr := '0' & vr(2 downto 1); end if;
                        if tmr(12) = '1' then fn <= resize(fnum, 11) - vr; else fn <= resize(fnum, 11) + vr; end if;
                        -- the key scale: rate offset and level
                        if r20(4) = '1' then
                            if nts = '1' then rof <= unsigned(ch_b0(4 downto 2)) & fnum(8);
                            else rof <= unsigned(ch_b0(4 downto 2)) & fnum(9); end if;
                        else
                            rof <= "00" & unsigned(ch_b0(4 downto 3));
                        end if;
                        t9 := KSLROM(to_integer(fnum(9 downto 6))) * 4 - (8 - blk) * 32;
                        if t9 < 0 then kslr <= (others => '0'); else kslr <= to_unsigned(t9, 9); end if;
                        -- the phase modulation (only its low 10 bits matter)
                        if k = '0' then
                            fbs := resize(fb0, 15) + resize(fb1, 15);
                            m15 := shift_right(fbs, 10 - fbk);
                            if fbk = 0 then mod10 <= (others => '0');
                            else mod10 <= unsigned(std_logic_vector(m15(9 downto 0))); end if;
                        else
                            if ch_c0(0) = '1' then mod10 <= (others => '0');
                            else m15 := shift_right(resize(mout, 15), 1); mod10 <= unsigned(std_logic_vector(m15(9 downto 0))); end if;
                        end if;
                        if trg = '1' then ph0 <= (others => '0'); else ph0 <= s_ph; end if;
                        est <= E_X2;
                    when E_X2 =>
                        bf <= resize(shift_left(resize(fn, 18), blk)(17 downto 1), 17);
                        case r40(7 downto 6) is
                            when "00"   => ksl9 <= (others => '0');
                            when "01"   => ksl9 <= '0' & kslr(8 downto 1);
                            when "10"   => ksl9 <= "00" & kslr(8 downto 2);
                            when others => ksl9 <= kslr;
                        end case;
                        rate_ar <= erate(r60(7 downto 4), rof);
                        p := ph0(18 downto 9) + mod10;
                        if p(8) = '1' then rom_a <= '0' & not p(7 downto 0); else rom_a <= '0' & p(7 downto 0); end if;
                        if (re0(1 downto 0) = "01" and p(9) = '1') or (re0(1 downto 0) = "11" and p(8) = '1') then
                            wz <= '1'; else wz <= '0'; end if;
                        if re0(1 downto 0) = "00" and p(9) = '1' then wn <= '1'; else wn <= '0'; end if;
                        est <= E_X3;
                    when E_X3 =>
                        pinc <= resize(bf * to_unsigned(MT(to_integer(unsigned(r20(3 downto 0)))), 5), 22);
                        st := s_st; a := s_att;
                        if trg = '1' then
                            st := ST_ATT;
                            if rate_ar >= 62 then a := (others => '0'); end if;
                        end if;
                        if konq = '0' and st /= ST_REL then st := ST_REL; end if;
                        if st = ST_ATT and a = 0 then st := ST_DEC; end if;
                        if r80(7 downto 4) = "1111" then sl10 := "1111100000";
                        else sl10 := '0' & unsigned(r80(7 downto 4)) & "00000"; end if;
                        if st = ST_DEC and a >= sl10 then st := ST_SUS; end if;
                        st_t <= st; a_t <= a;
                        if r20(7) = '1' then
                            tot9 <= resize(unsigned(r40(5 downto 0)) & "00", 10) + ksl9 + trem;
                        else
                            tot9 <= resize(unsigned(r40(5 downto 0)) & "00", 10) + ksl9;
                        end if;
                        est <= E_X4;
                    when E_X4 =>
                        ls <= rom_q;
                        case st_t is
                            when "00"   => rr := r60(7 downto 4);
                            when "01"   => rr := r60(3 downto 0);
                            when "10"   => if r20(5) = '1' then rr := "0000"; else rr := r80(3 downto 0); end if;
                            when others => rr := r80(3 downto 0);
                        end case;
                        rate <= erate(rr, rof);
                        est <= E_X5;
                    when E_X5 =>
                        inc <= eginc(rate, tmr);
                        ph_n <= ph0 + pinc(19 downto 1);
                        est <= E_X6;
                    when E_X6 =>
                        if st_t = ST_ATT then
                            if rate < 62 then
                                a11 := resize(a_t, 15) + 1;
                                case inc is
                                    when "0001" => null;
                                    when "0010" => a11 := shift_left(a11, 1);
                                    when "0100" => a11 := shift_left(a11, 2);
                                    when "1000" => a11 := shift_left(a11, 3);
                                    when others => a11 := (others => '0');
                                end case;
                                a11 := a11 + 15;
                                a_n <= a_t - a11(13 downto 4);
                            else
                                a_n <= a_t;
                            end if;
                        else
                            x11 := resize(a_t, 11) + inc;
                            if x11 > 1023 then a_n <= (others => '1'); else a_n <= x11(9 downto 0); end if;
                        end if;
                        est <= E_X7;
                    when E_X7 =>
                        x12 := resize(a_n, 12) + resize(tot9 & '0', 12);
                        if x12 > 1023 then etot <= (others => '1'); else etot <= x12(9 downto 0); end if;
                        est <= E_X8;
                    when E_X8 =>
                        ts := resize(ls, 13) + resize(etot & "00", 13);
                        rom_a <= '1' & not ts(7 downto 0);
                        sh <= ts(12 downto 8);
                        est <= E_X9;
                    when E_X9 =>
                        est <= E_X10;
                    when E_X10 =>
                        if sh >= 13 then mag <= (others => '0');
                        else mag <= shift_right(unsigned'("1" & rom_q(9 downto 0) & "00"), to_integer(sh)); end if;
                        est <= E_X11;
                    when E_X11 =>
                        if wz = '1' then outv <= (others => '0');
                        elsif wn = '1' then outv <= -signed('0' & mag);
                        else outv <= signed('0' & mag); end if;
                        est <= E_WR;
                    when E_WR =>                            -- the operator's state (the CPU's write first)
                        if not cpu_w then
                            we <= '1'; wa <= unsigned(bk & std_logic_vector(slot));
                            wd <= '0' & std_logic_vector(st_t) & std_logic_vector(a_n) & std_logic_vector(ph_n);
                            rc <= (others => '0');
                            if k = '0' then
                                mout <= outv; fb1 <= fb0; fb0 <= outv; k <= '1'; est <= E_OP;
                            else
                                if ch_c0(0) = '1' then chv <= resize(mout, 15) + resize(outv, 15);
                                else chv <= resize(outv, 15); end if;
                                est <= E_FBW;
                            end if;
                        end if;
                    when E_FBW =>                           -- the feedback pair; the sums
                        if not cpu_w then
                            we <= '1'; wa <= unsigned(std_logic_vector'(bk & x"D" & std_logic_vector(cc)));
                            wd <= "0000" & std_logic_vector(fb1) & std_logic_vector(fb0);
                            if ch_c0(4) = '1' then acc_l <= acc_l + chv; end if;
                            if ch_c0(5) = '1' then acc_r <= acc_r + chv; end if;
                            rc <= (others => '0');
                            if cc = 8 then
                                cc <= (others => '0');
                                if bk = '1' then est <= E_F1; else bk <= '1'; est <= E_CH; end if;
                            else
                                cc <= cc + 1; est <= E_CH;
                            end if;
                        end if;
                    when E_CW =>                            -- the clear: both operators released, no feedback
                        if not cpu_w then
                            we <= '1';
                            if rc = 1 then
                                wa <= unsigned(bk & std_logic_vector(slot)); wd <= x"7FF80000";
                                k <= '1'; rc <= "010";
                            elsif rc = 2 then
                                wa <= unsigned(bk & std_logic_vector(slot)); wd <= x"7FF80000";
                                rc <= "011";
                            else
                                fb0 <= (others => '0'); fb1 <= (others => '0'); chv <= (others => '0');
                                ch_c0 <= (others => '0');
                                we <= '0'; est <= E_FBW;
                            end if;
                        end if;
                    when E_F1 =>
                        cl_l <= clamp(acc_l, 18); cl_r <= clamp(acc_r, 18);
                        est <= E_F2;
                    when E_F2 =>
                        pr_l <= resize(cl_l * signed('0' & vol), 27); pr_r <= resize(cl_r * signed('0' & vol), 27);
                        est <= E_F3;
                    when E_F3 =>
                        o_l <= clamp(shift_right(pr_l, 6), 16); o_r <= clamp(shift_right(pr_r, 6), 16);
                        clr <= '0';
                        if tmr(5 downto 0) = "111111" then
                            if am_pos = 209 then am_pos <= (others => '0'); else am_pos <= am_pos + 1; end if;
                        end if;
                        tmr <= tmr + 1;
                        est <= E_IDLE;
                end case;

                -- the queue: pushes, the head's load (three clocks), its lines
                qwp1 <= qwp; qwp2 <= qwp1; qwp3 <= qwp2;      -- "not empty" lags a push (block RAM latency)
                if q_stb = '1' and qwp - qrp /= 512 then
                    qwe <= '1'; qwa <= qwp(8 downto 0); qwd <= q_dat; qwp <= qwp + 1;
                end if;
                case ql is
                    when "00" =>
                        if pend = '0' and qwp3 /= qrp then qra <= qrp(8 downto 0); qrp <= qrp + 1; ql <= "01"; end if;
                    when "01" => ql <= "10";
                    when others =>
                        pend <= '1'; pdelay <= unsigned(qq(31 downto 17)); pw <= qq(16 downto 0); ql <= "00";
                end case;
                if go = '1' and pend = '1' and pdelay /= 0 then pdelay <= pdelay - 1; end if;
                if qc_stb = '1' and qc_dat = '1' then
                    qrp <= qwp; pend <= '0'; ql <= "00";
                end if;

                -- a line: the next sample (a late one starts as soon as the engine is free)
                if go = '1' then
                    if est /= E_IDLE or pending = '1' then
                        if late /= x"FFFF" then late <= late + 1; end if;
                    end if;
                    pending <= '1';
                end if;
                -- the register write (after the engine: its trig/clr settings win)
                if es = '1' then
                    if cpu_w then
                        we <= '1'; wa <= unsigned(ew(16 downto 8)); wd <= x"000000" & ew(7 downto 0);
                    end if;
                    if ew(16 downto 8) = '0' & x"BD" then am_deep <= ew(7); vib_deep <= ew(6); end if;
                    if ew(16 downto 8) = '0' & x"08" then nts <= ew(6); end if;
                    if lo(7 downto 4) = x"B" and lo(3 downto 0) <= 8 then
                        kon(to_integer(unsigned(ew(16) & ew(11 downto 8)))) <= ew(5);
                        if ew(5) = '1' and kon(to_integer(unsigned(ew(16) & ew(11 downto 8)))) = '0' then
                            trig(to_integer(unsigned(ew(16) & ew(11 downto 8)))) <= '1';
                        end if;
                    end if;
                end if;
                if c_stb = '1' then
                    vol <= unsigned(c_dat(7 downto 0));
                    late <= (others => '0');
                    if c_dat(8) = '1' then clr <= '1'; end if;
                end if;
            end if;
        end if;
    end process;

    q_cnt <= std_logic_vector(resize(qwp - qrp, 11) + ("0000000000" & pend) + ("0000000000" & (ql(0) or ql(1))));
    a_stb <= app;
    a_dat <= app_d;
    out_l <= o_l;
    out_r <= o_r;
    vol_o <= std_logic_vector(vol);
    late_o <= std_logic_vector(late);
end rtl;
