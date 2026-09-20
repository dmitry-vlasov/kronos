library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- The ORIGINAL July-2026 sd_reader (commit e07ed6b: ACMD41 with HCS, no card
-- version logic, no ACMD41 timeout) against sd_model_strict.
--
-- On the board that reader, with the 4 GB card, sat "at init_ph=3 (ACMD41) with
-- R1=0x01 for ever": every command was answered, the card just never left idle.
-- The strict model explains it from one rule (N_RC, see the model): the reader
-- sends ACMD41 in the clock after CMD55's R1, the card misses the first byte
-- (0x69), and what is left -- 40 00 00 00 77 FF -- is a well-formed CMD0. So the
-- card is reset to idle by every "ACMD41" and truthfully answers 0x01.
--
-- This bench checks the card's side of that story: not one correctly framed
-- ACMD41 ever arrives, while CMD0s pile up. It needs the old reader, which
-- run_sd_checks.sh takes from git.

entity tb_sd_strict_july is
end tb_sd_strict_july;

architecture sim of tb_sd_strict_july is
    constant PERIOD : time := 46561 ps;
    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;
    signal ready, error, data_valid : std_logic;
    signal data  : std_logic_vector(7 downto 0);
    signal sclk, scs, smosi, smiso : std_logic;
    signal c_ready : std_logic;
    signal c_viol, c_swal, c_ill, c_cmd0, c_acmd, c_wsec, c_wsum, c_wcount : integer;
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    dut : entity work.sd_reader
        generic map (CLK_DIV => 4, POLL_MAX => 3000)
        port map (clk => clk, reset => reset, rd_req => '0', lba => (others => '0'),
                  data => data, data_valid => data_valid, ready => ready, error => error,
                  sd_clk => sclk, sd_cs => scs, sd_mosi => smosi, sd_miso => smiso);

    card : entity work.sd_model_strict
        port map (sclk => sclk, cs => scs, mosi => smosi, miso => smiso,
                  dbg_ready => c_ready, dbg_viol => c_viol, dbg_swallowed => c_swal,
                  dbg_illegal => c_ill, dbg_cmd0 => c_cmd0, dbg_acmd41 => c_acmd,
                  dbg_wsec => c_wsec, dbg_wsum => c_wsum, dbg_wcount => c_wcount);

    stim : process
    begin
        wait for PERIOD * 20;
        reset <= '0';
        wait for 20 ms;
        report "after 20 ms: ready=" & std_logic'image(ready) & " error=" & std_logic'image(error)
               & " | card: ready=" & std_logic'image(c_ready)
               & " cmd0=" & integer'image(c_cmd0) & " acmd41=" & integer'image(c_acmd)
               & " illegal=" & integer'image(c_ill)
               & " swallowed_bits=" & integer'image(c_swal) severity note;
        assert ready = '0' and error = '0' and c_ready = '0'
            report "FAIL: expected an endless init loop" severity failure;
        assert c_acmd = 0
            report "FAIL: the card did see an ACMD41" severity failure;
        assert c_cmd0 > 20
            report "FAIL: ACMD41 was not being taken for CMD0" severity failure;
        report "*** PASS: July reader loops for ever -- the card sees CMD0, never ACMD41 ***"
            severity note;
        done <= true;
        wait;
    end process;
end sim;
