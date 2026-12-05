library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- DS3231 real-time-clock probe (Cyclone EP1C12 / Quartus 11.0).
--
-- Standalone bring-up bitstream for the DS3231. It does not involve the Kronos
-- machine at all -- flash it, read the console, flash the real design back.
-- As installed (soldered inside the case, 2026-08-29):
--
--   module 3V3 -> VCC33 tapped at P15 pin 8 (solder side)
--   module GND -> P15 pin 1
--   module SDA -> P9 pin 8 = FPGA 11   open-drain
--   module SCL -> P9 pin 9 = FPGA 8    open-drain
--
-- FPGA 12 (rtc_pwr) is a leftover from the breadboard arrangement where an FPGA
-- pin was the supply. It is still driven high and is now simply unconnected;
-- harmless, and it costs nothing to leave in place.
--
-- Reports at 57600 8N1 on the console DB9 (FPGA 3 = 1# DB9 pin 2) -- the same
-- port and rate the OS console uses, so an existing terminal setup just works:
--
--   RTC probe  pwr=P12 scl=P8 sda=P11
--   idle scl=1 sda=1
--   ack=1 regs 07 34 21 05 29 08 26 00 ... 08 00 18 40
--   time 21:34:07 date 29/08/26 temp +24.25C osf=0
--
-- The last two lines repeat once a second, so watching the seconds advance is
-- the liveness test. Read them in order -- each line only means something if
-- the one before it was right:
--
--   idle scl=1 sda=1  the module is powered and its 4k7 pull-ups are pulling
--                     the bus up. If either reads 0 with both lines released,
--                     stop: it is wiring or the 3V3 tap, not I2C.
--   ack=1             something answered at address 0x68.
--   time/temp         the oscillator runs and the registers are sane. The
--                     DS3231's registers are BCD, so printing them as HEX
--                     displays the decimal digits directly.
--   osf=1             the oscillator HAS stopped at some point (normal on a
--                     module that has never had its time set); clear it after
--                     setting the clock.
--
-- DIP switch 1 (FPGA 53) ON = STRESS mode: SCL and SDA are held low forever so
-- the 3V3 pin can be metered under worst-case load. Only interesting when the
-- module is fed from an FPGA pin; on the VCC33 rail there is nothing to prove.
--
-- DIP switch 2 (FPGA 54) OFF -> ON = SET the clock from the SET_* generics and
-- clear OSF. The MOVE is the trigger, not power-on. The reading that follows
-- prints what was actually stored, so the set verifies itself.

entity rtc_probe is
    generic (
        -- Overridden by the testbench to keep simulation runs short.
        -- PERIOD_CLKS must be >= SETTLE_CLKS (it bounds the shared delay counter).
        BAUD_DIV    : integer := 373;                   -- 21.47727 MHz / 57600
        QTR         : integer := 54;                    -- 2.5 us quarter-bit -> ~99 kHz
        SETTLE_CLKS : integer := 21477270 / 4;          -- 250 ms supply settle
        PERIOD_CLKS : integer := 21477270;              -- 1 s between readings
        -- The time written when DIP switch 2 is moved OFF -> ON. The MOVE is
        -- the trigger, not power-on, so set these to a round time a few minutes
        -- ahead and flip the switch as that second arrives: the clock lands
        -- within about a second with no console parsing anywhere.
        -- (The schematic annotates the block "DIP ON=0": ON shorts the pin to
        -- ground, OFF leaves it on the weak pull-up. So ON = '0' = trigger.)
        -- Leave switch 2 OFF afterwards: with it ON, every power-on repeats the
        -- write and restores this now-stale time.
        SET_YEAR    : integer := 16;                    -- 2 digits, 00..99
        SET_MON     : integer := 9;
        SET_DAY     : integer := 5;
        SET_HOUR    : integer := 22;                    -- 24-hour
        SET_MIN     : integer := 18;
        SET_SEC     : integer := 0);
    port (
        clk      : in    std_logic;                     -- PIN_28, 21.47727 MHz
        rst_n    : in    std_logic;                     -- PIN_153 (FN+R)
        stress_n : in    std_logic;                     -- PIN_53, DIP switch 1, ON = '0'
        set_n    : in    std_logic;                     -- PIN_54, DIP switch 2, OFF->ON = SET
        led      : out   std_logic_vector(8 downto 0);
        uart_txd : out   std_logic;                     -- PIN_3
        rtc_pwr  : out   std_logic;                     -- PIN_12
        rtc_scl  : inout std_logic;                     -- PIN_8
        rtc_sda  : inout std_logic                      -- PIN_11
    );
end rtc_probe;

architecture rtl of rtc_probe is

    constant NREG     : integer := 19;                  -- registers 0x00 .. 0x12
    constant ADDR_W   : std_logic_vector(7 downto 0) := X"D0";   -- 0x68 << 1 | W
    constant ADDR_R   : std_logic_vector(7 downto 0) := X"D1";   -- 0x68 << 1 | R

    constant CRC : character := character'val(13);
    constant LFC : character := character'val(10);

    constant BANNER  : string := CRC & LFC & "RTC probe  pwr=P12 scl=P8 sda=P11" & CRC & LFC;
    constant IDLEMSG : string := "idle scl=0 sda=0" & CRC & LFC;
    constant STRMSG  : string := "STRESS: SCL+SDA held low -- meter 3V3 now" & CRC & LFC;
    --                            0    5  8  11 13    19 22 25 28    33  37 40   45
    constant REPMSG  : string := "time 00:00:00 date 00/00/00 temp +00.00C osf=0" & CRC & LFC;

    constant REG_BASE : integer := 10;                              -- "ack=x regs"
    constant REP_BASE : integer := REG_BASE + 3 * NREG + 2;         -- past the hex dump + CRLF

    type buf_t  is array (0 to 119) of std_logic_vector(7 downto 0);
    type regs_t is array (0 to NREG - 1) of std_logic_vector(7 downto 0);

    function ch (c : character) return std_logic_vector is
    begin
        return conv_std_logic_vector(character'pos(c), 8);
    end;

    function hx (v : std_logic_vector(3 downto 0)) return std_logic_vector is
    begin
        if conv_integer(v) < 10 then
            return conv_std_logic_vector(48 + conv_integer(v), 8);   -- '0'..'9'
        else
            return conv_std_logic_vector(55 + conv_integer(v), 8);   -- 'A'..'F'
        end if;
    end;

    function dg (n : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(48 + n, 8);
    end;

    -- The DS3231 stores everything as BCD, so the generics convert on the way in.
    function bcd (n : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector((n / 10) * 16 + (n mod 10), 8);
    end;

    type setbuf_t is array (0 to 6) of std_logic_vector(7 downto 0);
    -- registers 0x00..0x06: sec, min, hour, day-of-week, date, month, year
    constant SETVALS : setbuf_t := (bcd(SET_SEC), bcd(SET_MIN), bcd(SET_HOUR),
                                    X"01", bcd(SET_DAY), bcd(SET_MON), bcd(SET_YEAR));

    function bit_ch (b : std_logic) return std_logic_vector is
    begin
        if b = '1' then return ch('1'); else return ch('0'); end if;
    end;

    -- ---------------------------------------------------------------- UART TX
    signal tx_sh   : std_logic_vector(9 downto 0) := (others => '1');
    signal tx_bits : integer range 0 to 10 := 0;
    signal tx_bcnt : integer range 0 to BAUD_DIV - 1 := 0;
    signal tx_dat  : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_stb  : std_logic := '0';

    -- ------------------------------------------------------- I2C byte engine
    -- One op per `bgo` pulse; the caller waits for `bbusy` to fall. SDA/SCL are
    -- never driven high -- `*_lo` asserted means drive low, deasserted means
    -- release and let the module's 4k7 pull it up.
    type   bop_t is (OP_START, OP_STOP, OP_WR, OP_RD);
    signal bop    : bop_t := OP_START;
    signal bgo    : std_logic := '0';
    signal bbusy  : std_logic := '0';
    signal bwd    : std_logic_vector(7 downto 0) := (others => '0');
    signal brd    : std_logic_vector(7 downto 0) := (others => '0');
    signal back_o : std_logic := '0';                   -- ack we send after a read
    signal back_i : std_logic := '0';                   -- ack we got after a write
    signal qc     : integer range 0 to QTR - 1 := 0;
    signal qph    : integer range 0 to 3 := 0;
    signal bidx   : integer range 0 to 8 := 0;
    signal sda_lo : std_logic := '0';
    signal scl_lo : std_logic := '0';
    signal sda_s  : std_logic_vector(2 downto 0) := (others => '1');
    signal scl_s  : std_logic_vector(2 downto 0) := (others => '1');

    -- --------------------------------------------------------- main sequencer
    type st_t is (S_SETTLE, S_BANNER, S_SAMPLE, S_IDLE_LINE, S_STRESS, S_HOLD,
                  S_WAIT, S_SET, S_RD, S_FORMAT, S_EMIT);
    signal st       : st_t := S_SETTLE;
    signal ret      : st_t := S_SAMPLE;
    signal dly      : integer range 0 to PERIOD_CLKS := 0;
    signal step     : integer range 0 to 31 := 0;
    signal set_s    : std_logic_vector(2 downto 0) := (others => '1');
    signal set_req  : std_logic := '0';
    signal si       : integer range 0 to 7 := 0;
    signal regs     : regs_t := (others => (others => '0'));
    signal ri       : integer range 0 to NREG := 0;
    signal obuf     : buf_t;
    signal olen     : integer range 0 to 120 := 0;
    signal oi       : integer range 0 to 120 := 0;
    signal addr_ack : std_logic := '0';
    signal idle_sda : std_logic := '0';
    signal idle_scl : std_logic := '0';
    signal stress   : std_logic := '0';
    signal hb       : std_logic_vector(23 downto 0) := (others => '0');

begin

    rtc_pwr <= '1';                                     -- the supply, always on
    rtc_sda <= '0' when (sda_lo = '1' or stress = '1') else 'Z';
    rtc_scl <= '0' when (scl_lo = '1' or stress = '1') else 'Z';

    uart_txd <= tx_sh(0) when tx_bits /= 0 else '1';

    led(0) <= hb(22);                                   -- heartbeat
    led(1) <= idle_sda;                                 -- bus pulled up (supply OK)
    led(2) <= idle_scl;
    led(3) <= addr_ack;                                 -- something at 0x68
    led(4) <= regs(15)(7);                              -- OSF, register 0x0F bit 7
    led(5) <= stress;
    led(8 downto 6) <= (others => '0');

    -- ------------------------------------------------------------------------
    uart : process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                tx_bits <= 0; tx_bcnt <= 0; tx_sh <= (others => '1');
            elsif tx_bits = 0 then
                if tx_stb = '1' then
                    tx_sh   <= '1' & tx_dat & '0';      -- stop | data | start
                    tx_bits <= 10;
                    tx_bcnt <= 0;
                end if;
            elsif tx_bcnt = BAUD_DIV - 1 then
                tx_bcnt <= 0;
                tx_sh   <= '1' & tx_sh(9 downto 1);
                tx_bits <= tx_bits - 1;
            else
                tx_bcnt <= tx_bcnt + 1;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------------------
    -- Four quarter-phases per bit: q0 sets SDA with SCL low, q1 releases SCL,
    -- q2 is the high half (where the bus is sampled), q3 pulls SCL back down.
    i2c : process (clk)
    begin
        if rising_edge(clk) then
            sda_s <= sda_s(1 downto 0) & (rtc_sda and '1');   -- `and '1'` folds
            scl_s <= scl_s(1 downto 0) & (rtc_scl and '1');   -- H/L to 1/0
            if rst_n = '0' then
                bbusy <= '0'; qc <= 0; qph <= 0; bidx <= 0;
                sda_lo <= '0'; scl_lo <= '0';
            elsif bbusy = '0' then
                if bgo = '1' then
                    bbusy <= '1'; qc <= 0; qph <= 0; bidx <= 0;
                end if;
            elsif qc /= QTR - 1 then
                qc <= qc + 1;
            else
                qc <= 0;
                case bop is

                    when OP_START =>                    -- SDA falls while SCL high
                        case qph is
                            when 0      => sda_lo <= '0'; scl_lo <= '0'; qph <= 1;
                            when 1      => sda_lo <= '1';                qph <= 2;
                            when 2      =>                               qph <= 3;
                            when others => scl_lo <= '1'; bbusy <= '0';
                        end case;

                    when OP_STOP =>                     -- SDA rises while SCL high
                        case qph is
                            when 0      => sda_lo <= '1'; scl_lo <= '1'; qph <= 1;
                            when 1      => scl_lo <= '0';                qph <= 2;
                            when 2      => sda_lo <= '0';                qph <= 3;
                            when others => bbusy <= '0';
                        end case;

                    when OP_WR =>                       -- 8 data bits then read ACK
                        case qph is
                            when 0 =>
                                scl_lo <= '1';
                                if bidx < 8 then
                                    sda_lo <= not bwd(7 - bidx);
                                else
                                    sda_lo <= '0';      -- release for the ACK slot
                                end if;
                                qph <= 1;
                            when 1 =>
                                scl_lo <= '0'; qph <= 2;
                            when 2 =>
                                if bidx = 8 then back_i <= not sda_s(2); end if;
                                qph <= 3;
                            when others =>
                                scl_lo <= '1';
                                if bidx = 8 then bbusy <= '0';
                                else bidx <= bidx + 1; qph <= 0; end if;
                        end case;

                    when OP_RD =>                       -- 8 data bits then send ACK
                        case qph is
                            when 0 =>
                                scl_lo <= '1';
                                if bidx < 8 then sda_lo <= '0';   -- release to read
                                else sda_lo <= back_o; end if;    -- '1' = drive low = ACK
                                qph <= 1;
                            when 1 =>
                                scl_lo <= '0'; qph <= 2;
                            when 2 =>
                                if bidx < 8 then
                                    brd <= brd(6 downto 0) & sda_s(2);
                                end if;
                                qph <= 3;
                            when others =>
                                scl_lo <= '1';
                                if bidx = 8 then bbusy <= '0';
                                else bidx <= bidx + 1; qph <= 0; end if;
                        end case;

                end case;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------------------
    seq : process (clk)
        variable tmag : integer range 0 to 255;
    begin
        if rising_edge(clk) then
            hb     <= hb + 1;
            tx_stb <= '0';
            bgo    <= '0';

            -- Switch 2 going OFF -> ON (1 -> 0) requests one clock set.
            set_s <= set_s(1 downto 0) & set_n;
            if set_s(2) = '1' and set_s(1) = '0' then set_req <= '1'; end if;

            if rst_n = '0' then
                st <= S_SETTLE; dly <= 0; step <= 0; ri <= 0; oi <= 0;
                addr_ack <= '0'; stress <= '0'; set_req <= '0';
            else
                case st is

                    -- Let the module's supply come up before touching the bus.
                    when S_SETTLE =>
                        if dly = SETTLE_CLKS then dly <= 0; st <= S_BANNER;
                        else dly <= dly + 1; end if;

                    when S_BANNER =>
                        for i in BANNER'range loop
                            obuf(i - 1) <= ch(BANNER(i));
                        end loop;
                        olen <= BANNER'length; oi <= 0;
                        ret  <= S_SAMPLE; st <= S_EMIT;

                    -- Both lines are released here, so this reads the bus as the
                    -- module's own pull-ups leave it.
                    when S_SAMPLE =>
                        idle_sda <= sda_s(2);
                        idle_scl <= scl_s(2);
                        st <= S_IDLE_LINE;

                    when S_IDLE_LINE =>
                        for i in IDLEMSG'range loop
                            obuf(i - 1) <= ch(IDLEMSG(i));
                        end loop;
                        obuf(9)  <= bit_ch(idle_scl);
                        obuf(15) <= bit_ch(idle_sda);
                        olen <= IDLEMSG'length; oi <= 0;
                        if stress_n = '0' then ret <= S_STRESS;
                        else ret <= S_WAIT; end if;
                        st <= S_EMIT;

                    when S_STRESS =>
                        for i in STRMSG'range loop
                            obuf(i - 1) <= ch(STRMSG(i));
                        end loop;
                        olen <= STRMSG'length; oi <= 0;
                        ret  <= S_HOLD; st <= S_EMIT;

                    when S_HOLD =>
                        stress <= '1';                  -- both lines low, forever

                    when S_WAIT =>
                        if set_req = '1' then
                            set_req <= '0'; dly <= 0; step <= 0; si <= 0;
                            st <= S_SET;
                        elsif dly = PERIOD_CLKS - 1 then
                            dly <= 0; step <= 0; ri <= 0; st <= S_RD;
                        else
                            dly <= dly + 1;
                        end if;

                    -- Write 0x00..0x06 from the generics, then zero the status
                    -- register, which clears OSF. The read that follows prints
                    -- the result, so the set is self-verifying.
                    when S_SET =>
                        if bbusy = '0' and bgo = '0' then
                            case step is
                                when 0 => bop <= OP_START; bgo <= '1'; step <= 1;
                                when 1 => bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 2;
                                when 2 => bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 3;
                                when 3 =>
                                    if si = 7 then
                                        bop <= OP_STOP; bgo <= '1'; step <= 4;
                                    else
                                        bop <= OP_WR; bwd <= SETVALS(si);
                                        si <= si + 1; bgo <= '1';
                                    end if;
                                when 4 => bop <= OP_START; bgo <= '1'; step <= 5;
                                when 5 => bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 6;
                                when 6 => bop <= OP_WR; bwd <= X"0F"; bgo <= '1'; step <= 7;
                                when 7 => bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 8;
                                when 8 => bop <= OP_STOP; bgo <= '1'; step <= 9;
                                when others =>
                                    step <= 0; ri <= 0; st <= S_RD;
                            end case;
                        end if;

                    -- START, D0, 00, restart, D1, read 19 bytes, STOP.
                    when S_RD =>
                        if bbusy = '0' and bgo = '0' then
                            case step is
                                when 0 =>
                                    bop <= OP_START; bgo <= '1'; step <= 1;
                                when 1 =>
                                    bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 2;
                                when 2 =>
                                    addr_ack <= back_i;
                                    if back_i = '0' then        -- nobody home
                                        bop <= OP_STOP; bgo <= '1'; step <= 6;
                                    else
                                        bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 3;
                                    end if;
                                when 3 =>
                                    bop <= OP_START; bgo <= '1'; step <= 4;
                                when 4 =>
                                    bop <= OP_WR; bwd <= ADDR_R; bgo <= '1'; step <= 5;
                                when 5 =>
                                    if ri = NREG then
                                        bop <= OP_STOP; bgo <= '1'; step <= 6;
                                    else
                                        bop <= OP_RD;
                                        if ri = NREG - 1 then back_o <= '0';  -- NACK the last
                                        else back_o <= '1'; end if;
                                        bgo <= '1'; step <= 7;
                                    end if;
                                when 7 =>
                                    regs(ri) <= brd; ri <= ri + 1; step <= 5;
                                when others =>
                                    st <= S_FORMAT;
                            end case;
                        end if;

                    when S_FORMAT =>
                        obuf(0) <= ch('a'); obuf(1) <= ch('c'); obuf(2) <= ch('k');
                        obuf(3) <= ch('='); obuf(4) <= bit_ch(addr_ack);
                        obuf(5) <= ch(' '); obuf(6) <= ch('r'); obuf(7) <= ch('e');
                        obuf(8) <= ch('g'); obuf(9) <= ch('s');
                        for i in 0 to NREG - 1 loop
                            obuf(REG_BASE + i * 3)     <= ch(' ');
                            obuf(REG_BASE + i * 3 + 1) <= hx(regs(i)(7 downto 4));
                            obuf(REG_BASE + i * 3 + 2) <= hx(regs(i)(3 downto 0));
                        end loop;
                        obuf(REG_BASE + NREG * 3)     <= ch(CRC);
                        obuf(REG_BASE + NREG * 3 + 1) <= ch(LFC);

                        for i in REPMSG'range loop
                            obuf(REP_BASE + i - 1) <= ch(REPMSG(i));
                        end loop;
                        -- BCD registers printed as hex ARE the decimal digits.
                        obuf(REP_BASE +  5) <= hx("00" & regs(2)(5 downto 4)); -- hours, 24h
                        obuf(REP_BASE +  6) <= hx(regs(2)(3 downto 0));
                        obuf(REP_BASE +  8) <= hx(regs(1)(7 downto 4));        -- minutes
                        obuf(REP_BASE +  9) <= hx(regs(1)(3 downto 0));
                        obuf(REP_BASE + 11) <= hx(regs(0)(7 downto 4));        -- seconds
                        obuf(REP_BASE + 12) <= hx(regs(0)(3 downto 0));
                        obuf(REP_BASE + 19) <= hx(regs(4)(7 downto 4));        -- day of month
                        obuf(REP_BASE + 20) <= hx(regs(4)(3 downto 0));
                        obuf(REP_BASE + 22) <= hx("000" & regs(5)(4));         -- month, no century
                        obuf(REP_BASE + 23) <= hx(regs(5)(3 downto 0));
                        obuf(REP_BASE + 25) <= hx(regs(6)(7 downto 4));        -- year
                        obuf(REP_BASE + 26) <= hx(regs(6)(3 downto 0));

                        if regs(17)(7) = '1' then       -- temperature, 0x11 signed
                            tmag := 256 - conv_integer(regs(17));
                            obuf(REP_BASE + 33) <= ch('-');
                        else
                            tmag := conv_integer(regs(17));
                            obuf(REP_BASE + 33) <= ch('+');
                        end if;
                        if tmag > 99 then tmag := 99; end if;
                        obuf(REP_BASE + 34) <= dg(tmag / 10);
                        obuf(REP_BASE + 35) <= dg(tmag mod 10);
                        case regs(18)(7 downto 6) is    -- 0x12, quarter degrees
                            when "00" => obuf(REP_BASE + 37) <= ch('0');
                                         obuf(REP_BASE + 38) <= ch('0');
                            when "01" => obuf(REP_BASE + 37) <= ch('2');
                                         obuf(REP_BASE + 38) <= ch('5');
                            when "10" => obuf(REP_BASE + 37) <= ch('5');
                                         obuf(REP_BASE + 38) <= ch('0');
                            when others => obuf(REP_BASE + 37) <= ch('7');
                                           obuf(REP_BASE + 38) <= ch('5');
                        end case;
                        obuf(REP_BASE + 45) <= bit_ch(regs(15)(7));            -- OSF

                        olen <= REP_BASE + REPMSG'length; oi <= 0;
                        ret  <= S_WAIT; st <= S_EMIT;

                    when S_EMIT =>
                        if oi = olen then
                            st <= ret;
                        elsif tx_bits = 0 and tx_stb = '0' then
                            tx_dat <= obuf(oi);
                            tx_stb <= '1';
                            oi     <= oi + 1;
                        end if;

                end case;
            end if;
        end if;
    end process;

end rtl;
