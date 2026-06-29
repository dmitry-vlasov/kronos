-- Testbench for boot copy mechanism: BootROM -> internal_ram -> CPU
-- Tests the exact same logic as TangNano9KBoard.vhdl to verify
-- that the boot copy pipeline works correctly.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity tb_boot_copy_ram2 is
end tb_boot_copy_ram2;

architecture behavior of tb_boot_copy_ram2 is

    component Kronos
        generic (
            address_size : integer := 19
        );
        port (
            rs_mode  : in std_logic_vector(1 downto 0);
            halt     : in std_logic;
            halted   : out std_logic;
            idle     : out std_logic;
            ireq     : in std_logic_vector(3 downto 0);
            clk_i    : in std_logic;
            rst_i    : in std_logic;
            adr_o    : out std_logic_vector(18 downto 0);
            dat_i    : in std_logic_vector(31 downto 0);
            dat_o    : out std_logic_vector(31 downto 0);
            we_o     : out std_logic;
            stb_o    : out std_logic;
            cyc_o    : out std_logic;
            ack_i    : in std_logic;
            err_i    : in std_logic;
            lock_o   : out std_logic
        );
    end component;

    -- Clock and reset
    signal clk       : std_logic := '0';
    signal sys_reset : std_logic := '1';
    signal cpu_reset : std_logic;

    -- CPU signals
    signal cpu_halted : std_logic;
    signal cpu_idle   : std_logic;
    signal wb_adr     : std_logic_vector(18 downto 0);
    signal wb_dat_i   : std_logic_vector(31 downto 0);
    signal wb_dat_o   : std_logic_vector(31 downto 0);
    signal wb_we      : std_logic;
    signal wb_stb     : std_logic;
    signal wb_cyc     : std_logic;
    signal wb_ack     : std_logic;
    signal wb_err     : std_logic;
    signal wb_lock    : std_logic;

    -- Boot copy signals (exact copy from TangNano9KBoard.vhdl)
    signal boot_done    : std_logic := '0';
    signal boot_count   : std_logic_vector(9 downto 0) := (others => '0');
    signal boot_writing : std_logic := '0';
    signal boot_wr_addr : std_logic_vector(10 downto 0) := (others => '0');
    signal boot_rom_data : std_logic_vector(31 downto 0);
    signal boot_data_hold : std_logic_vector(31 downto 0) := (others => '0');
    signal boot_settle    : integer range 0 to 7 := 0;
    signal rb_phase : std_logic := '0';
    signal rb_cnt   : integer range 0 to 15 := 0;
    signal diag_read_ok : std_logic := '0';
    constant SETTLE_CYCLES : integer := 3;  -- >= max ROM read latency (Gowin pROM = 2)

    signal ram_wr_en   : std_logic;
    signal ram_wr_addr : std_logic_vector(10 downto 0);
    signal ram_wr_data : std_logic_vector(31 downto 0);

    -- Internal RAM (EMPTY - no initialization, just like hardware BSRAM)
    type ram_type is array (0 to 2047) of std_logic_vector(31 downto 0);
    signal internal_ram : ram_type := (others => (others => '0'));
    signal ram_dat_o    : std_logic_vector(31 downto 0);
    signal ram_dat_o_pre : std_logic_vector(31 downto 0);  -- models 2-cycle BSRAM read latency

    -- Memory strobe decode
    signal stb_mem  : std_logic;
    signal stb_mem_d1 : std_logic := '0';
    signal ack_mem  : std_logic;

    -- Clock period
    constant clk_period : time := 37 ns;  -- ~27 MHz

    -- Simulation control
    signal sim_done : boolean := false;
    signal cycle_count : integer := 0;
    signal boot_cycles : integer := 0;

begin

    -- CPU reset: held in reset until boot copy completes
    cpu_reset <= sys_reset or not boot_done;

    -- Instantiate Kronos CPU
    uut: Kronos
        generic map (
            address_size => 19
        )
        port map (
            rs_mode  => "01",  -- warm restart
            halt     => '0',
            halted   => cpu_halted,
            idle     => cpu_idle,
            ireq     => "0000",
            clk_i    => clk,
            rst_i    => cpu_reset,
            adr_o    => wb_adr,
            dat_i    => wb_dat_i,
            dat_o    => wb_dat_o,
            we_o     => wb_we,
            stb_o    => wb_stb,
            cyc_o    => wb_cyc,
            ack_i    => wb_ack,
            err_i    => wb_err,
            lock_o   => wb_lock
        );

    -- Memory strobe decode
    stb_mem <= wb_stb when wb_adr(18 downto 11) = "00000000" else '0';
    wb_err <= '0';

    -- Boot ROM entity (exact same as hardware)
    boot_rom_inst : entity work.BootROM
        port map (
            clock => clk,
            en    => '1',
            addr  => boot_count(8 downto 0),
            data  => boot_rom_data);

    -- Unified RAM write port mux (exact copy from TangNano9KBoard.vhdl)
    ram_wr_en <= boot_writing when boot_done = '0'
                 else '1' when stb_mem = '1' and wb_we = '1' and wb_adr(18 downto 11) = "00000000"
                 else '0';

    ram_wr_addr <= boot_wr_addr when boot_done = '0'
                   else wb_adr(10 downto 0);

    ram_wr_data <= boot_data_hold when boot_done = '0'
                   else wb_dat_o;

    -- Boot state machine (exact copy from TangNano9KBoard.vhdl)
    -- Latency-robust: hold each ROM address for BOOT_SETTLE cycles so the value
    -- is valid regardless of the pROM read latency (1 cycle in behavioral sim,
    -- 2 cycles in real Gowin pROM), then latch and write it.
    process (clk)
    begin
        if rising_edge(clk) then
            if sys_reset = '1' then
                boot_done <= '0';
                boot_count <= (others => '0');
                boot_settle <= 0;
                boot_writing <= '0';
                boot_wr_addr <= (others => '0');
                boot_data_hold <= (others => '0');
                ack_mem <= '0';
            elsif boot_done = '0' then
                if rb_phase = '0' then
                if boot_settle < SETTLE_CYCLES then
                    -- wait for ROM data at the current address to settle
                    boot_settle <= boot_settle + 1;
                    boot_writing <= '0';
                else
                    -- data valid: capture it and issue a one-cycle write to RAM
                    boot_data_hold <= boot_rom_data;
                    boot_wr_addr <= "00" & boot_count(8 downto 0);
                    boot_writing <= '1';
                    boot_settle <= 0;
                    if boot_count = "1000000000" then  -- 512: copy complete
                        rb_phase <= '1';
                        boot_writing <= '0';
                        boot_wr_addr <= "00000000110";  -- read addr 6
                        rb_cnt <= 0;
                    else
                        boot_count <= boot_count + 1;
                    end if;
                end if;
                else
                    -- READ-BACK self-test
                    boot_writing <= '0';
                    if rb_cnt < 8 then
                        rb_cnt <= rb_cnt + 1;
                        if ram_dat_o = X"07F00012" then
                            diag_read_ok <= '1';
                        end if;
                    else
                        boot_done <= '1';
                    end if;
                end if;
                ack_mem <= '0';
            else
                -- Normal operation: ack one cycle later so the BSRAM read data
                -- is valid for any read latency up to 2 cycles.
                stb_mem_d1 <= stb_mem;
                if stb_mem = '1' and stb_mem_d1 = '1' then
                    ack_mem <= '1';
                else
                    ack_mem <= '0';
                end if;
            end if;
        end if;
    end process;

    -- Single RAM process: synchronous read + write (SP BSRAM pattern)
    -- Both read and write use the SAME address (ram_wr_addr) matching hardware.
    process (clk)
    begin
        if rising_edge(clk) then
            if ram_wr_en = '1' then
                internal_ram(conv_integer(ram_wr_addr)) <= ram_wr_data;
            end if;
            -- 2-cycle read latency (models a Gowin BSRAM with registered output)
            ram_dat_o_pre <= internal_ram(conv_integer(ram_wr_addr));
            ram_dat_o <= ram_dat_o_pre;
        end if;
    end process;

    -- Data input mux: UART at 0x7F000, RAM elsewhere
    wb_ack <= ack_mem when wb_adr(18 downto 0) /= "1111111000000000000"
              else wb_stb;  -- UART acks immediately for simulation
    wb_dat_i <= X"00000001" when wb_adr(18 downto 0) = "1111111000000000000"
                else ram_dat_o;

    -- Clock generation
    clk_process: process
    begin
        while not sim_done loop
            clk <= '0';
            wait for clk_period/2;
            clk <= '1';
            wait for clk_period/2;
        end loop;
        wait;
    end process;

    -- Reset process
    reset_process: process
    begin
        sys_reset <= '1';
        wait for 200 ns;  -- Short reset
        sys_reset <= '0';
        report "System reset released, boot copy starting" severity note;
        wait;
    end process;

    -- Boot monitor process
    boot_monitor: process(clk)
    begin
        if rising_edge(clk) then
            if sys_reset = '0' and boot_done = '0' then
                boot_cycles <= boot_cycles + 1;

                -- Report first few boot copy writes
                if ram_wr_en = '1' and boot_cycles < 10 then
                    report "BOOT COPY [" & integer'image(boot_cycles) &
                           "]: addr=" & integer'image(conv_integer(ram_wr_addr)) &
                           " data=0x" & integer'image(conv_integer(unsigned(ram_wr_data)))
                           severity note;
                end if;

                -- Report key addresses being written
                if ram_wr_en = '1' then
                    if conv_integer(ram_wr_addr) = 0 then
                        report "BOOT: Writing mem[0] = 0x" & integer'image(conv_integer(unsigned(ram_wr_data))) severity note;
                    elsif conv_integer(ram_wr_addr) = 1 then
                        report "BOOT: Writing mem[1] = 0x" & integer'image(conv_integer(unsigned(ram_wr_data))) severity note;
                    elsif conv_integer(ram_wr_addr) = 6 then
                        report "BOOT: Writing mem[6] = 0x" & integer'image(conv_integer(unsigned(ram_wr_data))) severity note;
                    elsif conv_integer(ram_wr_addr) = 144 then
                        report "BOOT: Writing mem[144] (G) = 0x" & integer'image(conv_integer(unsigned(ram_wr_data))) severity note;
                    elsif conv_integer(ram_wr_addr) = 433 then
                        report "BOOT: Writing mem[433] (F) = 0x" & integer'image(conv_integer(unsigned(ram_wr_data))) severity note;
                    end if;
                end if;
            end if;

            -- Report when boot completes
            if boot_done = '0' and boot_writing = '0' and boot_count = "1000000000" then
                -- About to set boot_done
            end if;
        end if;
    end process;

    -- CPU activity monitor
    cpu_monitor: process(clk)
        variable uart_char : character;
        variable console_msg : string(1 to 80) := (others => ' ');
        variable msg_pos : integer := 1;
    begin
        if rising_edge(clk) then
            if cpu_reset = '0' then
                cycle_count <= cycle_count + 1;

                -- Report when boot done
                if cycle_count = 0 then
                    report "*** CPU released from reset at boot_cycle " & integer'image(boot_cycles) severity note;
                    report "*** READBACK self-test diag_read_ok = " & std_logic'image(diag_read_ok) severity note;
                    report "*** Verifying key RAM contents:" severity note;
                    report "***   mem[0] = 0x" & integer'image(conv_integer(unsigned(internal_ram(0)))) severity note;
                    report "***   mem[1] = 0x" & integer'image(conv_integer(unsigned(internal_ram(1)))) severity note;
                    report "***   mem[6] = 0x" & integer'image(conv_integer(unsigned(internal_ram(6)))) severity note;
                    report "***   mem[144] = 0x" & integer'image(conv_integer(unsigned(internal_ram(144)))) severity note;
                    report "***   mem[433] = 0x" & integer'image(conv_integer(unsigned(internal_ram(433)))) severity note;
                end if;

                -- Report first 5 bus cycles
                if cycle_count < 5 then
                    report "CPU Cycle " & integer'image(cycle_count) &
                           ": STB=" & std_logic'image(wb_stb) &
                           " Addr=" & integer'image(conv_integer(unsigned(wb_adr)))
                           severity note;
                end if;

                -- Console output detection
                if wb_stb = '1' and wb_we = '1' and wb_adr(18 downto 0) = "1111111000000000000" then
                    uart_char := character'val(conv_integer(unsigned(wb_dat_o(7 downto 0))));
                    report "*** CONSOLE: '" & uart_char & "' (0x" &
                           integer'image(conv_integer(unsigned(wb_dat_o(7 downto 0)))) & ")"
                           severity note;
                end if;

                -- Detect bus reads of key addresses
                if wb_stb = '1' and wb_we = '0' then
                    if conv_integer(unsigned(wb_adr)) = 0 or
                       conv_integer(unsigned(wb_adr)) = 1 or
                       conv_integer(unsigned(wb_adr)) = 144 or
                       conv_integer(unsigned(wb_adr)) = 433 or
                       conv_integer(unsigned(wb_adr)) = 6 then
                        report "CPU READ: addr=" & integer'image(conv_integer(unsigned(wb_adr))) &
                               " data=0x" & integer'image(conv_integer(unsigned(wb_dat_i)))
                               severity note;
                    end if;
                end if;

                -- Detect IDLE
                if cpu_idle = '1' then
                    report "*** CPU IDLE at cycle " & integer'image(cycle_count) &
                           " - bootloader completed!" severity note;
                    sim_done <= true;
                end if;

                -- Timeout
                if cycle_count > 200000 then
                    report "*** TIMEOUT after 200000 cycles" severity warning;
                    sim_done <= true;
                end if;
            end if;
        end if;
    end process;

end behavior;
