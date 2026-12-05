library ieee;
use ieee.std_logic_1164.all;
use std.textio.all;

-- Testbench for src/rtc_probe.vhdl: a behavioural DS3231 on the bus, weak
-- pull-ups on SDA/SCL, and a UART monitor that prints what the probe would
-- send to the console. Verifies the I2C transaction and the report formatting
-- before a flash cycle is spent -- one Quartus 11 build plus an EPCS program
-- and a power cycle is far more expensive than a two-second GHDL run.
--
--   ghdl -a --std=93c --ieee=synopsys src/rtc_probe.vhdl sim/tb_rtc_probe.vhdl
--   ghdl -e --std=93c --ieee=synopsys tb_rtc_probe
--   ghdl -r --std=93c --ieee=synopsys tb_rtc_probe --stop-time=5ms

entity tb_rtc_probe is
    generic (
        -- -gSLAVE_PRESENT=false models a miswired or dead module (nothing ACKs);
        -- -gSTRESS_ON=true closes DIP SW1.  Both paths must terminate, not hang.
        SLAVE_PRESENT : boolean := true;
        STRESS_ON     : boolean := false;
        DO_SET        : boolean := false);   -- -gDO_SET=true closes DIP SW2
end tb_rtc_probe;

architecture sim of tb_rtc_probe is

    constant HALF     : time    := 23.28 ns;            -- 21.47727 MHz
    constant TB_BAUD  : integer := 8;                   -- clocks per UART bit
    constant TB_QTR   : integer := 8;                   -- clocks per I2C quarter-bit

    signal clk      : std_logic := '0';
    signal rst_n    : std_logic := '0';
    signal stress_n : std_logic;
    signal set_n    : std_logic := '1';
    signal led      : std_logic_vector(8 downto 0);
    signal uart_txd : std_logic;
    signal rtc_pwr  : std_logic;
    signal scl      : std_logic;
    signal sda      : std_logic;
    signal sda_drv  : std_logic := 'Z';
    signal scl_x    : std_logic;
    signal sda_x    : std_logic;

    -- What the model serves for registers 0x00..0x12: 21:34:07 on 29/08/26,
    -- OSF set, +24.25 C. Every one of those should come back out of the report.
    -- Local, to keep std_logic_unsigned out of scope: importing it makes every
    -- `= X"..."` ambiguous against std_logic_1164's own "=".
    function to_int (v : std_logic_vector) return integer is
        variable n : integer := 0;
    begin
        for i in v'range loop
            n := n * 2;
            if To_X01(v(i)) = '1' then n := n + 1; end if;
        end loop;
        return n;
    end function;

    type regs_t is array (0 to 18) of std_logic_vector(7 downto 0);
    -- A SIGNAL, not a constant: a clock-set writes into it, so the reading that
    -- follows shows what was actually stored -- the same self-verification the
    -- hardware gives.
    signal MODEL : regs_t := (
        X"07", X"34", X"21", X"03", X"29", X"08", X"26",
        X"00", X"00", X"00", X"00", X"00", X"00", X"00", X"00",
        X"88",                                          -- 0x0F status, OSF set
        X"00",                                          -- 0x10 aging offset
        X"18", X"40");                                  -- 0x11/0x12 = +24.25 C

begin

    clk   <= not clk after HALF;
    rst_n <= '1' after 1 us;
    stress_n <= '0' when STRESS_ON else '1';

    -- Close SW2 once, well after the first reading has been printed.
    set_n <= '0' after 2500 us when DO_SET else '1';

    scl <= 'H';                                         -- the module's 4k7 pull-ups
    sda <= 'H';
    sda <= sda_drv;                                     -- the slave's open-drain

    scl_x <= To_X01(scl);
    sda_x <= To_X01(sda);

    dut : entity work.rtc_probe
        generic map (
            BAUD_DIV    => TB_BAUD,
            QTR         => TB_QTR,
            SETTLE_CLKS => 100,
            PERIOD_CLKS => 4000)
        port map (
            clk => clk, rst_n => rst_n, stress_n => stress_n, set_n => set_n,
            led => led, uart_txd => uart_txd,
            rtc_pwr => rtc_pwr, rtc_scl => scl, rtc_sda => sda);

    -- ---------------------------------------------------------------- slave
    has_slave : if SLAVE_PRESENT generate
    slave : process
        variable b   : std_logic_vector(7 downto 0);
        variable ptr : integer := 0;
        variable idx : integer := 0;
        variable ack : std_logic;
        variable n   : integer := 0;

        -- Receive 8 bits then ACK. Entered with SCL low.
        procedure get_byte (v : out std_logic_vector(7 downto 0)) is
        begin
            for i in 7 downto 0 loop
                wait until rising_edge(scl_x);
                v(i) := sda_x;
            end loop;
            wait until falling_edge(scl_x);
            sda_drv <= '0';                             -- ACK
            wait until rising_edge(scl_x);
            wait until falling_edge(scl_x);
            sda_drv <= 'Z';
        end procedure;

        -- Send 8 bits then read the master's ACK. Entered with SCL low.
        procedure put_byte (v : in std_logic_vector(7 downto 0);
                            a : out std_logic) is
        begin
            for i in 7 downto 0 loop
                if v(i) = '0' then sda_drv <= '0'; else sda_drv <= 'Z'; end if;
                wait until rising_edge(scl_x);
                wait until falling_edge(scl_x);
            end loop;
            sda_drv <= 'Z';                             -- release for the ACK slot
            wait until rising_edge(scl_x);
            a := sda_x;                                 -- '0' = ACK, '1' = NACK
            wait until falling_edge(scl_x);
        end procedure;
    begin
        loop
            wait until falling_edge(sda_x) and scl_x = '1';     -- START
            get_byte(b);
            if to_int(b) = 16#D0# then
                get_byte(b);
                ptr := to_int(b);
                -- After the pointer the master either repeats START (a read)
                -- or sends data (a write). BOTH begin with SCL rising, so the
                -- discriminator is what happens next: SDA falling while SCL is
                -- still high is a START; SCL falling means that edge carried a
                -- real data bit (SDA is stable during SCL high for data).
                wait until rising_edge(scl_x);
                b(7) := sda_x;                          -- provisional bit 7
                wait until falling_edge(sda_x) or falling_edge(scl_x);
                if scl_x = '1' then
                    get_byte(b);                        -- READ, after restart
                    if to_int(b) = 16#D1# then
                        idx := ptr;
                        loop
                            put_byte(MODEL(idx), ack);
                            exit when ack = '1';        -- NACK ends the read
                            idx := idx + 1;
                            if idx > 18 then idx := 0; end if;
                        end loop;
                    end if;
                else
                    -- WRITE. The byte count is implied by the pointer, which is
                    -- exact for this master: 0x00 -> the seven time registers,
                    -- 0x0F -> the status byte.
                    if ptr = 0 then n := 7; else n := 1; end if;
                    for k in 1 to n loop
                        if k > 1 then
                            wait until rising_edge(scl_x);
                            b(7) := sda_x;
                        end if;
                        for i in 6 downto 0 loop
                            wait until rising_edge(scl_x);
                            b(i) := sda_x;
                        end loop;
                        wait until falling_edge(scl_x);
                        sda_drv <= '0';                 -- ACK
                        wait until rising_edge(scl_x);
                        wait until falling_edge(scl_x);
                        sda_drv <= 'Z';
                        MODEL(ptr) <= b;
                        report "slave: reg " & integer'image(ptr) &
                               " <= " & integer'image(to_int(b)) & " (BCD)";
                        ptr := ptr + 1;
                        if ptr > 18 then ptr := 0; end if;
                    end loop;
                end if;
            end if;
        end loop;
    end process;
    end generate;

    -- ------------------------------------------------------- UART monitor
    mon : process
        variable c : std_logic_vector(7 downto 0);
        variable l : line;
    begin
        wait until falling_edge(uart_txd);
        wait for (2 * TB_BAUD + TB_BAUD) * HALF;        -- middle of bit 0
        for i in 0 to 7 loop
            c(i) := To_X01(uart_txd);
            wait for 2 * TB_BAUD * HALF;
        end loop;
        if to_int(c) = 10 then
            writeline(output, l);
        elsif to_int(c) /= 13 then
            write(l, character'val(to_int(c)));
        end if;
    end process;

    check : process
    begin
        wait for 2 us;
        assert rtc_pwr = '1'
            report "rtc_pwr is not driving the module supply" severity failure;
        wait;
    end process;

end sim;
