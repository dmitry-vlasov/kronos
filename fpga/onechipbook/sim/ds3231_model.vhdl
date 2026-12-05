library ieee;
use ieee.std_logic_1164.all;

-- Behavioural DS3231: enough of one to answer i2c_rtc, READ AND WRITE.
--
-- Address 0xD0 = write, 0xD1 = read. A write frame is <pointer>[,data...] and
-- stores into the register file at pointer++; a read frame returns registers
-- from the pointer, wrapping. Registers 0x00..0x06 are the calendar; 0x0F is
-- the status register, whose bit 7 is the oscillator-stop flag OSF -- the model
-- powers up with OSF SET, like a chip that has lost its backup, so a testbench
-- can prove that setting the clock clears it.
--
-- Time does not run: these benches check DECODING, WIRING and the set path, and
-- a model whose clock advanced would make every expected value a moving target.
--
-- Bit-level rather than byte-level, because the master may issue a repeated
-- START or a STOP wherever a byte could begin, and the write path has to notice
-- the difference. get_byte therefore reports HOW a frame ended.
--
-- Default 2016-09-05 22:04:20: inside the 2017 ceiling the shipped Time.pack
-- imposes, and ten years behind, exactly as the RTC in the machine is set.

entity ds3231_model is
    generic (
        SEC_BCD  : integer := 16#20#;
        MIN_BCD  : integer := 16#04#;
        HOUR_BCD : integer := 16#22#;
        DOW_BCD  : integer := 16#01#;
        DAY_BCD  : integer := 16#05#;
        MON_BCD  : integer := 16#09#;
        YEAR_BCD : integer := 16#16#);
    port (
        scl : in    std_logic;
        sda : inout std_logic;
        -- register 0x0F bit 7, the oscillator-stop flag, so a bench can prove
        -- that setting the clock clears it (the chip powers up with it SET)
        dbg_osf : out std_logic);
end ds3231_model;

architecture sim of ds3231_model is

    function to_int (v : std_logic_vector) return integer is
        variable n : integer := 0;
    begin
        for i in v'range loop
            n := n * 2;
            if To_X01(v(i)) = '1' then n := n + 1; end if;
        end loop;
        return n;
    end function;

    function byte (n : integer) return std_logic_vector is
        variable r : std_logic_vector(7 downto 0);
        variable v : integer := n;
    begin
        for i in 0 to 7 loop
            if (v mod 2) = 1 then r(i) := '1'; else r(i) := '0'; end if;
            v := v / 2;
        end loop;
        return r;
    end function;

    type regs_t is array (0 to 18) of std_logic_vector(7 downto 0);
    signal regs : regs_t := (0 => byte(SEC_BCD),  1 => byte(MIN_BCD),
                             2 => byte(HOUR_BCD), 3 => byte(DOW_BCD),
                             4 => byte(DAY_BCD),  5 => byte(MON_BCD),
                             6 => byte(YEAR_BCD),
                             16#0F# => byte(16#80#),      -- OSF set at power-up
                             others => (others => '0'));

    signal sda_drv : std_logic := 'Z';
    signal scl_x   : std_logic;
    signal sda_x   : std_logic;
begin
    sda     <= sda_drv;
    dbg_osf <= regs(16#0F#)(7);
    scl_x   <= To_X01(scl);
    sda_x <= To_X01(sda);

    slave : process
        variable b       : std_logic_vector(7 downto 0);
        variable ptr     : integer := 0;
        variable ended   : integer;          -- 0 = byte ok, 1 = START, 2 = STOP
        variable ack     : std_logic;
        variable resync  : boolean := false; -- a START has already been seen

        -- Collect eight bits, then ACK. If a START or STOP appears where a bit
        -- was expected -- which is exactly what ends a write frame -- report it
        -- instead: 1 for START (SDA fell), 2 for STOP (SDA rose).
        procedure get_byte (v : out std_logic_vector(7 downto 0);
                            how : out integer) is
            variable t : std_logic_vector(7 downto 0);
        begin
            for i in 7 downto 0 loop
                loop
                    wait on scl_x, sda_x;
                    if scl_x = '1' and sda_x'event then
                        if sda_x = '0' then how := 1; else how := 2; end if;
                        v := (others => '0');
                        return;
                    end if;
                    exit when scl_x = '1' and scl_x'event;
                end loop;
                t(i) := sda_x;
            end loop;
            wait until falling_edge(scl_x);
            sda_drv <= '0';                              -- ACK
            wait until rising_edge(scl_x);
            wait until falling_edge(scl_x);
            sda_drv <= 'Z';
            v := t; how := 0;
        end procedure;

        procedure put_byte (v : in std_logic_vector(7 downto 0);
                            a : out std_logic) is
        begin
            for i in 7 downto 0 loop
                if v(i) = '0' then sda_drv <= '0'; else sda_drv <= 'Z'; end if;
                wait until rising_edge(scl_x);
                wait until falling_edge(scl_x);
            end loop;
            sda_drv <= 'Z';
            wait until rising_edge(scl_x);
            a := sda_x;                                  -- '1' = NACK = last byte
            wait until falling_edge(scl_x);
        end procedure;
    begin
        sda_drv <= 'Z';
        loop
            if not resync then
                wait until falling_edge(sda_x) and scl_x = '1';   -- START
            end if;
            resync := false;

            get_byte(b, ended);
            next when ended /= 0;

            if to_int(b) = 16#D0# then                   -- ---- WRITE frame
                get_byte(b, ended);
                if ended = 1 then resync := true; next; end if;
                next when ended = 2;
                ptr := to_int(b);
                loop
                    get_byte(b, ended);
                    exit when ended /= 0;
                    if ptr <= regs'high then regs(ptr) <= b; end if;
                    ptr := ptr + 1;
                end loop;
                resync := (ended = 1);

            elsif to_int(b) = 16#D1# then                -- ---- READ frame
                loop
                    put_byte(regs(ptr), ack);
                    ptr := ptr + 1;
                    if ptr > 6 then ptr := 0; end if;
                    exit when ack = '1';
                end loop;
            end if;
        end loop;
    end process;
end sim;
