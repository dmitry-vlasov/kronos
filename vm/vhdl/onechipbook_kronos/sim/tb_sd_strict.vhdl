library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- sd_reader against sd_model_strict: a card that uses the N_RC gap the SD spec
-- gives it (see the model's header). This is the bench for "a card that works
-- in every PC reader will not initialise on the board".
--
--   EXPECT=0  the reader must bring the card up, read and write sectors with
--             the right bytes, and never transmit inside an N_RC window nor
--             talk to a busy card (the model counts both).
--   EXPECT=1  the pre-fix reader: must reproduce what the 4 GB card showed on
--             the board in July 2026 -- CMD0 ok, CMD8 "illegal", CMD55 ok, then
--             error and never ready.
--   EXPECT=2  a card that stays busy for ever, or never answers CMD0: the
--             reader must give up with `error`, not hang (a hung reader is a
--             hung boot).
--
-- Run by run_sd_checks.sh, which feeds EXPECT=1 the pre-fix reader taken from
-- git by commit hash, so the failure stays reproducible after the fix.

entity tb_sd_strict is
    generic (
        EXPECT            : integer := 0;
        NRC_BITS          : integer := 8;
        NCR_BYTES         : integer := 2;
        SELECT_BUSY_BYTES : integer := 0;
        CMD0_DEAF         : integer := 0;
        SDHC              : boolean := true);
end tb_sd_strict;

architecture sim of tb_sd_strict is
    constant PERIOD : time := 46561 ps;      -- 21.47727 MHz

    signal clk   : std_logic := '0';
    signal reset : std_logic := '1';
    signal done  : boolean := false;

    signal rd_req, wr_req : std_logic := '0';
    signal wr_next : std_logic;
    signal wr_data : std_logic_vector(7 downto 0) := (others => '0');
    signal lba     : std_logic_vector(31 downto 0) := (others => '0');
    signal data    : std_logic_vector(7 downto 0);
    signal data_valid, ready, error : std_logic;
    signal flags   : std_logic_vector(5 downto 0);
    signal acmd_r1 : std_logic_vector(7 downto 0);

    signal sclk, scs, smosi, smiso : std_logic;
    signal c_ready : std_logic;
    signal c_viol, c_swal, c_ill, c_cmd0, c_acmd, c_wsec, c_wsum, c_wcount : integer;

    signal widx : integer := 0;

    function pat(s, i : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(
            ((s mod 65536) * 31 + i * 7 + (i / 256) * 3 + 5) mod 256, 8));
    end function;
    function wpat(i : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((i * 11 + 3 + (i / 256) * 64) mod 256, 8));
    end function;
begin
    clk <= not clk after PERIOD / 2 when not done else '0';

    dut : entity work.sd_reader
        generic map (CLK_DIV => 4, CLK_DIV_FAST => 2, POLL_MAX => 3000, ACMD_MAX => 40)
        port map (clk => clk, reset => reset, rd_req => rd_req,
                  wr_req => wr_req, wr_data => wr_data, wr_valid => '1', wr_next => wr_next,
                  lba => lba, data => data, data_valid => data_valid,
                  ready => ready, error => error,
                  sd_clk => sclk, sd_cs => scs, sd_mosi => smosi, sd_miso => smiso,
                  dbg_flags => flags, dbg_acmd_r1 => acmd_r1);

    card : entity work.sd_model_strict
        generic map (NRC_BITS => NRC_BITS, NCR_BYTES => NCR_BYTES,
                     SELECT_BUSY_BYTES => SELECT_BUSY_BYTES, CMD0_DEAF => CMD0_DEAF,
                     SDHC => SDHC)
        port map (sclk => sclk, cs => scs, mosi => smosi, miso => smiso,
                  dbg_ready => c_ready, dbg_viol => c_viol, dbg_swallowed => c_swal,
                  dbg_illegal => c_ill, dbg_cmd0 => c_cmd0, dbg_acmd41 => c_acmd,
                  dbg_wsec => c_wsec, dbg_wsum => c_wsum, dbg_wcount => c_wcount);

    -- the write source: advance one byte per wr_next strobe
    process (clk)
    begin
        if rising_edge(clk) then
            if wr_req = '1' then
                widx <= 0; wr_data <= wpat(0);
            elsif wr_next = '1' then
                widx <= widx + 1; wr_data <= wpat(widx + 1);
            end if;
        end if;
    end process;

    stim : process
        variable nbad : integer;
        variable esum : integer;

        procedure read_sector(s : integer) is
            variable n : integer := 0;
        begin
            wait until rising_edge(clk) and ready = '1';
            lba <= std_logic_vector(to_unsigned(s, 32)); rd_req <= '1';
            wait until rising_edge(clk);
            rd_req <= '0';
            nbad := 0;
            while n < 512 loop
                wait until rising_edge(clk) and (data_valid = '1' or error = '1');
                assert error = '0'
                    report "FAIL: reader error while reading sector " & integer'image(s)
                    severity failure;
                if data /= pat(s, n) then nbad := nbad + 1; end if;
                n := n + 1;
            end loop;
            assert nbad = 0
                report "FAIL: sector " & integer'image(s) & ": "
                       & integer'image(nbad) & " wrong bytes" severity failure;
            report "  read  sector " & integer'image(s) & ": 512 bytes ok" severity note;
        end procedure;

        procedure write_sector(s : integer) is
            variable before : integer;
        begin
            wait until rising_edge(clk) and ready = '1';
            before := c_wcount;
            lba <= std_logic_vector(to_unsigned(s, 32)); wr_req <= '1';
            wait until rising_edge(clk);
            wr_req <= '0';
            wait until rising_edge(clk);
            wait until rising_edge(clk) and (ready = '1' or error = '1');
            assert error = '0' report "FAIL: reader error while writing" severity failure;
            esum := 0;
            for i in 0 to 511 loop
                esum := (esum * 31 + to_integer(unsigned(wpat(i)))) mod 16777216;
            end loop;
            assert c_wcount = before + 1 and c_wsec = s and c_wsum = esum
                report "FAIL: write of sector " & integer'image(s) & " reached the card as sector "
                       & integer'image(c_wsec) & " sum " & integer'image(c_wsum)
                       & " (want " & integer'image(esum) & ")" severity failure;
            report "  write sector " & integer'image(s) & ": payload ok" severity note;
        end procedure;
    begin
        wait for PERIOD * 20;
        reset <= '0';
        wait until rising_edge(clk) and (ready = '1' or error = '1') for 400 ms;

        report "init: ready=" & std_logic'image(ready) & " error=" & std_logic'image(error)
               & " flags(5..0)=" & integer'image(to_integer(unsigned(flags)))
               & " acmd41_r1=" & integer'image(to_integer(unsigned(acmd_r1)))
               & " | card: ready=" & std_logic'image(c_ready)
               & " cmd0=" & integer'image(c_cmd0) & " acmd41=" & integer'image(c_acmd)
               & " illegal=" & integer'image(c_ill)
               & " swallowed_bits=" & integer'image(c_swal)
               & " viol=" & integer'image(c_viol) severity note;

        if EXPECT = 1 then
            -- July 2026, on the board, 4 GB card: "flags: CMD0 ok, CMD8 illegal,
            -- CMD55 ok, error; no ready"  = bits 0, 2 and 5
            assert error = '1' and ready = '0' and c_ready = '0'
                report "FAIL: expected the card to stay idle and the reader to give up"
                severity failure;
            assert flags = "100101"
                report "FAIL: flags do not match the hardware observation" severity failure;
            assert c_swal > 0
                report "FAIL: failure reproduced, but not through N_RC" severity failure;
            report "*** PASS: pre-fix reader reproduces the board's failure signature ***"
                severity note;
        elsif EXPECT = 2 then
            assert error = '1' and ready = '0'
                report "FAIL: a dead or for-ever-busy card must end in error, not a hang"
                severity failure;
            report "*** PASS: unusable card ends in a clean error ***" severity note;
        else
            assert ready = '1' and error = '0' and c_ready = '1'
                report "FAIL: card did not initialise" severity failure;
            -- CMD0 ok, CMD8 ok with a good echo, CMD55 ok; CMD8 not illegal/CRC
            assert flags = "110011"
                report "FAIL: unexpected init flags" severity failure;
            read_sector(0);
            read_sector(1);
            read_sector(74565);             -- 0x12345: upper address bytes matter
            write_sector(100);
            read_sector(100);               -- straight after a write's busy period
            write_sector(101);
            write_sector(40000);
            read_sector(2);
            assert c_swal = 0
                report "FAIL: host transmitted inside an N_RC window ("
                       & integer'image(c_swal) & " bits)" severity failure;
            assert c_viol = 0
                report "FAIL: host started a command on a busy card ("
                       & integer'image(c_viol) & ")" severity failure;
            assert c_ill = 0
                report "FAIL: card saw illegal frames" severity failure;
            report "*** PASS: strict card initialised, read and written; N_RC respected ***"
                severity note;
        end if;
        done <= true;
        wait;
    end process;
end sim;
