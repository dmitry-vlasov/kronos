library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- microSD init probe, round 3. Round 2 established: CMD0/CMD55 ok, CMD8
-- "illegal command" (card presents as v1 despite being 4GB -> out-of-spec or
-- fake), and the version-aware init (ACMD41 arg 0, CMD1 fallback) STILL never
-- completes. This build shows how the init commands themselves are answered,
-- separating "card accepts the command but stays busy forever" (power / broken
-- init engine) from "card rejects the command" (protocol angle still open).
-- ACMD_MAX is stretched to ~20 s to also rule out an absurdly slow init.
--   LED1 heartbeat
--   LED2 ready                    -> init completed
--   LED3 error                    -> init gave up (after ~20 s)
--   LED4 ACMD41 R1 idle bit       -> "still initialising"
--   LED5 ACMD41 R1 illegal bit    -> card REJECTS ACMD41
--   LED6 ACMD41 R1 crc/param bit  -> other error
--   LED7 CMD1  R1 idle bit        -> "still initialising"
--   LED8 CMD1  R1 illegal bit     -> card REJECTS CMD1
--   LED9 CMD1  R1 crc/param bit   -> other error
-- (The CMD1 latch starts at FF = never-sent, which lights LED7..9 ALL ON for
--  the first ~10 s until the fallback engages and they show the real R1.
--  Same for LED4..6 during the powerup instant. Read the LEDs once LED3 is on.)
-- Expected readings once LED3 is on:
--   4 on, 5/6 off + 7 on, 8/9 off -> both commands accepted, card just never
--        finishes init -> power delivery or broken card: try another card
--   5 on -> ACMD41 rejected even with arg 0 (MMC-like) ; 8 on -> CMD1 rejected too

entity OneChipBookSDPhase is
    generic ( RESET_CYCLES : integer := 200000; CLK_DIV : integer := 64;
              POLL_MAX : integer := 30000; ACMD_MAX : integer := 20000 );
    port (
        clk     : in  std_logic;
        rst_n   : in  std_logic;
        led     : out std_logic_vector(8 downto 0);
        sd_sclk : out std_logic;
        sd_mosi : out std_logic;
        sd_cs   : out std_logic;
        sd_miso : in  std_logic;
        sd_dat1 : out std_logic;
        sd_dat2 : out std_logic
    );
end OneChipBookSDPhase;

architecture Behaviour of OneChipBookSDPhase is
    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');
    signal ready, error, dvalid : std_logic;
    signal data      : std_logic_vector(7 downto 0);
    signal acmd_r1   : std_logic_vector(7 downto 0);
    signal cmd1_r1   : std_logic_vector(7 downto 0);
begin
    sd_dat1 <= '1';
    sd_dat2 <= '1';

    process (clk)
    begin
        if rising_edge(clk) then
            prescaler <= prescaler + 1;
            if rst_n = '0' then reset <= '1'; reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then reset <= '0';
            else reset <= '1'; reset_cnt <= reset_cnt + 1; end if;
        end if;
    end process;

    sd : entity work.sd_reader
        generic map (CLK_DIV => CLK_DIV, POLL_MAX => POLL_MAX, ACMD_MAX => ACMD_MAX)
        port map (clk => clk, reset => reset, rd_req => '0', lba => (others => '0'),
                  data => data, data_valid => dvalid, ready => ready, error => error,
                  sd_clk => sd_sclk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso,
                  dbg_acmd_r1 => acmd_r1, dbg_cmd1_r1 => cmd1_r1);

    led(0) <= prescaler(23);
    led(1) <= ready;
    led(2) <= error;
    led(3) <= acmd_r1(0);                 -- ACMD41: in idle
    led(4) <= acmd_r1(2);                 -- ACMD41: illegal command
    led(5) <= acmd_r1(3) or acmd_r1(6);   -- ACMD41: CRC / parameter error
    led(6) <= cmd1_r1(0);                 -- CMD1: in idle
    led(7) <= cmd1_r1(2);                 -- CMD1: illegal command
    led(8) <= cmd1_r1(3) or cmd1_r1(6);   -- CMD1: CRC / parameter error
end architecture Behaviour;
