library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- v1/legacy-card init paths of sd_reader against sd_model MODE 1/2:
--   MODE=1 strict SDv1: CMD8 illegal, ACMD41 leaves idle ONLY with arg=0
--   MODE=2 legacy:      CMD8 illegal, ACMD41 never inits, CMD1 required
-- ACMD_MAX=8 so the CMD1 fallback engages after 4 fruitless ACMD41 rounds.
-- Both modes report CCS=0, so the read must use BYTE addressing (lba<<9):
-- the model then serves byte i = i mod 256 (low address byte is 0) -- a
-- block-addressed (buggy) read would show base=LBA_TEST and fail the check.
-- run: ghdl -r ... tb_sd_reader_v1 -gMODE=1   (and -gMODE=2)

entity tb_sd_reader_v1 is
    generic ( MODE : integer := 1 );
end tb_sd_reader_v1;

architecture sim of tb_sd_reader_v1 is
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
        generic map (CLK_DIV => 2, ACMD_MAX => 8)
        port map (clk=>clk, reset=>reset, rd_req=>rd_req, lba=>lba,
                  data=>data, data_valid=>dvalid, ready=>ready, error=>err,
                  sd_clk=>sclk, sd_cs=>scs, sd_mosi=>smosi, sd_miso=>smiso);

    card : entity work.sd_model
        generic map (MODE => MODE)
        port map (sclk=>sclk, cs=>scs, mosi=>smosi, miso=>smiso);

    -- byte addressing (CCS=0): arg = LBA_TEST*512, low byte 0 -> data i = i mod 256
    process (clk)
    begin
        if rising_edge(clk) then
            if dvalid = '1' then
                if to_integer(unsigned(data)) /= byte_idx mod 256 then
                    if errors < 8 then
                        report "MISMATCH at byte " & integer'image(byte_idx) &
                               ": got " & integer'image(to_integer(unsigned(data))) &
                               " expected " & integer'image(byte_idx mod 256)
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
        report "=== sd_model MODE " & integer'image(MODE) & " ===" severity note;
        reset <= '1'; wait for 1 us; reset <= '0';
        wait until ready = '1' for 2 ms;
        if err = '1' then
            report "FAIL: reader flagged error during init" severity failure;
        end if;
        if ready /= '1' then
            report "FAIL: card never became ready (init timeout)" severity failure;
        end if;
        report "*** v1/legacy SD init complete (ready=1) ***" severity note;
        lba <= std_logic_vector(to_unsigned(LBA_TEST, 32));
        rd_req <= '1'; wait until rising_edge(clk); rd_req <= '0';
        wait until done for 2 ms;
        if not done then
            report "FAIL: did not receive 512 bytes (read timeout). bytes=" &
                   integer'image(byte_idx) severity failure;
        end if;
        if errors = 0 then
            report "*** PASS: 512 bytes read via BYTE addressing, data ok (MODE " &
                   integer'image(MODE) & ") ***" severity note;
        else
            report "*** FAIL: " & integer'image(errors) & " mismatched bytes ***" severity failure;
        end if;
        std.env.stop;
    end process;
end sim;
