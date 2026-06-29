library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity tb_kronos_simple is
end tb_kronos_simple;

architecture behavior of tb_kronos_simple is

    -- Component declaration for Kronos CPU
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
    signal rst       : std_logic := '1';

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

    -- Memory type declaration (2048 x 32-bit words = 8KB)
    type ram_type is array (0 to 2047) of std_logic_vector(31 downto 0);

    -- Boot ROM initialization
    -- IMPORTANT: Kronos bus uses WORD addresses (confirmed by original Digilent
    -- Spartan-3 board which connects adr(17:0) directly to 256K x 32 SRAM).
    -- Each address selects a 32-bit word. No byte-level addressing on the bus.
    --
    -- Memory map (word addresses):
    --   0x00000 - 0x007FF : RAM (2048 words = 8KB)
    --   0x7F000           : Console/UART output (write char, read status)
    --   0x7F010 - 0x7F01F : ATA disk controller
    --
    -- Boot process (from microcode):
    --   P = mem[1], G = mem[P], F = mem[G], L = mem[P+1], PC = mem[P+2]
    --   M = mem[P+3], S = mem[P+4], H = mem[P+5]
    --   RestoreAStack from mem[S-1..], then execute code at F + PC/4
    --
    -- Original boot ROM structure preserved. F redirected to word 6.
    -- Code at words 6-102: prints messages via mem[0x7F000] and halts.
    function init_ram return ram_type is
        variable temp : ram_type := (others => X"00000000");
    begin
        -- Boot sector header (words 0-5, from xd0.dsk)
        temp(0) := X"00000090";
        temp(1) := X"00000090";  -- P = process descriptor at word 0x90 = 144
        temp(2) := X"00304458";
        temp(3) := X"05010050";
        temp(4) := X"000A0A02";
        temp(5) := X"09D39F48";

        -- === MINIMAL BOOTLOADER CODE (words 6-102) ===
        -- Each char: PUSH32(0x7F000) [5 bytes] + PUSH8(ch) [2 bytes] + STORE [1 byte] = 8 bytes = 2 words
        -- Word N:   0x07F00012 = bytes 12 00 F0 07 (PUSH32 opcode + first 3 value bytes)
        -- Word N+1: 0x70XX1000 = bytes 00 10 XX 70 (last value byte + PUSH8 + char + STORE)
        -- Message: "#booter: too small memory\r\nfailed to mount XD0\r\n"
        temp(6) := X"07F00012";  -- PUSH32 0x7F000
        temp(7) := X"70231000";  -- '#' (0x23) + STORE
        temp(8) := X"07F00012";
        temp(9) := X"70621000";  -- 'b'
        temp(10) := X"07F00012";
        temp(11) := X"706F1000";  -- 'o'
        temp(12) := X"07F00012";
        temp(13) := X"706F1000";  -- 'o'
        temp(14) := X"07F00012";
        temp(15) := X"70741000";  -- 't'
        temp(16) := X"07F00012";
        temp(17) := X"70651000";  -- 'e'
        temp(18) := X"07F00012";
        temp(19) := X"70721000";  -- 'r'
        temp(20) := X"07F00012";
        temp(21) := X"703A1000";  -- ':'
        temp(22) := X"07F00012";
        temp(23) := X"70201000";  -- ' '
        temp(24) := X"07F00012";
        temp(25) := X"70741000";  -- 't'
        temp(26) := X"07F00012";
        temp(27) := X"706F1000";  -- 'o'
        temp(28) := X"07F00012";
        temp(29) := X"706F1000";  -- 'o'
        temp(30) := X"07F00012";
        temp(31) := X"70201000";  -- ' '
        temp(32) := X"07F00012";
        temp(33) := X"70731000";  -- 's'
        temp(34) := X"07F00012";
        temp(35) := X"706D1000";  -- 'm'
        temp(36) := X"07F00012";
        temp(37) := X"70611000";  -- 'a'
        temp(38) := X"07F00012";
        temp(39) := X"706C1000";  -- 'l'
        temp(40) := X"07F00012";
        temp(41) := X"706C1000";  -- 'l'
        temp(42) := X"07F00012";
        temp(43) := X"70201000";  -- ' '
        temp(44) := X"07F00012";
        temp(45) := X"706D1000";  -- 'm'
        temp(46) := X"07F00012";
        temp(47) := X"70651000";  -- 'e'
        temp(48) := X"07F00012";
        temp(49) := X"706D1000";  -- 'm'
        temp(50) := X"07F00012";
        temp(51) := X"706F1000";  -- 'o'
        temp(52) := X"07F00012";
        temp(53) := X"70721000";  -- 'r'
        temp(54) := X"07F00012";
        temp(55) := X"70791000";  -- 'y'
        temp(56) := X"07F00012";
        temp(57) := X"700D1000";  -- '\r'
        temp(58) := X"07F00012";
        temp(59) := X"700A1000";  -- '\n'
        temp(60) := X"07F00012";
        temp(61) := X"70661000";  -- 'f'
        temp(62) := X"07F00012";
        temp(63) := X"70611000";  -- 'a'
        temp(64) := X"07F00012";
        temp(65) := X"70691000";  -- 'i'
        temp(66) := X"07F00012";
        temp(67) := X"706C1000";  -- 'l'
        temp(68) := X"07F00012";
        temp(69) := X"70651000";  -- 'e'
        temp(70) := X"07F00012";
        temp(71) := X"70641000";  -- 'd'
        temp(72) := X"07F00012";
        temp(73) := X"70201000";  -- ' '
        temp(74) := X"07F00012";
        temp(75) := X"70741000";  -- 't'
        temp(76) := X"07F00012";
        temp(77) := X"706F1000";  -- 'o'
        temp(78) := X"07F00012";
        temp(79) := X"70201000";  -- ' '
        temp(80) := X"07F00012";
        temp(81) := X"706D1000";  -- 'm'
        temp(82) := X"07F00012";
        temp(83) := X"706F1000";  -- 'o'
        temp(84) := X"07F00012";
        temp(85) := X"70751000";  -- 'u'
        temp(86) := X"07F00012";
        temp(87) := X"706E1000";  -- 'n'
        temp(88) := X"07F00012";
        temp(89) := X"70741000";  -- 't'
        temp(90) := X"07F00012";
        temp(91) := X"70201000";  -- ' '
        temp(92) := X"07F00012";
        temp(93) := X"70581000";  -- 'X'
        temp(94) := X"07F00012";
        temp(95) := X"70441000";  -- 'D'
        temp(96) := X"07F00012";
        temp(97) := X"70301000";  -- '0'
        temp(98) := X"07F00012";
        temp(99) := X"700D1000";  -- '\r'
        temp(100) := X"07F00012";
        temp(101) := X"700A1000";  -- '\n'
        temp(102) := X"00878300";  -- HALT: push 0, SETM, IDLE

        -- Module table entries (from original boot ROM)
        temp(132) := X"000000AB";
        temp(133) := X"000003B2";
        temp(140) := X"1C6D7EC0";

        -- Process descriptor at P=144: G=433, L=439, PC=0, M=0, S=444, H=933
        temp(144) := X"000001B1";  -- G = 433
        temp(145) := X"000001B7";  -- L = 439
        -- temp(146) = 0 (PC = 0)
        -- temp(147) = 0 (M = 0, no interrupts)
        temp(148) := X"000001BC";  -- S = 444
        temp(149) := X"000003A5";  -- H = 933

        -- Global frame at G=433
        temp(433) := X"00000006";  -- F = 6 (code frame at word 6)
        -- temp(434)-temp(438): original global vars (not used by our code)

        -- Empty AStack: mem[S-1] = mem[443] = 0 (default)

        return temp;
    end function;

    signal internal_ram : ram_type := init_ram;

    -- Clock period
    constant clk_period : time := 37 ns;  -- ~27 MHz

    -- Simulation control
    signal sim_done : boolean := false;

    -- Counters for monitoring
    signal cycle_count : integer := 0;

begin

    -- Instantiate Kronos CPU
    uut: Kronos
        generic map (
            address_size => 19
        )
        port map (
            rs_mode  => "01",
            halt     => '0',
            halted   => cpu_halted,
            idle     => cpu_idle,
            ireq     => "0000",
            clk_i    => clk,
            rst_i    => rst,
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

    -- Memory and I/O process
    -- IMPORTANT: Kronos bus uses WORD addresses (not byte addresses).
    -- Address N selects the 32-bit word at RAM[N].
    -- This matches the original Digilent board: sram_adr <= adr(17 downto 0)
    -- connecting directly to 256K x 32 SRAM.
    mem_process: process(clk)
        variable uart_char : character;
    begin
        if rising_edge(clk) then
            if wb_stb = '1' then
                -- Console/UART at word address 0x7F000 (exact match)
                if wb_adr(18 downto 0) = "1111111000000000000" then
                    if wb_we = '1' then
                        -- Console write - report character
                        uart_char := character'val(conv_integer(unsigned(wb_dat_o(7 downto 0))));
                        report "*** CONSOLE OUTPUT: '" & uart_char & "' (0x" &
                               integer'image(conv_integer(unsigned(wb_dat_o(7 downto 0)))) & ")"
                               severity note;
                    end if;
                    -- Return ready status for reads
                    wb_dat_i <= X"00000001";
                    wb_ack <= '1';

                -- RAM: word addresses 0 to 2047 (bits 18:11 all zero)
                elsif wb_adr(18 downto 11) = "00000000" then
                    if wb_we = '1' then
                        -- Write full 32-bit word
                        internal_ram(conv_integer(unsigned(wb_adr(10 downto 0)))) <= wb_dat_o;
                    end if;
                    -- Read full 32-bit word
                    wb_dat_i <= internal_ram(conv_integer(unsigned(wb_adr(10 downto 0))));
                    wb_ack <= '1';

                else
                    -- All other addresses: return 0 (prevents memory aliasing)
                    wb_dat_i <= (others => '0');
                    wb_ack <= '1';
                end if;
            else
                wb_ack <= '0';
            end if;
        end if;
    end process;

    wb_err <= '0';

    -- Reset process
    reset_process: process
    begin
        rst <= '1';
        wait for 1 us;  -- Hold reset for 1 microsecond
        rst <= '0';
        report "Reset released" severity note;
        wait;
    end process;

    -- Monitor process
    monitor_process: process(clk)
    begin
        if rising_edge(clk) then
            if rst = '0' then
                cycle_count <= cycle_count + 1;

                -- Report first 20 cycles with detail
                if cycle_count < 20 then
                    report "Cycle " & integer'image(cycle_count) &
                           ": STB=" & std_logic'image(wb_stb) &
                           " WE=" & std_logic'image(wb_we) &
                           " Addr=" & integer'image(conv_integer(unsigned(wb_adr))) &
                           " HALTED=" & std_logic'image(cpu_halted) &
                           " IDLE=" & std_logic'image(cpu_idle)
                           severity note;
                end if;

                -- Report every bus transaction
                if wb_stb = '1' and wb_ack = '1' then
                    report "BUS Cycle=" & integer'image(cycle_count) &
                           " Addr=" & integer'image(conv_integer(unsigned(wb_adr))) &
                           " WE=" & std_logic'image(wb_we) &
                           " DatI=0x" & integer'image(conv_integer(unsigned(wb_dat_i))) &
                           " DatO=0x" & integer'image(conv_integer(unsigned(wb_dat_o)))
                           severity note;
                end if;

                -- Detect IDLE state (bootloader halted successfully)
                if cpu_idle = '1' then
                    report "*** CPU IDLE at cycle " & integer'image(cycle_count) &
                           " - bootloader halted successfully!" severity note;
                    sim_done <= true;
                end if;

                -- Stop after reasonable time
                if cycle_count > 200000 then
                    report "*** Stopping after 200000 cycles" severity note;
                    sim_done <= true;
                end if;
            end if;
        end if;
    end process;

end behavior;
