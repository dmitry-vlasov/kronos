library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- DS3231 poller for the OneChipBook (Cyclone EP1C12 / Quartus 11.0).
--
-- Reads registers 0x00..0x06 once a second over bit-banged I2C at ~100 kHz and
-- presents the calendar as plain integers for sd_disk_controller's io2 gettime.
-- The I2C engine is the one proven on this hardware by src/rtc_probe.vhdl.
--
-- Installed wiring (doc/ONECHIPBOOK_PINOUT.md): SCL = FPGA 8, SDA = FPGA 11,
-- module powered from VCC33 tapped at P15. Open-drain throughout -- the module
-- carries its own 4k7 pull-ups, so these lines are driven low or released,
-- never driven high.
--
-- `valid` is the load-bearing output. It is asserted only when the device
-- ACKed AND every field decodes to a legal date in YEAR_MIN..YEAR_MAX. The
-- caller MUST fall back to fixed constants when it is low, because XD.m does
--     time := tim.pack(y,m,d,hr,mn,sc); tim.set_time(time)
-- on EVERY disk operation, and pack() returns -1 for a date it dislikes --
-- which set_time then plants at the 1986 epoch. That is exactly the bug this
-- module exists to fix, so it must not be able to cause it.
--
-- YEAR_MAX is 2017 because the shipped Time rejects anything later -- and that
-- limit is NOT arbitrary: the shipped Time.m has LAST_YEAR = FIRST_YEAR+31
-- because it holds leap years in a 32-bit BITSET, guarded by
-- ASSERT((y-FIRST_YEAR) IN {0..31}). Lifting it needs the REWRITTEN Time (real
-- leap arithmetic) and everything recompiled with it, because every .cod
-- records the definition timestamp it was built against. So the RTC is kept ten
-- years behind, which is exact and good until 2027-12-31. When a coherent world
-- with the new Time lands: raise YEAR_MAX here and move the RTC forward ten
-- years. There is deliberately no year fudge in this file.
--
-- SETTING THE CLOCK. Pulse set_stb for one cycle with set_* valid and this
-- writes registers 0x00..0x06 then zeroes the status register (clearing the
-- oscillator-stop flag) -- the sequence src/rtc_probe.vhdl uses, proven on this
-- hardware -- and re-reads, so the outputs confirm the result themselves. The
-- point is that the MACHINE sets its own clock (os_util/rtcset.m) instead of
-- needing a bring-up bitstream and a DIP switch. Leave set_* unconnected and
-- this module is read-only exactly as before.

entity i2c_rtc is
    generic (
        QTR       : integer := 54;                      -- 2.5 us quarter-bit
        POLL_CLKS : integer := 21477270;                -- 1 s between polls
        YEAR_MIN  : integer := 1986;                    -- Time.m FIRST_YEAR
        YEAR_MAX  : integer := 2017);                   -- shipped Time.cod limit
    port (
        clk    : in    std_logic;
        reset  : in    std_logic;
        scl    : inout std_logic;                       -- FPGA 8
        sda    : inout std_logic;                       -- FPGA 11
        year   : out   integer range 0 to 4095;
        month  : out   integer range 0 to 15;
        day    : out   integer range 0 to 31;
        hour   : out   integer range 0 to 31;
        minute : out   integer range 0 to 63;
        second : out   integer range 0 to 63;
        valid  : out   std_logic;
        -- ---- setting the clock (all optional; defaults = read-only) --------
        -- One set_stb cycle latches set_* and queues the write.
        --
        -- These are BCD BYTES, exactly as the DS3231 stores them, and the year
        -- is the two-digit one (0x26 = 2026) because that is what register 6
        -- holds. Taking plain integers and converting here cost 924 LE and blew
        -- the system clock's timing by 14 ns -- six `n/10` and `n mod 10` are
        -- six dividers. The OS is doing arithmetic anyway, so it converts:
        -- see os_util/rtcset.m, which also range-checks. Garbage in is written
        -- verbatim, and the read-back then drops `valid`, which is the safe
        -- failure: the caller keeps its fallback date.
        set_stb   : in  std_logic := '0';
        set_year  : in  std_logic_vector(7 downto 0) := X"16";
        set_month : in  std_logic_vector(7 downto 0) := X"01";
        set_day   : in  std_logic_vector(7 downto 0) := X"01";
        set_hour  : in  std_logic_vector(7 downto 0) := X"00";
        set_min   : in  std_logic_vector(7 downto 0) := X"00";
        set_sec   : in  std_logic_vector(7 downto 0) := X"00";
        set_busy  : out std_logic);
end i2c_rtc;

architecture rtl of i2c_rtc is

    constant NREG   : integer := 7;                     -- 0x00 .. 0x06
    constant ADDR_W : std_logic_vector(7 downto 0) := X"D0";
    constant ADDR_R : std_logic_vector(7 downto 0) := X"D1";

    type regs_t is array (0 to NREG - 1) of std_logic_vector(7 downto 0);

    -- The DS3231 stores BCD; every field needs converting before it is judged.
    function b2i (v : std_logic_vector(7 downto 0)) return integer is
    begin
        return conv_integer(v(7 downto 4)) * 10 + conv_integer(v(3 downto 0));
    end;

    type   bop_t is (OP_START, OP_STOP, OP_WR, OP_RD);
    signal bop    : bop_t := OP_START;
    signal bgo    : std_logic := '0';
    signal bbusy  : std_logic := '0';
    signal bwd    : std_logic_vector(7 downto 0) := (others => '0');
    signal brd    : std_logic_vector(7 downto 0) := (others => '0');
    signal back_o : std_logic := '0';
    signal back_i : std_logic := '0';
    signal qc     : integer range 0 to QTR - 1 := 0;
    signal qph    : integer range 0 to 3 := 0;
    signal bidx   : integer range 0 to 8 := 0;
    signal sda_lo : std_logic := '0';
    signal scl_lo : std_logic := '0';
    signal sda_s  : std_logic_vector(2 downto 0) := (others => '1');

    -- The seven registers to write, latched when set_stb fires so the caller
    -- may change its inputs immediately afterwards.
    signal setv : regs_t := (others => (others => '0'));
    signal pend : std_logic := '0';
    signal si   : integer range 0 to NREG := 0;

    type st_t is (S_WAIT, S_RD, S_DECODE, S_WR);
    signal st   : st_t := S_WAIT;
    signal dly  : integer range 0 to POLL_CLKS := 0;
    signal step : integer range 0 to 15 := 0;
    signal ri   : integer range 0 to NREG := 0;
    signal regs : regs_t := (others => (others => '0'));

begin

    set_busy <= '1' when (pend = '1' or st = S_WR) else '0';

    sda <= '0' when sda_lo = '1' else 'Z';
    scl <= '0' when scl_lo = '1' else 'Z';

    -- ------------------------------------------------------------------------
    -- Bit engine: q0 sets SDA with SCL low, q1 releases SCL, q2 is the high half
    -- (where the bus is sampled), q3 pulls SCL back down.
    i2c : process (clk)
    begin
        if rising_edge(clk) then
            sda_s <= sda_s(1 downto 0) & (sda and '1');   -- folds H/L to 1/0
            if reset = '1' then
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
                    when OP_START =>
                        case qph is
                            when 0      => sda_lo <= '0'; scl_lo <= '0'; qph <= 1;
                            when 1      => sda_lo <= '1';                qph <= 2;
                            when 2      =>                               qph <= 3;
                            when others => scl_lo <= '1'; bbusy <= '0';
                        end case;
                    when OP_STOP =>
                        case qph is
                            when 0      => sda_lo <= '1'; scl_lo <= '1'; qph <= 1;
                            when 1      => scl_lo <= '0';                qph <= 2;
                            when 2      => sda_lo <= '0';                qph <= 3;
                            when others => bbusy <= '0';
                        end case;
                    when OP_WR =>
                        case qph is
                            when 0 =>
                                scl_lo <= '1';
                                if bidx < 8 then sda_lo <= not bwd(7 - bidx);
                                else sda_lo <= '0'; end if;     -- release for ACK
                                qph <= 1;
                            when 1 => scl_lo <= '0'; qph <= 2;
                            when 2 =>
                                if bidx = 8 then back_i <= not sda_s(2); end if;
                                qph <= 3;
                            when others =>
                                scl_lo <= '1';
                                if bidx = 8 then bbusy <= '0';
                                else bidx <= bidx + 1; qph <= 0; end if;
                        end case;
                    when OP_RD =>
                        case qph is
                            when 0 =>
                                scl_lo <= '1';
                                if bidx < 8 then sda_lo <= '0';
                                else sda_lo <= back_o; end if;  -- '1' = drive low = ACK
                                qph <= 1;
                            when 1 => scl_lo <= '0'; qph <= 2;
                            when 2 =>
                                if bidx < 8 then brd <= brd(6 downto 0) & sda_s(2); end if;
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
        variable y, mo, d, h, mi, se : integer;
    begin
        if rising_edge(clk) then
            bgo <= '0';
            if reset = '1' then
                st <= S_WAIT; dly <= 0; step <= 0; ri <= 0;
                valid <= '0'; pend <= '0'; si <= 0;
                year <= 0; month <= 1; day <= 1; hour <= 0; minute <= 0; second <= 0;
            else
                -- Latch a set request whenever one arrives; it is performed at
                -- the next poll boundary, so it can never cut into a transfer.
                if set_stb = '1' then
                    setv(0) <= set_sec;
                    setv(1) <= set_min;
                    setv(2) <= set_hour;
                    setv(3) <= X"01";           -- day-of-week: unused here
                    setv(4) <= set_day;
                    setv(5) <= set_month;
                    setv(6) <= set_year;        -- two digits, as register 6 holds
                    pend <= '1';
                end if;
                case st is

                    when S_WAIT =>
                        if pend = '1' then
                            dly <= 0; step <= 0; si <= 0; st <= S_WR;
                        elsif dly = POLL_CLKS - 1 then
                            dly <= 0; step <= 0; ri <= 0; st <= S_RD;
                        else
                            dly <= dly + 1;
                        end if;

                    -- START, D0, 00, the seven registers, STOP; then START, D0,
                    -- 0F, 00, STOP to zero the status register, which clears the
                    -- oscillator-stop flag. Straight from rtc_probe's S_SET.
                    -- Falls into S_RD, so the new time is read straight back and
                    -- the outputs report what the chip actually took.
                    when S_WR =>
                        if bbusy = '0' and bgo = '0' then
                            case step is
                                when 0 => bop <= OP_START; bgo <= '1'; step <= 1;
                                when 1 => bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 2;
                                when 2 => bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 3;
                                when 3 =>
                                    if si = NREG then
                                        bop <= OP_STOP; bgo <= '1'; step <= 4;
                                    else
                                        bop <= OP_WR; bwd <= setv(si);
                                        si <= si + 1; bgo <= '1';
                                    end if;
                                when 4 => bop <= OP_START; bgo <= '1'; step <= 5;
                                when 5 => bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 6;
                                when 6 => bop <= OP_WR; bwd <= X"0F"; bgo <= '1'; step <= 7;
                                when 7 => bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 8;
                                when 8 => bop <= OP_STOP; bgo <= '1'; step <= 9;
                                when others =>
                                    pend <= '0'; step <= 0; ri <= 0; st <= S_RD;
                            end case;
                        end if;

                    -- START, D0, 00, restart, D1, read 7 bytes, STOP.
                    when S_RD =>
                        if bbusy = '0' and bgo = '0' then
                            case step is
                                when 0 => bop <= OP_START; bgo <= '1'; step <= 1;
                                when 1 => bop <= OP_WR; bwd <= ADDR_W; bgo <= '1'; step <= 2;
                                when 2 =>
                                    if back_i = '0' then            -- nobody answered
                                        valid <= '0';
                                        bop <= OP_STOP; bgo <= '1'; step <= 6;
                                    else
                                        bop <= OP_WR; bwd <= X"00"; bgo <= '1'; step <= 3;
                                    end if;
                                when 3 => bop <= OP_START; bgo <= '1'; step <= 4;
                                when 4 => bop <= OP_WR; bwd <= ADDR_R; bgo <= '1'; step <= 5;
                                when 5 =>
                                    if ri = NREG then
                                        bop <= OP_STOP; bgo <= '1'; step <= 7;
                                    else
                                        bop <= OP_RD;
                                        if ri = NREG - 1 then back_o <= '0';  -- NACK the last
                                        else back_o <= '1'; end if;
                                        bgo <= '1'; step <= 8;
                                    end if;
                                when 8 => regs(ri) <= brd; ri <= ri + 1; step <= 5;
                                when 7 => st <= S_DECODE;
                                when others => st <= S_WAIT;         -- step 6: no device
                            end case;
                        end if;

                    -- Decode and judge in one cycle. Masks: seconds/minutes bit 7
                    -- is always 0, hours bits 7:6 select 12/24-hour mode, date
                    -- bits 7:6 and month bit 7 (century) are not part of the value.
                    when S_DECODE =>
                        se := b2i("0" & regs(0)(6 downto 0));
                        mi := b2i("0" & regs(1)(6 downto 0));
                        h  := b2i("00" & regs(2)(5 downto 0));
                        d  := b2i("00" & regs(4)(5 downto 0));
                        mo := b2i("000" & regs(5)(4 downto 0));
                        y  := 2000 + b2i(regs(6));
                        if se < 60 and mi < 60 and h < 24
                           and d >= 1 and d <= 31 and mo >= 1 and mo <= 12
                           and y >= YEAR_MIN and y <= YEAR_MAX then
                            second <= se; minute <= mi; hour <= h;
                            day <= d; month <= mo; year <= y;
                            valid <= '1';
                        else
                            valid <= '0';           -- caller keeps its fallback
                        end if;
                        st <= S_WAIT;

                end case;
            end if;
        end if;
    end process;

end rtl;
