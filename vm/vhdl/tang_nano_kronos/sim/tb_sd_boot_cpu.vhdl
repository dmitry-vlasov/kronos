-- Integrated boot-from-SD test: microSD card (serving the real boot.img) ->
-- sd_boot_loader -> internal_ram -> Kronos CPU. Reproduces the EXACT boot path
-- wired into TangNano9KBoard.vhdl (the BS_* state machine + RAM write mux) and
-- proves the CPU boots the SD-loaded image (prints "#booter...").

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity tb_sd_boot_cpu is
end tb_sd_boot_cpu;

architecture behavior of tb_sd_boot_cpu is

    component Kronos
        generic (address_size : integer := 19);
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

    signal clk       : std_logic := '0';
    signal sys_reset : std_logic := '1';
    signal cpu_reset : std_logic;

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

    -- Boot FSM (exact copy of the BS_* machine in TangNano9KBoard.vhdl)
    type boot_st_t is (BS_SD, BS_SD_RB, BS_ROM, BS_ROM_RB, BS_RUN);
    signal boot_st      : boot_st_t := BS_SD;
    signal boot_done    : std_logic := '0';
    signal boot_count   : std_logic_vector(9 downto 0) := (others => '0');
    signal boot_writing : std_logic := '0';
    signal boot_wr_addr : std_logic_vector(11 downto 0) := (others => '0');
    signal boot_rom_data : std_logic_vector(31 downto 0);
    signal boot_data_hold : std_logic_vector(31 downto 0) := (others => '0');
    signal boot_settle    : integer range 0 to 7 := 0;
    constant SETTLE_CYCLES : integer := 3;
    signal rb_cnt   : integer range 0 to 15 := 0;

    -- SD loader interface
    signal loader_wr_addr : std_logic_vector(8 downto 0);
    signal loader_wr_data : std_logic_vector(31 downto 0);
    signal loader_wr_en   : std_logic;
    signal loader_done    : std_logic;
    signal loader_fail    : std_logic;
    signal sd_clk, sd_cs, sd_mosi, sd_miso : std_logic;

    signal ram_wr_en   : std_logic;
    signal ram_wr_addr : std_logic_vector(11 downto 0);
    signal ram_wr_data : std_logic_vector(31 downto 0);

    type ram_type is array (0 to 4095) of std_logic_vector(31 downto 0);
    signal internal_ram : ram_type := (others => (others => '0'));
    signal ram_dat_o    : std_logic_vector(31 downto 0);

    signal stb_mem    : std_logic;
    signal stb_mem_d1 : std_logic := '0';
    signal ack_mem    : std_logic;

    constant clk_period : time := 37 ns;

    signal sim_done    : boolean := false;
    signal cycle_count : integer := 0;
    signal console_len : integer := 0;
    signal console_str : string(1 to 48) := (others => ' ');
    signal load_checked : boolean := false;

    function to_hex(v : std_logic_vector(31 downto 0)) return string is
        constant hc : string(1 to 16) := "0123456789ABCDEF";
        variable s  : string(1 to 8);
    begin
        for i in 0 to 7 loop
            s(i+1) := hc(conv_integer(unsigned(v(31-4*i downto 28-4*i))) + 1);
        end loop;
        return s;
    end function;

begin

    cpu_reset <= sys_reset or not boot_done;

    uut: Kronos
        generic map (address_size => 19)
        port map (
            rs_mode => "01", halt => '0', halted => cpu_halted, idle => cpu_idle,
            ireq => "0000", clk_i => clk, rst_i => cpu_reset,
            adr_o => wb_adr, dat_i => wb_dat_i, dat_o => wb_dat_o,
            we_o => wb_we, stb_o => wb_stb, cyc_o => wb_cyc,
            ack_i => wb_ack, err_i => wb_err, lock_o => wb_lock);

    stb_mem <= wb_stb when wb_adr(18 downto 12) = "0000000" else '0';
    wb_err <= '0';

    -- BootROM (present in the design; unused when the SD card loads OK)
    boot_rom_inst : entity work.BootROM
        port map (clock => clk, en => '1', addr => boot_count(8 downto 0), data => boot_rom_data);

    -- SD boot loader + card serving the real boot.img
    sd_loader : entity work.sd_boot_loader
        generic map (NUM_SECTORS => 4, CLK_DIV => 2)
        port map (clk => clk, reset => sys_reset,
                  wr_addr => loader_wr_addr, wr_data => loader_wr_data, wr_en => loader_wr_en,
                  done => loader_done, fail => loader_fail,
                  sd_clk => sd_clk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    card : entity work.sd_model_boot
        port map (sclk => sd_clk, cs => sd_cs, mosi => sd_mosi, miso => sd_miso);

    -- RAM write mux (exact copy of the integration)
    ram_wr_en <= loader_wr_en when boot_st = BS_SD
                 else boot_writing when boot_st = BS_ROM
                 else '1' when (boot_st = BS_RUN and stb_mem = '1' and wb_we = '1' and wb_adr(18 downto 12) = "0000000")
                 else '0';
    ram_wr_addr <= ("000" & loader_wr_addr) when boot_st = BS_SD
                   else boot_wr_addr when (boot_st = BS_ROM or boot_st = BS_ROM_RB)
                   else "000000000110" when boot_st = BS_SD_RB
                   else wb_adr(11 downto 0);
    ram_wr_data <= loader_wr_data when boot_st = BS_SD
                   else boot_data_hold when boot_st = BS_ROM
                   else wb_dat_o;

    -- Boot state machine (exact copy of the integration)
    process (clk)
    begin
        if rising_edge(clk) then
            if sys_reset = '1' then
                boot_st <= BS_SD; boot_done <= '0'; boot_count <= (others => '0');
                boot_settle <= 0; boot_writing <= '0'; boot_wr_addr <= (others => '0');
                boot_data_hold <= (others => '0'); ack_mem <= '0'; stb_mem_d1 <= '0'; rb_cnt <= 0;
            else
                case boot_st is
                    when BS_SD =>
                        boot_writing <= '0';
                        if loader_fail = '1' then
                            boot_st <= BS_ROM; boot_count <= (others => '0'); boot_settle <= 0;
                        elsif loader_done = '1' then
                            boot_st <= BS_SD_RB; rb_cnt <= 0;
                        end if;
                        ack_mem <= '0';
                    when BS_SD_RB =>
                        if rb_cnt < 8 then rb_cnt <= rb_cnt + 1;
                        else boot_st <= BS_RUN; boot_done <= '1'; end if;
                        ack_mem <= '0';
                    when BS_ROM =>
                        if boot_settle < SETTLE_CYCLES then
                            boot_settle <= boot_settle + 1; boot_writing <= '0';
                        else
                            boot_data_hold <= boot_rom_data;
                            boot_wr_addr <= "000" & boot_count(8 downto 0);
                            boot_writing <= '1'; boot_settle <= 0;
                            if boot_count = "1000000000" then
                                boot_st <= BS_ROM_RB; boot_writing <= '0';
                                boot_wr_addr <= "000000000110"; rb_cnt <= 0;
                            else boot_count <= boot_count + 1; end if;
                        end if;
                        ack_mem <= '0';
                    when BS_ROM_RB =>
                        boot_writing <= '0';
                        if rb_cnt < 8 then rb_cnt <= rb_cnt + 1;
                        else boot_st <= BS_RUN; boot_done <= '1'; end if;
                        ack_mem <= '0';
                    when BS_RUN =>
                        stb_mem_d1 <= stb_mem;
                        if stb_mem = '1' and stb_mem_d1 = '1' then ack_mem <= '1';
                        else ack_mem <= '0'; end if;
                end case;
            end if;
        end if;
    end process;

    -- RAM: synchronous read+write, single shared address (BSRAM pattern)
    process (clk)
    begin
        if rising_edge(clk) then
            if ram_wr_en = '1' then
                internal_ram(conv_integer(ram_wr_addr)) <= ram_wr_data;
            end if;
            if boot_done = '0' or wb_adr(18 downto 12) = "0000000" then
                ram_dat_o <= internal_ram(conv_integer(ram_wr_addr));
            else
                ram_dat_o <= (others => '0');
            end if;
        end if;
    end process;

    wb_ack <= ack_mem when wb_adr(18 downto 0) /= "1111111000000000000" else wb_stb;
    wb_dat_i <= X"00000001" when wb_adr(18 downto 0) = "1111111000000000000" else ram_dat_o;

    clk_process: process
    begin
        while not sim_done loop
            clk <= '0'; wait for clk_period/2;
            clk <= '1'; wait for clk_period/2;
        end loop;
        wait;
    end process;

    reset_process: process
    begin
        sys_reset <= '1'; wait for 200 ns; sys_reset <= '0';
        report "reset released; SD boot starting" severity note;
        wait;
    end process;

    -- Verify the SD-loaded RAM, capture console, detect completion
    monitor: process(clk)
        variable c : character;
    begin
        if rising_edge(clk) then
            -- when the load+selftest finishes, check the image landed correctly
            if boot_done = '1' and not load_checked then
                load_checked <= true;
                report "*** boot load complete. Verifying RAM image:" severity note;
                report "***   mem[0]   = 0x" & to_hex(internal_ram(0))   & " (want 00000090)" severity note;
                report "***   mem[6]   = 0x" & to_hex(internal_ram(6))   & " (want 07F00012)" severity note;
                report "***   mem[144] = 0x" & to_hex(internal_ram(144)) & " (want 000001B1)" severity note;
                report "***   mem[433] = 0x" & to_hex(internal_ram(433)) & " (want 00000006)" severity note;
                assert internal_ram(0)   = X"00000090" report "FAIL: mem[0] wrong"   severity failure;
                assert internal_ram(6)   = X"07F00012" report "FAIL: mem[6] wrong"   severity failure;
                assert internal_ram(144) = X"000001B1" report "FAIL: mem[144] wrong" severity failure;
                assert internal_ram(433) = X"00000006" report "FAIL: mem[433] wrong" severity failure;
                report "*** RAM image matches boot.img (SD load verified) ***" severity note;
            end if;

            if cpu_reset = '0' then
                cycle_count <= cycle_count + 1;

                -- console capture (writes to 0x7F000)
                if wb_stb = '1' and wb_we = '1' and wb_adr(18 downto 0) = "1111111000000000000" then
                    c := character'val(conv_integer(unsigned(wb_dat_o(7 downto 0))));
                    report "*** CONSOLE: '" & c & "'" severity note;
                    if console_len < 48 then
                        console_str(console_len + 1) <= c;
                        console_len <= console_len + 1;
                    end if;
                end if;

                if cpu_idle = '1' then
                    report "*** CPU IDLE at cycle " & integer'image(cycle_count) & " ***" severity note;
                    report "*** CONSOLE OUTPUT: [" & console_str & "]" severity note;
                    assert console_str(1) = '#'
                        report "FAIL: console did not begin with '#'" severity failure;
                    assert console_str(1 to 7) = "#booter"
                        report "FAIL: console did not begin with '#booter'" severity failure;
                    report "*** PASS: CPU booted from SD and printed the booter banner ***" severity note;
                    sim_done <= true;
                end if;

                if cycle_count > 300000 then
                    report "*** TIMEOUT (no IDLE). console so far: [" & console_str & "]" severity failure;
                    sim_done <= true;
                end if;
            end if;
        end if;
    end process;

end behavior;
