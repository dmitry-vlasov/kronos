library ieee;
use ieee.std_logic_1164.all;

-- M3a sim: OneChipBookM3 boots from the (modelled) SD card into SDRAM.
-- sd_model_boot serves the real boot image (boot.dec), sd_boot_loader reads it,
-- the bridge writes it into the SDRAM model, and the CPU boots out of SDRAM.

entity tb_onechip_m3 is
end tb_onechip_m3;

architecture sim of tb_onechip_m3 is
    signal clk   : std_logic := '0';
    signal rst_n : std_logic := '1';
    signal led   : std_logic_vector(8 downto 0);

    signal sd_sclk, sd_mosi, sd_cs, sd_miso : std_logic;
    signal a  : std_logic_vector(12 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(15 downto 0);
    signal cke, csn, rasn, casn, wen, dqml, dqmh, sclk : std_logic;
begin
    clk <= not clk after 18.5 ns;

    dut : entity work.OneChipBookM3
        generic map (RESET_CYCLES => 20, SD_T_INIT => 20, SD_T_REFI => 400,
                     SD_READ_LAT => 4, SD_CLK_DIV => 2)
        port map (clk => clk, rst_n => rst_n, led => led,
                  sd_sclk => sd_sclk, sd_mosi => sd_mosi, sd_cs => sd_cs, sd_miso => sd_miso,
                  sd_a => a, sd_ba => ba, sd_dq => dq, sd_cke => cke,
                  sd_cs_n => csn, sd_ras_n => rasn, sd_cas_n => casn, sd_we_n => wen,
                  sd_dqml => dqml, sd_dqmh => dqmh, sd_clk => sclk);

    card : entity work.sd_model_boot
        port map (sclk => sd_sclk, cs => sd_cs, mosi => sd_mosi, miso => sd_miso);

    ram : entity work.sdram_model
        port map (clk => clk, a => a, ba => ba, dq => dq, cke => cke,
                  cs_n => csn, ras_n => rasn, cas_n => casn, we_n => wen, dqml => dqml, dqmh => dqmh);

    check : process
    begin
        -- led2=SD read done, led3=copied to SDRAM, led4=fetched, led5=wrote#, led6=halted, led7=fail
        wait until led(3) = '1' for 12 ms;
        assert led(3) = '1' report "FAIL: SD boot never loaded into SDRAM (fail=" & std_logic'image(led(7)) & ")" severity failure;
        report "*** boot sector loaded from SD into SDRAM, CPU released ***" severity note;

        wait until led(5) = '1' for 8 ms;
        assert led(5) = '1' report "FAIL: CPU never wrote '#' (did not boot from SD->SDRAM)" severity failure;
        wait until led(6) = '1' for 8 ms;
        assert led(6) = '1' report "FAIL: CPU never halted" severity failure;

        report "*** PASS: Kronos booted from SD card into SDRAM -- SDdone=" & std_logic'image(led(2)) &
               " copied=" & std_logic'image(led(3)) & " fetched=" & std_logic'image(led(4)) &
               " wrote#=" & std_logic'image(led(5)) & " halted=" & std_logic'image(led(6)) & " ***" severity note;
        wait;
    end process;
end sim;
