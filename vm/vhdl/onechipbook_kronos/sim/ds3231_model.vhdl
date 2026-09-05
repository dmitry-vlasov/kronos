library ieee;
use ieee.std_logic_1164.all;

-- Behavioural DS3231, enough of one to answer i2c_rtc: address 0xD0/0xD1, a
-- register pointer write, then a sequential read of registers 0x00..0x06 that
-- wraps. Time is held still -- these testbenches check DECODING and WIRING,
-- and a model whose clock ran would make every expected value a moving target.
--
-- Extracted from tb_i2c_rtc so tb_rtc_gettime can drive the whole chain
-- (DS3231 -> i2c_rtc -> sd_disk_controller -> io2 gettime) with the same slave.
-- The default is 2016-09-05 22:04:20: inside the 2017 ceiling the shipped
-- Time.pack imposes, and ten years behind the real date exactly as the RTC
-- soldered into the machine is deliberately set.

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
        sda : inout std_logic);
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

    type regs_t is array (0 to 6) of std_logic_vector(7 downto 0);
    constant MODEL : regs_t := (byte(SEC_BCD), byte(MIN_BCD), byte(HOUR_BCD),
                                byte(DOW_BCD), byte(DAY_BCD), byte(MON_BCD),
                                byte(YEAR_BCD));

    signal sda_drv : std_logic := 'Z';
    signal scl_x   : std_logic;
    signal sda_x   : std_logic;
begin
    sda   <= sda_drv;
    scl_x <= To_X01(scl);
    sda_x <= To_X01(sda);

    slave : process
        variable b   : std_logic_vector(7 downto 0);
        variable ptr : integer := 0;
        variable idx : integer := 0;
        variable ack : std_logic;

        procedure get_byte (v : out std_logic_vector(7 downto 0)) is
        begin
            for i in 7 downto 0 loop
                wait until rising_edge(scl_x);
                v(i) := sda_x;
            end loop;
            wait until falling_edge(scl_x);
            sda_drv <= '0';                      -- ACK
            wait until rising_edge(scl_x);
            wait until falling_edge(scl_x);
            sda_drv <= 'Z';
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
            a := sda_x;
            wait until falling_edge(scl_x);
        end procedure;
    begin
        loop
            wait until falling_edge(sda_x) and scl_x = '1';      -- START
            get_byte(b);
            if to_int(b) = 16#D0# then
                get_byte(b);
                ptr := to_int(b);
                wait until falling_edge(sda_x) and scl_x = '1';  -- repeated START
                get_byte(b);
                if to_int(b) = 16#D1# then
                    idx := ptr;
                    loop
                        put_byte(MODEL(idx), ack);
                        exit when ack = '1';                     -- NACK = last byte
                        idx := idx + 1;
                        if idx > 6 then idx := 0; end if;
                    end loop;
                end if;
            end if;
        end loop;
    end process;
end sim;
