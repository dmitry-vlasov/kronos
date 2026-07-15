library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use work.BootImage.all;

-- OneChipBook (Altera Cyclone EP1C12) Kronos CPU bring-up top-level.
--
-- This is the CORE-PORT synthesis test: it proves the vendor-neutral Kronos core
-- (CPU + caches + 80 Kbit microcode ROM) synthesises for the EP1C12 with inferred
-- Altera M4K memory, and that it boots. It runs the stub booter from an internal
-- RAM that is initialised directly at configuration (Quartus honours inferred-RAM
-- init, so -- unlike Gowin -- no boot-copy FSM is needed). The booter prints to
-- the console address and halts; we surface its progress on the LEDs.
--
-- DELIBERATELY MINIMAL. The real OneChipBook design adds, on top of this proven
-- core: an SDRAM controller (32 MB main memory, replacing this internal RAM),
-- a VGA text console (replacing the console latch), a PS/2 keyboard, the SD
-- boot loader (already written, vendor-neutral), and an altpll for clocking.
-- Pins are placeholders until the board's schematic is in hand.

entity OneChipKronos is
    generic (
        RESET_CYCLES : integer := 983040             -- power-on reset (~36 ms @ 27 MHz); sim sets this small
    );
    port (
        clk   : in  std_logic;                       -- raw board clock (altpll added later)
        rst_n : in  std_logic;                       -- board RESET, active-low (pin 153 / FN+R)
        led   : out std_logic_vector(8 downto 0)     -- the 9 status LEDs (pins 43-50, 240)
    );
end OneChipKronos;

architecture Behaviour of OneChipKronos is

    constant RAM_WORDS : integer := BOOT_WORDS;      -- 1024 (see BootImage)

    -- clock / reset
    signal clock        : std_logic;
    signal reset        : std_logic := '1';
    signal reset_cnt    : integer range 0 to RESET_CYCLES := 0;
    signal cpu_reset    : std_logic;

    -- Kronos / Wishbone
    signal cpu_halted   : std_logic;
    signal cpu_idle     : std_logic;
    signal cpu_ireq     : std_logic_vector(3 downto 0) := (others => '0');
    signal wb_adr       : std_logic_vector(18 downto 0);
    signal wb_dat_i     : std_logic_vector(31 downto 0);
    signal wb_dat_o     : std_logic_vector(31 downto 0);
    signal wb_we        : std_logic;
    signal wb_cyc       : std_logic;
    signal wb_stb       : std_logic;
    signal wb_ack       : std_logic;
    signal wb_err       : std_logic;
    signal wb_lock      : std_logic;

    -- memory map
    signal in_range     : std_logic;                 -- wb_adr inside the bring-up RAM
    signal stb_mem      : std_logic;
    signal stb_mem_d1   : std_logic := '0';
    signal stb_console  : std_logic;
    signal ack_mem      : std_logic := '0';
    signal ack_console  : std_logic := '0';
    signal ram_wr_en    : std_logic;

    -- bring-up RAM, initialised with the stub booter
    signal internal_ram : boot_ram_type := init_boot_ram;
    signal ram_dat_o    : std_logic_vector(31 downto 0);

    -- heartbeat + sticky diagnostics (lit LED = true)
    signal prescaler    : std_logic_vector(23 downto 0) := (others => '0');
    signal diag_rd_code : std_logic := '0';          -- CPU fetched our code (0x07F00012)
    signal diag_wrote   : std_logic := '0';          -- CPU wrote '#' to the console
    signal diag_idle    : std_logic := '0';          -- CPU reached IDLE (booter done)

begin

    clock <= clk;   -- raw clock for the bring-up; altpll comes with the real board

    -- Reset: power-on delay (~RESET_CYCLES), restarted while the board reset
    -- (active-low, pin 153 / FN+R) is held. The RAM is already loaded, so once
    -- reset releases the CPU runs immediately.
    process (clock)
    begin
        if rising_edge(clock) then
            prescaler <= prescaler + 1;
            if rst_n = '0' then
                reset <= '1';
                reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then
                reset <= '0';
            else
                reset <= '1';
                reset_cnt <= reset_cnt + 1;
            end if;
        end if;
    end process;

    cpu_reset <= reset;

    cpu : entity work.Kronos
        generic map (address_size => 19)
        port map (
            rs_mode => "01",                 -- warm restart (reads P from mem[0])
            halt    => '0',
            halted  => cpu_halted,
            idle    => cpu_idle,
            ireq    => cpu_ireq,
            clk_i   => clock,
            rst_i   => cpu_reset,
            adr_o   => wb_adr,
            dat_i   => wb_dat_i,
            dat_o   => wb_dat_o,
            we_o    => wb_we,
            stb_o   => wb_stb,
            cyc_o   => wb_cyc,
            ack_i   => wb_ack,
            err_i   => wb_err,
            lock_o  => wb_lock);

    -- address decode
    in_range    <= '1' when wb_adr(18 downto 10) = "000000000" else '0';  -- < RAM_WORDS (1024)
    stb_console <= '1' when (wb_cyc = '1' and wb_stb = '1' and wb_adr(18 downto 0) = "1111111000000000000") else '0';
    stb_mem     <= '1' when (wb_cyc = '1' and wb_stb = '1' and stb_console = '0') else '0';

    wb_ack <= ack_mem or ack_console;
    wb_err <= '0';
    wb_dat_i <= X"00000001" when stb_console = '1' else ram_dat_o;  -- console reads as "ready"

    -- single-port RAM: synchronous read + write share wb_adr (M4K inference)
    ram_wr_en <= '1' when (stb_mem = '1' and wb_we = '1' and in_range = '1') else '0';
    process (clock)
    begin
        if rising_edge(clock) then
            if ram_wr_en = '1' then
                internal_ram(conv_integer(wb_adr(9 downto 0))) <= wb_dat_o;
            end if;
            if in_range = '1' then
                ram_dat_o <= internal_ram(conv_integer(wb_adr(9 downto 0)));
            else
                ram_dat_o <= (others => '0');         -- out-of-range reads return 0
            end if;
        end if;
    end process;

    -- acks: memory one cycle after stb (M4K read latency); console immediately
    process (clock)
    begin
        if rising_edge(clock) then
            stb_mem_d1 <= stb_mem;
            if stb_mem = '1' and stb_mem_d1 = '1' then ack_mem <= '1'; else ack_mem <= '0'; end if;
            if stb_console = '1' and ack_console = '0' then ack_console <= '1'; else ack_console <= '0'; end if;
        end if;
    end process;

    -- sticky diagnostics
    process (clock)
    begin
        if rising_edge(clock) then
            if reset = '1' then
                diag_rd_code <= '0'; diag_wrote <= '0'; diag_idle <= '0';
            else
                if ram_dat_o = X"07F00012" then diag_rd_code <= '1'; end if;
                if stb_console = '1' and wb_we = '1' and wb_dat_o(7 downto 0) = X"23" then
                    diag_wrote <= '1';               -- '#'
                end if;
                if cpu_idle = '1' then diag_idle <= '1'; end if;
            end if;
        end if;
    end process;

    -- 9 status LEDs (polarity assumed active-high; if the board's LEDs are
    -- active-low, the heartbeat still proves life — invert here or in the .qsf).
    led(0) <= prescaler(23);     -- heartbeat (FPGA + clock alive)
    led(1) <= diag_rd_code;      -- CPU fetched the boot code (0x07F00012)
    led(2) <= diag_wrote;        -- CPU ran the booter (wrote '#')
    led(3) <= diag_idle;         -- CPU halted (booter completed)
    led(4) <= cpu_halted;
    led(5) <= reset;             -- lit while held in reset
    led(6) <= wb_cyc;            -- Wishbone bus activity (CPU is running)
    led(7) <= '0';
    led(8) <= '0';

end architecture Behaviour;
