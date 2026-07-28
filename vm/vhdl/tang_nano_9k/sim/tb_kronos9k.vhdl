library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Boot the real Excelsior chain on the Tang Nano 9K design, in GHDL.
--
-- Hardware said: PSRAM calibrated, boot sector loaded, CPU released and
-- running, and NOT ONE BYTE on the console. That is the failure mode a
-- simulation finds and a board does not -- the board has six LEDs and a silent
-- UART, while here every internal signal is visible.
--
-- The PSRAM IP is replaced by sim/psram_model.vhdl, which encodes the protocol
-- phase 1 measured on this very board. So this cannot validate the PHY -- that
-- is what phase 1 was for -- but it can validate everything built on top of it,
-- which is exactly where the missing console output must be.
entity tb_kronos9k is
end tb_kronos9k;

architecture tb of tb_kronos9k is
    signal clk27 : std_logic := '0';
    signal rst_n : std_logic := '0';
    signal led   : std_logic_vector(5 downto 0);
    signal txd, rxd : std_logic;
    signal sclk, mosi, cs, miso : std_logic;
    signal dq   : std_logic_vector(15 downto 0);
    signal rwds : std_logic_vector(1 downto 0);
    signal ck, ckn, csn, prstn : std_logic_vector(1 downto 0);
    signal done : boolean := false;
    signal tx_edges : integer := 0;
begin
    clk27 <= not clk27 after 18.5 ns when not done else '0';
    rxd   <= '1';

    -- BOOT_DELAY_S => 0 is not cosmetic. The top level holds the CPU in reset
    -- for BOOT_DELAY_S seconds so a hardware capture cannot miss the console
    -- window -- but simulation inherits the same file, and 5 seconds is 135
    -- million clocks of GHDL that no run here will ever reach. Left at its
    -- hardware default, every simulation would show a CPU that never starts
    -- and report it as silence, which is indistinguishable from the bug being
    -- hunted. The hold is a hardware-observation aid; sim has no such problem.
    -- RAM_TOP_BLK => 2 sizes 512 KB instead of 7.75 MB. memory_top() writes and
    -- reads back every word below RAM_TOP, so the hardware value costs ~2.4
    -- simulated seconds before the booter prints its first character -- which
    -- is why every run here has been "silent" regardless of configuration, in
    -- BOTH the cached and the bypassed build. 512 KB is the OneChipBook's own
    -- reference point: it printed "512KB memory" at 155.8 ms and reached
    -- "Loaded OK" at 352.8 ms. Same CPU, same cache, same PSRAM path.
    dut : entity work.TangNano9K
        generic map (BOOT_DELAY_S => 0, RAM_TOP_BLK => 2)
        port map (clk_27mhz => clk27, btn_reset => rst_n, led => led,
                  uart_txd => txd, uart_rxd => rxd,
                  sd_clk => sclk, sd_mosi => mosi, sd_cs => cs, sd_miso => miso,
                  O_psram_ck => ck, O_psram_ck_n => ckn, O_psram_cs_n => csn,
                  O_psram_reset_n => prstn, IO_psram_dq => dq,
                  IO_psram_rwds => rwds);

    card : entity work.sd_model_xd0
        port map (sclk => sclk, mosi => mosi, cs => cs, miso => miso);

    rst_n <= '0', '1' after 2 us;

    -- Decode the console the same way a host terminal would, so the report is
    -- the text the OS actually emits rather than a waveform to squint at.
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

    -- INSTRUMENT VALIDATION. Every run so far has reported zero console lines,
    -- including the known-good 2-way control -- which means I have never seen
    -- this monitor decode anything and cannot tell "the design is silent" from
    -- "the monitor is broken". Count raw txd edges: if the DL11 is transmitting
    -- at all, this moves.
    edges : process (txd)
    begin
        if txd'event then tx_edges <= tx_edges + 1; end if;
    end process;

    watch : process
    begin
        wait for 5 ms;
        report "txd_edges=" & integer'image(tx_edges)
             & " LED calib=" & std_logic'image(led(0))
             & " boot=" & std_logic'image(led(1))
             & " fail=" & std_logic'image(led(2))
             & " halt=" & std_logic'image(led(5));
    end process;
end architecture tb;
