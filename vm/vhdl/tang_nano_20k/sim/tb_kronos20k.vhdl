library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Boot the real Excelsior chain on the Tang Nano 20K design in GHDL: the
-- whole top level, the SD card model holding the real boot volume
-- (onechipbook_kronos/sim/xd0.dec) and the STRICT SDRAM model clocked from
-- O_sdram_clk, so every memory access of the boot also passes the protocol
-- and timing checks. Console bytes are decoded at 57600 into CONSOLE: lines.
--
-- BOOT_DELAY_S => 0 (the hold is a hardware-observation aid) and a small
-- RAM_TOP_BLK: memory_top() writes and reads back all of RAM before the
-- booter prints anything, so 7.75 MB would take simulated seconds.
--
-- WITH_HOST: a live bus master on the slot -- the bench exerciser as node 0
-- (BCLK = 13.5 MHz from its own 27 MHz clock, packets to node 1 all the time).
-- The 20K's node is alive, unarmed and refusing while the OS boots, so the
-- boot must look exactly as without it. Without WITH_HOST, BCLK stays low and
-- the node must keep every pin high-Z (checked at the end).
entity tb_kronos20k is
    generic (RAM_TOP_BLK : integer := 2; WITH_HOST : boolean := false;
             PREFETCH : integer := 0;     -- the prefetching fetcher (run_boot_sim.sh FETCH=1)
             FUSE     : integer := 0;     -- the imm8 fuse (run_boot_sim.sh FUSE=1)
             TAKE     : integer := 0;     -- the branch commits (run_boot_sim.sh TAKE=1)
             TRACE_INSTR : boolean := false;  -- "TRI <pc> <op>" per dispatch (TRI=1)
             TRI_FROM_MS : integer := 0; TRI_TO_MS : integer := 0;
             DSK_AT_MS : integer := 0;    -- > 0: send Ctrl-] then (disk_report)
             -- the CPU clock (2026-11-27): the top level's defaults, so a
             -- clock change can be booted here first (run_boot_sim.sh CLK=46)
             HANG_REPORT : boolean := false;   -- the top's debug report (run_boot_sim.sh HR=1)
             CLK_HZ : integer := 51000000; PLL_IDIV : integer := 8;
             PLL_FBDIV : integer := 16; PLL_ODIV : integer := 16;
             -- NOT the silicon pair (270 degrees, CAP_ADJ 1): the SDRAM model has
             -- no routing delay, so here the read is right where the 180-degree
             -- analysis puts it (sdram20k's CLOCKING note) -- the board needs the
             -- later capture because the SiP SDRAM's paths are 5-9 ns of fabric
             SDRAM_PSDA : string := "1000"; SDRAM_CAP_ADJ : integer := 0);
end tb_kronos20k;

architecture tb of tb_kronos20k is
    signal clk27 : std_logic := '0';
    signal led   : std_logic_vector(5 downto 0);
    signal txd, rxd : std_logic;
    signal sclk, mosi, cs, miso : std_logic;
    signal s_clk, s_cke, s_cs, s_cas, s_ras, s_we : std_logic;
    signal s_dqm : std_logic_vector(3 downto 0);
    signal s_a   : std_logic_vector(10 downto 0);
    signal s_ba  : std_logic_vector(1 downto 0);
    signal s_dq  : std_logic_vector(31 downto 0);
    signal tx_edges : integer := 0;
    -- the slot: every line pulled up, as on the motherboard
    signal bclk, frame_n, vld_n, rdy_n : std_logic := 'H';
    signal bd : std_logic_vector(7 downto 0) := (others => 'H');
    signal req_n, gnt_n : std_logic_vector(2 downto 1) := (others => 'H');
    signal h_tx_ok, h_tx_fail, h_rx_ok : std_logic_vector(15 downto 0);
    signal card_drove : boolean := false;
begin
    bclk <= 'H'; frame_n <= 'H'; vld_n <= 'H'; rdy_n <= 'H';
    bd <= (others => 'H'); req_n <= (others => 'H'); gnt_n <= (others => 'H');
    clk27 <= not clk27 after 18.5 ns;
    -- the console input: idle, or one Ctrl-] at DSK_AT_MS (disk_report's trigger)
    rx_drv : process
        constant bt : time := 17361 ns;   -- 57600 baud
        constant c  : std_logic_vector(7 downto 0) := x"1D";
    begin
        rxd <= '1';
        if DSK_AT_MS > 0 then
            wait for DSK_AT_MS * 1 ms;
            rxd <= '0'; wait for bt;                       -- start
            for i in 0 to 7 loop rxd <= c(i); wait for bt; end loop;
            rxd <= '1';                                    -- stop
        end if;
        wait;
    end process;

    dut : entity work.TangNano20K
        generic map (BOOT_DELAY_S => 0, RAM_TOP_BLK => RAM_TOP_BLK,
                     PREFETCH => PREFETCH, FUSE => FUSE, TAKE => TAKE,
                     TRACE_INSTR => TRACE_INSTR,
                     TRI_FROM_MS => TRI_FROM_MS, TRI_TO_MS => TRI_TO_MS,
                     CLK_HZ => CLK_HZ, PLL_IDIV => PLL_IDIV, HANG_REPORT => HANG_REPORT,
                     PLL_FBDIV => PLL_FBDIV, PLL_ODIV => PLL_ODIV,
                     SDRAM_PSDA => SDRAM_PSDA, SDRAM_CAP_ADJ => SDRAM_CAP_ADJ)
        port map (clk_27mhz => clk27,
                  vid_pclk => open, vid_hs => open, vid_vs => open, vid_vd => open, con_rx => '1', pa_en => open,
                  uart_txd => txd, uart_rxd => rxd,
                  sd_clk => sclk, sd_mosi => mosi, sd_cs => cs, sd_miso => miso,
                  O_sdram_clk => s_clk, O_sdram_cke => s_cke,
                  O_sdram_cs_n => s_cs, O_sdram_cas_n => s_cas,
                  O_sdram_ras_n => s_ras, O_sdram_wen_n => s_we,
                  O_sdram_dqm => s_dqm, O_sdram_addr => s_a,
                  O_sdram_ba => s_ba, IO_sdram_dq => s_dq,
                  bclk => bclk, bd => bd, frame_n => frame_n, vld_n => vld_n,
                  rdy_n => rdy_n, req_n => req_n(1), gnt_n => gnt_n(1));

    g_host : if WITH_HOST generate
        host : entity work.kbus_bench_top
            generic map (NODE_ID => 0, MASTER => true, BCLK_DIV => 1,
                         CLK_HZ => 27000000, GAP => 2000, DST_MASK => x"0002",
                         REPORT_PERIOD => 27000000)
            port map (clk => clk27, rst => '0', run => '1', uart_tx => open, led => open,
                      bclk => bclk, bd => bd, frame_n => frame_n, vld_n => vld_n,
                      rdy_n => rdy_n, req_n => req_n, gnt_n => gnt_n,
                      o_tx_ok => h_tx_ok, o_tx_fail => h_tx_fail, o_rx_ok => h_rx_ok,
                      o_rx_bad => open, o_rx_mis => open, o_rx_dup => open,
                      o_misuse => open, o_own => open, o_rdy_oe => open);
    end generate;
    g_nohost : if not WITH_HOST generate
        -- BCLK never runs: the card must never drive a single line
        process (bd, frame_n, vld_n, rdy_n, req_n)
        begin
            if bd /= "HHHHHHHH" or frame_n /= 'H' or vld_n /= 'H' or rdy_n /= 'H'
               or req_n(1) /= 'H' then
                if now > 0 ns and not card_drove then
                    report "DEADBUS card drove the dead bus: bd=" & std_logic'image(bd(0))
                         & std_logic'image(bd(7)) & " frame_n=" & std_logic'image(frame_n)
                         & " vld_n=" & std_logic'image(vld_n) & " rdy_n=" & std_logic'image(rdy_n)
                         & " req_n=" & std_logic'image(req_n(1));
                    card_drove <= true;
                end if;
            end if;
        end process;
    end generate;

    sdram : entity work.sdram20k_model
        port map (clk => s_clk, cke => s_cke, cs_n => s_cs, ras_n => s_ras,
                  cas_n => s_cas, we_n => s_we, dqm => s_dqm, a => s_a,
                  ba => s_ba, dq => s_dq);

    card : entity work.sd_model_xd0
        port map (sclk => sclk, mosi => mosi, cs => cs, miso => miso);

    mon : process
        variable bit_t : time := 17361 ns;   -- 57600 baud
        variable b : std_logic_vector(7 downto 0);
        variable l : string(1 to 120);
        variable n : integer := 0;
    begin
        loop
            wait until txd = '0';
            wait for bit_t / 2;
            for i in 0 to 7 loop
                wait for bit_t;
                b(i) := txd;
            end loop;
            wait for bit_t;
            if b = X"0A" or n = 120 then
                report "CONSOLE: " & l(1 to n);
                n := 0;
            elsif b /= X"0D" then
                n := n + 1;
                l(n) := character'val(to_integer(unsigned(b)));
            end if;
        end loop;
    end process;

    edges : process (txd)
    begin
        if txd'event then tx_edges <= tx_edges + 1; end if;
    end process;

    watch : process
    begin
        wait for 10 ms;
        report "HB txd_edges=" & integer'image(tx_edges)
             & " sdram_ready=" & std_logic'image(not led(0))
             & " boot=" & std_logic'image(not led(1))
             & " fail=" & std_logic'image(not led(2))
             & " cpu_held=" & std_logic'image(not led(4))
             & " | bus: card_drove_dead_bus=" & boolean'image(card_drove)
             & " host_tx_ok=" & integer'image(to_integer(unsigned(to_X01(h_tx_ok))))
             & " host_tx_fail=" & integer'image(to_integer(unsigned(to_X01(h_tx_fail))));
    end process;
end architecture tb;
