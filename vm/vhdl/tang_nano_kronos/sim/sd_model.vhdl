library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Behavioural SPI-mode SDHC card model for simulation only.
-- Mirrors enough of the protocol to verify sd_reader: responds to
-- CMD0/CMD8/CMD55/ACMD41/CMD58 and serves a 512-byte sector on CMD17.
-- mode-0 SPI: samples MOSI on sclk rising, drives MISO on sclk falling.
-- The served sector data is byte i = (sector_low_byte + i) mod 256, so the
-- testbench can predict it.

entity sd_model is
    port (
        sclk : in  std_logic;
        cs   : in  std_logic;   -- active low
        mosi : in  std_logic;
        miso : out std_logic
    );
end sd_model;

architecture sim of sd_model is
    type resp_t is (R_IDLE, R_GAP, R_R1, R_EXTRA, R_TOKGAP, R_TOKEN, R_DATA, R_CRC);
    signal resp     : resp_t := R_IDLE;
    signal resp_cnt : integer := 0;

    signal bitcnt   : integer range 0 to 7 := 0;
    signal rx_sr    : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_sr    : std_logic_vector(7 downto 0) := (others => '1');

    signal in_cmd   : boolean := false;
    signal cmd_cnt  : integer range 0 to 5 := 0;
    signal cmd_idx  : std_logic_vector(5 downto 0) := (others => '0');
    signal arg_lo   : std_logic_vector(7 downto 0) := (others => '0');  -- LBA low byte (CMD17)
    signal app_next : boolean := false;  -- previous command was CMD55 -> next 41 is ACMD41

    -- 4 trailing bytes for CMD8 (R7) / CMD58 (OCR), MSB first
    signal extra    : std_logic_vector(31 downto 0) := (others => '0');
begin

    process (sclk, cs)
        variable rxb     : std_logic_vector(7 downto 0);
        variable next_tx : std_logic_vector(7 downto 0);
    begin
        if cs = '1' then
            bitcnt <= 0; tx_sr <= (others => '1'); miso <= '1';
            in_cmd <= false; resp <= R_IDLE; resp_cnt <= 0;
        elsif rising_edge(sclk) then
            rxb := rx_sr(6 downto 0) & mosi;
            rx_sr <= rxb;
            if bitcnt = 7 then
                bitcnt <= 0;

                -- ---- command parser ---------------------------------------
                if not in_cmd then
                    if rxb(7 downto 6) = "01" then
                        in_cmd  <= true; cmd_cnt <= 0;
                        cmd_idx <= rxb(5 downto 0);
                    end if;
                else
                    if cmd_cnt = 0 then arg_lo <= rxb; end if;  -- 1st arg byte = LBA[31:24]? keep low later
                    if cmd_cnt = 3 then arg_lo <= rxb; end if;  -- 4th arg byte = LBA[7:0]
                    if cmd_cnt = 5 then
                        in_cmd <= false;
                        -- decode and launch the response (after a 1-byte gap)
                        resp <= R_GAP; resp_cnt <= 0;
                        case to_integer(unsigned(cmd_idx)) is
                            when 0  => extra <= (others => '0');                 -- CMD0  -> R1=0x01
                            when 8  => extra <= x"000001AA";                     -- CMD8  -> R7 echo
                            when 55 => app_next <= true;                         -- CMD55
                            when 41 => null;                                     -- ACMD41 -> R1=0x00
                            when 58 => extra <= x"C0FF8000";                     -- CMD58 -> OCR (CCS=1)
                            when 17 => null;                                     -- CMD17 -> data
                            when others => null;
                        end case;
                        if to_integer(unsigned(cmd_idx)) /= 55 then app_next <= false; end if;
                    else
                        cmd_cnt <= cmd_cnt + 1;
                    end if;
                end if;

                -- ---- response generator: compute the NEXT byte to send -----
                next_tx := x"FF";
                case resp is
                    when R_GAP =>
                        resp <= R_R1;                       -- one idle byte, then R1
                    when R_R1 =>
                        if cmd_idx = "101001" then next_tx := x"00";       -- ACMD41 ready
                        elsif cmd_idx = "111010" then next_tx := x"00";    -- CMD58 ok
                        elsif cmd_idx = "010001" then next_tx := x"00";    -- CMD17 ok
                        else next_tx := x"01"; end if;      -- idle R1 for CMD0/8/55
                        if cmd_idx = "001000" or cmd_idx = "111010" then
                            resp <= R_EXTRA; resp_cnt <= 0; -- CMD8/CMD58 -> 4 trailing bytes
                        elsif cmd_idx = "010001" then
                            resp <= R_TOKGAP; resp_cnt <= 0;-- CMD17 -> data follows
                        else
                            resp <= R_IDLE;
                        end if;
                    when R_EXTRA =>
                        case resp_cnt is
                            when 0 => next_tx := extra(31 downto 24);
                            when 1 => next_tx := extra(23 downto 16);
                            when 2 => next_tx := extra(15 downto 8);
                            when others => next_tx := extra(7 downto 0);
                        end case;
                        if resp_cnt = 3 then resp <= R_IDLE; else resp_cnt <= resp_cnt + 1; end if;
                    when R_TOKGAP =>
                        next_tx := x"FF";                   -- read access delay
                        if resp_cnt = 1 then resp <= R_TOKEN; else resp_cnt <= resp_cnt + 1; end if;
                    when R_TOKEN =>
                        next_tx := x"FE"; resp <= R_DATA; resp_cnt <= 0;
                    when R_DATA =>
                        next_tx := std_logic_vector(to_unsigned((to_integer(unsigned(arg_lo)) + resp_cnt) mod 256, 8));
                        if resp_cnt = 511 then resp <= R_CRC; resp_cnt <= 0;
                        else resp_cnt <= resp_cnt + 1; end if;
                    when R_CRC =>
                        next_tx := x"FF";
                        if resp_cnt = 1 then resp <= R_IDLE; else resp_cnt <= resp_cnt + 1; end if;
                    when others =>
                        next_tx := x"FF";
                end case;
                tx_sr <= next_tx;
            else
                bitcnt <= bitcnt + 1;
            end if;

        elsif falling_edge(sclk) then
            if cs = '0' then
                miso  <= tx_sr(7);
                tx_sr <= tx_sr(6 downto 0) & '1';
            end if;
        end if;
    end process;

end sim;
