library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_sd_reader is
end tb_sd_reader;

architecture sim of tb_sd_reader is
    signal clk      : std_logic := '0';
    signal reset    : std_logic := '1';
    signal rd_req   : std_logic := '0';
    signal lba      : std_logic_vector(31 downto 0) := (others => '0');
    signal data     : std_logic_vector(7 downto 0);
    signal dvalid   : std_logic;
    signal ready    : std_logic;
    signal err      : std_logic;
    signal sclk, scs, smosi, smiso : std_logic;

    signal byte_idx : integer := 0;
    signal errors   : integer := 0;
    signal done     : boolean := false;
    constant LBA_TEST : integer := 5;
begin
    -- 27 MHz
    clk <= not clk after 18.5 ns;

    dut : entity work.sd_reader
        generic map (CLK_DIV => 2)
        port map (clk=>clk, reset=>reset, rd_req=>rd_req, lba=>lba,
                  data=>data, data_valid=>dvalid, ready=>ready, error=>err,
                  sd_clk=>sclk, sd_cs=>scs, sd_mosi=>smosi, sd_miso=>smiso);

    card : entity work.sd_model
        port map (sclk=>sclk, cs=>scs, mosi=>smosi, miso=>smiso);

    -- check streamed data: model serves byte i = (LBA_TEST + i) mod 256
    process (clk)
    begin
        if rising_edge(clk) then
            if dvalid = '1' then
                if to_integer(unsigned(data)) /= (LBA_TEST + byte_idx) mod 256 then
                    if errors < 8 then
                        report "MISMATCH at byte " & integer'image(byte_idx) &
                               ": got " & integer'image(to_integer(unsigned(data))) &
                               " expected " & integer'image((LBA_TEST + byte_idx) mod 256)
                               severity warning;
                    end if;
                    errors <= errors + 1;
                end if;
                if byte_idx = 511 then
                    done <= true;
                else
                    byte_idx <= byte_idx + 1;
                end if;
            end if;
        end if;
    end process;

    stim : process
    begin
        reset <= '1'; wait for 1 us; reset <= '0';
        -- wait for init to complete
        wait until ready = '1' for 1 ms;
        if ready /= '1' then
            report "FAIL: card never became ready (init timeout)" severity failure;
        end if;
        report "*** SD init complete (ready=1) ***" severity note;
        -- issue a single-sector read
        lba <= std_logic_vector(to_unsigned(LBA_TEST, 32));
        rd_req <= '1'; wait until rising_edge(clk); rd_req <= '0';
        -- wait for all 512 bytes (or timeout)
        wait until done for 2 ms;
        if not done then
            report "FAIL: did not receive 512 bytes (read timeout). bytes=" &
                   integer'image(byte_idx) severity failure;
        end if;
        if errors = 0 then
            report "*** PASS: 512 bytes read, all match expected pattern ***" severity note;
        else
            report "*** FAIL: " & integer'image(errors) & " mismatched bytes ***" severity failure;
        end if;
        -- check the reader returns to ready/idle (needed for back-to-back reads)
        wait for 50 us;
        report "ready after read = " & std_logic'image(ready) severity note;
        if ready = '1' then
            report "*** ready RETURNED after read (good for Phase 2) ***" severity note;
        else
            report "*** BUG: reader did NOT return to ready after read ***" severity warning;
        end if;
        -- try a second read to confirm back-to-back works
        lba <= std_logic_vector(to_unsigned(LBA_TEST, 32));
        rd_req <= '1'; wait until rising_edge(clk); rd_req <= '0';
        wait for 600 us;
        report "second read: byte_idx reached " & integer'image(byte_idx) severity note;
        std.env.stop;
    end process;
end sim;
