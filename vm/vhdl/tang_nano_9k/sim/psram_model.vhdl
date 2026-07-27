library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- Behavioural model of ONE channel of the Gowin PSRAM_HS_2CH IP.
--
-- This is NOT a guess at the protocol. Every number here was measured on the
-- board in phase 1 (doc/DESIGN.md sections 2.0 and 2.1a), because the real core
-- is encrypted, its own reference driver is encrypted, and the reference
-- designs are online-only:
--
--   write   cmd_en for one cycle with cmd='1' and addr, wr_data beat 0 on the
--           SAME cycle, beats 1..7 on consecutive cycles. Beat i writes
--           halfwords addr+2i (from wr_data(15:0)) and addr+2i+1 (from
--           wr_data(31:16)) -- the low halfword is the LOWER address, proven
--           by reading 00050004 back at address 4.
--   read    cmd_en for one cycle with cmd='0' and addr; READ_LAT cycles later
--           rd_data_valid pulses for 8 consecutive beats, in order, STARTING AT
--           addr -- critical-word-first, no snapping to a 32-byte boundary.
--   mask    data_mask is ACTIVE LOW, per beat, one bit per byte.
--   spacing commands must be at least MIN_PERIOD cycles apart. The IP has NO
--           ready and NO busy output, so this is the user's responsibility by
--           construction.
--
-- ---------------------------------------------------------------------------
-- WHY THIS MODEL IS DELIBERATELY HOSTILE
--
-- sdram-open-row records a model that "would have accepted ANY version" of the
-- change it was supposed to validate. A model that only implements the happy
-- path is worse than none, because it converts an unverified design into a
-- green test run.
--
-- So the spacing rule is enforced the way the HARDWARE enforces it -- not with
-- a polite assertion that a passing testbench ignores, but by CORRUPTING the
-- transaction, exactly as the board did when phase 1 issued a read 16 cycles
-- after a write. A controller that violates the command period will therefore
-- FAIL in simulation instead of passing here and failing on silicon.
-- ============================================================================

entity psram_channel_model is
    generic (
        ADDR_BITS  : integer := 21;   -- 16-bit words; 2**21 x 2 B = 4 MB
        READ_LAT   : integer := 17;   -- measured: cmd_en -> first rd_data_valid
        MIN_PERIOD : integer := 18;   -- measured: 16 fails, 18 passes
        CALIB_CYC  : integer := 64;   -- shortened for simulation
        BURST_W    : integer := 8     -- 32-bit beats per burst: 8 = 32 B, 16 = 64 B
    );
    port (
        clk           : in  std_logic;
        rst_n         : in  std_logic;
        cmd           : in  std_logic;                      -- 0 read, 1 write
        cmd_en        : in  std_logic;
        addr          : in  std_logic_vector(ADDR_BITS-1 downto 0);
        wr_data       : in  std_logic_vector(31 downto 0);
        data_mask     : in  std_logic_vector(3 downto 0);   -- active LOW
        rd_data       : out std_logic_vector(31 downto 0);
        rd_data_valid : out std_logic;
        init_calib    : out std_logic
    );
end psram_channel_model;

architecture model of psram_channel_model is
    -- A process variable, NOT a signal array. cyclone-cache-cannot-work records
    -- sdram_model's signal array trying to allocate 31 GB; 2**21 halfwords as a
    -- variable is a few megabytes and simulates fine.
    type mem_t is array (0 to 2**ADDR_BITS - 1) of std_logic_vector(15 downto 0);

    signal calib_i : std_logic := '0';
begin

    init_calib <= calib_i;

    process (clk)
        variable mem       : mem_t;
        variable wr_left   : integer := 0;          -- write beats still expected
        variable wr_addr   : integer := 0;
        variable rd_pend   : integer := -1;         -- cycles until first beat
        variable rd_left   : integer := 0;
        variable rd_addr   : integer := 0;
        variable since_cmd : integer := 1000;       -- cycles since last cmd_en
        variable poisoned  : boolean := false;      -- this burst is corrupt
        variable calib_ctr : integer := 0;
        variable a         : integer;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                calib_ctr := 0; calib_i <= '0';
                wr_left := 0; rd_pend := -1; rd_left := 0;
                since_cmd := 1000; poisoned := false;
                rd_data_valid <= '0';
                rd_data <= (others => '0');
            else
                if calib_ctr < CALIB_CYC then
                    calib_ctr := calib_ctr + 1;
                else
                    calib_i <= '1';
                end if;

                if since_cmd < 1000 then since_cmd := since_cmd + 1; end if;
                rd_data_valid <= '0';

                -- ---------------------------------------------- new command
                if cmd_en = '1' then
                    if since_cmd < MIN_PERIOD then
                        -- The board does not politely stall here; it returns
                        -- corrupt data. Model that, and say so loudly.
                        report "psram_channel_model: COMMAND SPACING VIOLATION -- "
                             & integer'image(since_cmd) & " cycles since the last "
                             & "cmd_en, minimum is " & integer'image(MIN_PERIOD)
                             & ". The hardware corrupts the transaction; so does this."
                             severity error;
                        poisoned := true;
                    else
                        poisoned := false;
                    end if;
                    since_cmd := 0;

                    if cmd = '1' then
                        wr_left := BURST_W;
                        wr_addr := to_integer(unsigned(addr));
                        rd_pend := -1; rd_left := 0;
                    else
                        rd_pend := READ_LAT;
                        rd_addr := to_integer(unsigned(addr));
                        wr_left := 0;
                    end if;
                end if;

                -- ------------------------------------------------- write beats
                -- Beat 0 lands on the SAME cycle as cmd_en, which is why this
                -- runs after the command block above and not before it.
                if wr_left > 0 then
                    a := (wr_addr + 2*(BURST_W - wr_left)) mod 2**ADDR_BITS;
                    if poisoned then
                        -- corrupt rather than skip: a controller that violates
                        -- spacing must FAIL a data check, not silently no-op
                        mem(a)                          := (others => 'X');
                        mem((a + 1) mod 2**ADDR_BITS)   := (others => 'X');
                    else
                        if data_mask(0) = '0' then
                            mem(a)(7 downto 0)  := wr_data(7 downto 0);
                        end if;
                        if data_mask(1) = '0' then
                            mem(a)(15 downto 8) := wr_data(15 downto 8);
                        end if;
                        if data_mask(2) = '0' then
                            mem((a + 1) mod 2**ADDR_BITS)(7 downto 0)
                                := wr_data(23 downto 16);
                        end if;
                        if data_mask(3) = '0' then
                            mem((a + 1) mod 2**ADDR_BITS)(15 downto 8)
                                := wr_data(31 downto 24);
                        end if;
                    end if;
                    wr_left := wr_left - 1;
                end if;

                -- -------------------------------------------------- read beats
                if rd_pend > 0 then
                    rd_pend := rd_pend - 1;
                    if rd_pend = 0 then
                        rd_left := BURST_W;
                    end if;
                end if;

                if rd_left > 0 then
                    a := (rd_addr + 2*(BURST_W - rd_left)) mod 2**ADDR_BITS;
                    if poisoned then
                        rd_data <= (others => 'X');
                    else
                        rd_data <= mem((a + 1) mod 2**ADDR_BITS) & mem(a);
                    end if;
                    rd_data_valid <= '1';
                    rd_left := rd_left - 1;
                    if rd_left = 0 then rd_pend := -1; end if;
                end if;
            end if;
        end if;
    end process;

end architecture model;


-- ============================================================================
-- Two channels behind the real IP's exact port list, so this is a drop-in
-- substitution for PSRAM_Memory_Interface_HS_2CH_Top in simulation. The port
-- names, widths and order are copied from the generated instantiation template.
--
-- The psram pins themselves are stubbed: the PHY is not modelled and CANNOT be,
-- which is precisely why phase 1 existed and why the acceptance gate for
-- anything touching the PHY is hardware, not this file.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.psram_cfg.all;

entity PSRAM_Memory_Interface_HS_2CH_Top is
    port (
        clk             : in  std_logic;
        rst_n           : in  std_logic;
        memory_clk      : in  std_logic;
        pll_lock        : in  std_logic;
        O_psram_ck      : out std_logic_vector(1 downto 0);
        O_psram_ck_n    : out std_logic_vector(1 downto 0);
        IO_psram_rwds   : inout std_logic_vector(1 downto 0);
        O_psram_reset_n : out std_logic_vector(1 downto 0);
        IO_psram_dq     : inout std_logic_vector(15 downto 0);
        O_psram_cs_n    : out std_logic_vector(1 downto 0);
        init_calib0     : out std_logic;
        init_calib1     : out std_logic;
        clk_out         : out std_logic;
        cmd0, cmd1      : in  std_logic;
        cmd_en0, cmd_en1: in  std_logic;
        addr0, addr1    : in  std_logic_vector(20 downto 0);
        wr_data0        : in  std_logic_vector(31 downto 0);
        wr_data1        : in  std_logic_vector(31 downto 0);
        rd_data0        : out std_logic_vector(31 downto 0);
        rd_data1        : out std_logic_vector(31 downto 0);
        rd_data_valid0  : out std_logic;
        rd_data_valid1  : out std_logic;
        data_mask0      : in  std_logic_vector(3 downto 0);
        data_mask1      : in  std_logic_vector(3 downto 0)
    );
end PSRAM_Memory_Interface_HS_2CH_Top;

architecture model of PSRAM_Memory_Interface_HS_2CH_Top is
    signal ps_clk : std_logic;
begin
    -- clk_out is memory_clk/2 on hardware (CLKDIV DIV_MODE="2", and measured:
    -- FRQM 165.857 MHz, FRQP 82.93 MHz). The testbench drives memory_clk at
    -- twice the intended user rate and this halves it, so the controller sees
    -- the same relationship it will on silicon.
    process (memory_clk)
        variable t : std_logic := '0';
    begin
        if rising_edge(memory_clk) then
            t := not t;
        end if;
        ps_clk <= t;
    end process;

    clk_out <= ps_clk;

    ch0 : entity work.psram_channel_model
        generic map (BURST_W => work.psram_cfg.BURST_W)
        port map (clk => ps_clk, rst_n => rst_n,
                  cmd => cmd0, cmd_en => cmd_en0, addr => addr0,
                  wr_data => wr_data0, data_mask => data_mask0,
                  rd_data => rd_data0, rd_data_valid => rd_data_valid0,
                  init_calib => init_calib0);

    ch1 : entity work.psram_channel_model
        generic map (BURST_W => work.psram_cfg.BURST_W)
        port map (clk => ps_clk, rst_n => rst_n,
                  cmd => cmd1, cmd_en => cmd_en1, addr => addr1,
                  wr_data => wr_data1, data_mask => data_mask1,
                  rd_data => rd_data1, rd_data_valid => rd_data_valid1,
                  init_calib => init_calib1);

    O_psram_ck      <= (others => '0');
    O_psram_ck_n    <= (others => '1');
    O_psram_cs_n    <= (others => '1');
    O_psram_reset_n <= (others => '1');
    IO_psram_dq     <= (others => 'Z');
    IO_psram_rwds   <= (others => 'Z');

end architecture model;
