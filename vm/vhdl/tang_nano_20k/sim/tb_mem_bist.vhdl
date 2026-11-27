library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- mem_bist against sdram20k and the strict SDRAM model: N_PASS passes over
-- 2**N_BITS words, the report lines printed as they come. run_mem_bist.sh
-- checks a clean run and negative controls (capture a cycle late/early)
-- that must make the BIST report wrong words.
entity tb_mem_bist is
    generic (N_BITS : integer := 13; N_PASS : integer := 2; CAP_ADJ : integer := 0;
             TIGHT : boolean := true;
             CLK_HZ : integer := 30857142);   -- 46285714: the 46 MHz build (2026-11-27)
end tb_mem_bist;

architecture tb of tb_mem_bist is
    constant PERIOD : time := (1000000000 / (CLK_HZ / 1000)) * 1 ps;
    signal clk, dclk : std_logic := '0';
    signal reset : std_logic := '1';
    signal adr : std_logic_vector(20 downto 0);
    signal di, do : std_logic_vector(31 downto 0);
    signal we, stb, ack, ready : std_logic;
    signal cke, csn, rasn, casn, wen : std_logic;
    signal dqm : std_logic_vector(3 downto 0);
    signal a : std_logic_vector(10 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(31 downto 0);
    signal txb : std_logic_vector(7 downto 0);
    signal txs, txack : std_logic := '0';
    signal done : boolean := false;
begin
    clk  <= not clk after PERIOD / 2 when not done else '0';
    dclk <= not clk;

    ctl : entity work.sdram20k
        generic map (CLK_HZ => CLK_HZ, CAP_ADJ => CAP_ADJ)
        port map (clk => clk, reset => reset,
                  wb_adr => adr, wb_dat_i => di, wb_dat_o => do, wb_we => we,
                  wb_stb => stb, wb_cyc => stb, wb_ack => ack, ready => ready,
                  stat_req => open, stat_hit => open,
                  sd_cke => cke, sd_cs_n => csn, sd_ras_n => rasn,
                  sd_cas_n => casn, sd_we_n => wen, sd_dqm => dqm,
                  sd_a => a, sd_ba => ba, sd_dq => dq);

    dev : entity work.sdram20k_model
        port map (clk => dclk, cke => cke, cs_n => csn, ras_n => rasn,
                  cas_n => casn, we_n => wen, dqm => dqm, a => a, ba => ba,
                  dq => dq);

    dut : entity work.mem_bist
        generic map (N_BITS => N_BITS, TIGHT => TIGHT)
        port map (clk => clk, reset => reset, ready => ready,
                  wb_adr => adr, wb_dat_o => di, wb_dat_i => do, wb_we => we,
                  wb_stb => stb, wb_ack => ack,
                  tx_ready => '1', tx_ack => txack, tx_byte => txb, tx_stb => txs);

    -- a console that takes every offered byte at once
    process (clk)
        variable line : string(1 to 80);
        variable n, lines : natural := 0;
    begin
        if rising_edge(clk) then
            txack <= txs and not txack;
            if txs = '1' and txack = '0' then
                if txb = x"0A" then
                    if n > 0 then
                        report "BIST " & line(1 to n);
                        lines := lines + 1;
                        if lines = N_PASS then done <= true; end if;
                    end if;
                    n := 0;
                elsif txb /= x"0D" and n < 80 then
                    n := n + 1; line(n) := character'val(to_integer(unsigned(txb)));
                end if;
            end if;
        end if;
    end process;

    reset <= '0' after 10 * PERIOD;
end tb;
