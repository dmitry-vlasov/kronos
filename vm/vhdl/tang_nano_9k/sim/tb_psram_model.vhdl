library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- ============================================================================
-- Tests the MODEL, not the controller.
--
-- run_psram_checks.sh mutation 3 tried to prove the model enforces the minimum
-- command period by shrinking the controller's MIN_PERIOD -- and the mutation
-- PASSED, because the controller's CDC round trip through the 27 MHz domain
-- already spaces commands far beyond 18 cycles no matter what MIN_PERIOD says.
-- The control was testing something that architecture cannot do.
--
-- So drive the model directly instead. If the model does not corrupt a
-- too-close command, then every "spacing is respected" claim made on the back
-- of a green simulation is worthless -- which is precisely the trap
-- sdram-open-row describes.
-- ============================================================================

entity tb_psram_model is
    generic (VIOLATE : boolean := false);
end tb_psram_model;

architecture tb of tb_psram_model is
    signal clk    : std_logic := '0';
    signal rst_n  : std_logic := '0';
    signal cmd, cmd_en : std_logic := '0';
    signal addr   : std_logic_vector(20 downto 0) := (others => '0');
    signal wdat   : std_logic_vector(31 downto 0) := (others => '0');
    signal mask   : std_logic_vector(3 downto 0) := "1111";
    signal rdat   : std_logic_vector(31 downto 0);
    signal rvalid : std_logic;
    signal calib  : std_logic;
    signal done   : boolean := false;
begin
    clk <= not clk after 6.03 ns when not done else '0';

    uut : entity work.psram_channel_model
        port map (clk => clk, rst_n => rst_n, cmd => cmd, cmd_en => cmd_en,
                  addr => addr, wr_data => wdat, data_mask => mask,
                  rd_data => rdat, rd_data_valid => rvalid, init_calib => calib);

    stim : process
        variable bad : integer := 0;

        procedure burst_write(a : integer) is
        begin
            wait until rising_edge(clk);
            cmd <= '1'; cmd_en <= '1'; mask <= "0000";
            addr <= std_logic_vector(to_unsigned(a, 21));
            wdat <= std_logic_vector(to_unsigned(16#1000# + 0, 32));
            wait until rising_edge(clk);
            cmd_en <= '0';
            for i in 1 to 7 loop
                wdat <= std_logic_vector(to_unsigned(16#1000# + i, 32));
                wait until rising_edge(clk);
            end loop;
            mask <= "1111";
        end procedure;

        procedure gap(n : integer) is
        begin
            for i in 1 to n loop wait until rising_edge(clk); end loop;
        end procedure;
    begin
        wait for 100 ns; rst_n <= '1';
        wait until calib = '1';

        burst_write(16#40#);

        -- The whole point: a legal gap, or a deliberately illegal one.
        if VIOLATE then
            gap(2);          -- far inside the 18-cycle minimum
        else
            gap(30);
        end if;

        wait until rising_edge(clk);
        cmd <= '0'; cmd_en <= '1';
        addr <= std_logic_vector(to_unsigned(16#40#, 21));
        wait until rising_edge(clk);
        cmd_en <= '0';

        for i in 0 to 7 loop
            loop wait until rising_edge(clk); exit when rvalid = '1'; end loop;
            if rdat /= std_logic_vector(to_unsigned(16#1000# + i, 32)) then
                bad := bad + 1;
            end if;
        end loop;

        if VIOLATE then
            if bad = 0 then
                report "tb_psram_model: MODEL IS TOO POLITE -- a command issued "
                     & "2 cycles after a burst returned clean data. The hardware "
                     & "corrupts it, so simulation would bless a broken design."
                     severity error;
            else
                report "tb_psram_model: PASS (violation was corrupted, as on hardware)"
                    severity note;
            end if;
        else
            if bad = 0 then
                report "tb_psram_model: PASS (legal spacing reads back clean)"
                    severity note;
            else
                report "tb_psram_model: FAIL -- legal spacing did not read back clean"
                    severity error;
            end if;
        end if;

        done <= true;
        wait;
    end process;
end architecture tb;
