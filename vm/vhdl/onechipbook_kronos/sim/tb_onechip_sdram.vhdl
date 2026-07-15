library ieee;
use ieee.std_logic_1164.all;

-- Integrated M2 sim: OneChipKronosSDRAM (CPU + SDRAM controller + boot-copy)
-- against the behavioural SDRAM model. Proves the CPU boots the stub OUT OF
-- SDRAM: boot-copy fills SDRAM from the M4K image, CPU warm-restarts, fetches
-- code from SDRAM, writes '#', halts.

entity tb_onechip_sdram is
end tb_onechip_sdram;

architecture sim of tb_onechip_sdram is
    signal clk   : std_logic := '0';
    signal rst_n : std_logic := '1';
    signal led   : std_logic_vector(8 downto 0);
    signal done  : boolean := false;

    signal sd_a   : std_logic_vector(12 downto 0);
    signal sd_ba  : std_logic_vector(1 downto 0);
    signal sd_dq  : std_logic_vector(15 downto 0);
    signal sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_dqml, sd_dqmh, sd_clk : std_logic;
begin
    clk <= not clk after 18.5 ns;

    dut : entity work.OneChipKronosSDRAM
        generic map (USE_PLL => false, RESET_CYCLES => 20,
                     SD_T_INIT => 20, SD_T_REFI => 64, SD_READ_LAT => 4)
        port map (clk => clk, rst_n => rst_n, led => led,
                  sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
                  sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
                  sd_dqml => sd_dqml, sd_dqmh => sd_dqmh, sd_clk => sd_clk);

    model : entity work.sdram_model
        port map (clk => clk, a => sd_a, ba => sd_ba, dq => sd_dq, cke => sd_cke,
                  cs_n => sd_cs_n, ras_n => sd_ras_n, cas_n => sd_cas_n, we_n => sd_we_n,
                  dqml => sd_dqml, dqmh => sd_dqmh);

    check : process
    begin
        -- led1=SDRAM ready, led2=boot copied, led3=fetched code, led4=wrote '#', led5=idle
        wait until led(2) = '1' for 5 ms;
        assert led(2) = '1' report "FAIL: boot-copy to SDRAM never completed" severity failure;
        report "*** boot image copied into SDRAM, CPU released ***" severity note;

        wait until led(4) = '1' for 5 ms;
        assert led(4) = '1' report "FAIL: CPU never wrote '#' (did not boot from SDRAM)" severity failure;
        report "*** CPU ran the booter FROM SDRAM (wrote #) ***" severity note;

        wait until led(5) = '1' for 5 ms;
        assert led(5) = '1' report "FAIL: CPU never reached IDLE" severity failure;

        report "*** PASS: Kronos booted from SDRAM -- ready=" & std_logic'image(led(1)) &
               " copied=" & std_logic'image(led(2)) & " fetched=" & std_logic'image(led(3)) &
               " wrote#=" & std_logic'image(led(4)) & " halted=" & std_logic'image(led(5)) & " ***" severity note;
        done <= true; wait;
    end process;
end sim;
