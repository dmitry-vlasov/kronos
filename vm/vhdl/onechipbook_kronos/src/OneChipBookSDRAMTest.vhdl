library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

-- SDRAM read-latency self-test for the OneChipBook (M2 hardware bring-up aid).
--
-- No CPU. Writes 16 known words to SDRAM, then reads them back at every read
-- latency 2..9 in turn and reports, per latency, whether ALL 16 read back
-- correctly. The result is shown live on the LEDs:
--   LED1 = heartbeat
--   LED2..LED9 = read latency 2..9 respectively is lit if that latency reads
--                the SDRAM correctly.
-- So: whichever of LED2..9 light are the working SD_READ_LAT values -> use one
-- in OneChipKronosSDRAM. If NONE of LED2..9 light (only LED1 blinks), the SDRAM
-- isn't storing/returning data at all -> a clock/write problem (needs the PLL,
-- not just a latency tweak). Same no-PLL clocking as the M2 design.

entity OneChipBookSDRAMTest is
    generic (
        RESET_CYCLES : integer := 200000;
        SD_T_INIT    : integer := 5000;
        SD_T_REFI    : integer := 150
    );
    port (
        clk      : in    std_logic;
        rst_n    : in    std_logic;
        led      : out   std_logic_vector(8 downto 0);
        sd_a     : out   std_logic_vector(12 downto 0);
        sd_ba    : out   std_logic_vector(1 downto 0);
        sd_dq    : inout std_logic_vector(15 downto 0);
        sd_cke   : out   std_logic;
        sd_cs_n  : out   std_logic;
        sd_ras_n : out   std_logic;
        sd_cas_n : out   std_logic;
        sd_we_n  : out   std_logic;
        sd_dqml  : out   std_logic;
        sd_dqmh  : out   std_logic;
        sd_clk   : out   std_logic
    );
end OneChipBookSDRAMTest;

architecture Behaviour of OneChipBookSDRAMTest is
    constant NWORDS : integer := 16;

    signal reset     : std_logic := '1';
    signal reset_cnt : integer range 0 to RESET_CYCLES := 0;
    signal prescaler : std_logic_vector(23 downto 0) := (others => '0');

    signal wb_adr    : std_logic_vector(18 downto 0) := (others => '0');
    signal wb_di, wb_do : std_logic_vector(31 downto 0);
    signal wb_we, wb_stb, wb_cyc, wb_ack, rdy : std_logic;
    signal read_lat  : std_logic_vector(3 downto 0) := "0100";

    type tstate_t is (T_WAIT, T_WR, T_WRACK, T_RDSET, T_RD, T_RDACK, T_LATDONE);
    signal ts   : tstate_t := T_WAIT;
    signal idx  : integer range 0 to NWORDS := 0;
    signal lat  : integer range 2 to 10 := 2;
    signal lat_ok : std_logic := '1';
    signal pass : std_logic_vector(9 downto 2) := (others => '0');

    -- distinctive per-address value: {addr, not addr}
    function expected(a : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(a, 16) & not conv_std_logic_vector(a, 16);
    end function;
begin
    sd_clk <= clk;                       -- no-PLL: SDRAM clock from the oscillator

    -- power-on / rst_n
    process (clk)
    begin
        if rising_edge(clk) then
            prescaler <= prescaler + 1;
            if rst_n = '0' then
                reset <= '1'; reset_cnt <= 0;
            elsif reset_cnt = RESET_CYCLES then
                reset <= '0';
            else
                reset <= '1'; reset_cnt <= reset_cnt + 1;
            end if;
        end if;
    end process;

    sdc : entity work.sdram_controller
        generic map (ADDR_BITS => 19, T_INIT => SD_T_INIT, T_REFI => SD_T_REFI)
        port map (
            clk => clk, reset => reset,
            wb_adr => wb_adr, wb_dat_i => wb_di, wb_dat_o => wb_do,
            wb_we => wb_we, wb_stb => wb_stb, wb_cyc => wb_cyc, wb_ack => wb_ack, ready => rdy,
            read_lat => read_lat,
            sd_a => sd_a, sd_ba => sd_ba, sd_dq => sd_dq, sd_cke => sd_cke,
            sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n, sd_cas_n => sd_cas_n, sd_we_n => sd_we_n,
            sd_dqml => sd_dqml, sd_dqmh => sd_dqmh);

    -- test FSM: write 16 words once, then sweep read_lat 2..9 reading them back
    process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                ts <= T_WAIT; idx <= 0; lat <= 2; lat_ok <= '1';
                wb_we <= '0'; wb_stb <= '0'; wb_cyc <= '0'; pass <= (others => '0');
            else
                case ts is
                    when T_WAIT =>
                        if rdy = '1' then idx <= 0; ts <= T_WR; end if;

                    when T_WR =>
                        wb_adr <= conv_std_logic_vector(idx, 19);
                        wb_di  <= expected(idx);
                        wb_we <= '1'; wb_stb <= '1'; wb_cyc <= '1';
                        ts <= T_WRACK;
                    when T_WRACK =>
                        if wb_ack = '1' then
                            wb_we <= '0'; wb_stb <= '0'; wb_cyc <= '0';
                            if idx = NWORDS-1 then lat <= 2; ts <= T_RDSET;
                            else idx <= idx + 1; ts <= T_WR; end if;
                        end if;

                    when T_RDSET =>
                        read_lat <= conv_std_logic_vector(lat, 4);
                        idx <= 0; lat_ok <= '1'; ts <= T_RD;
                    when T_RD =>
                        wb_adr <= conv_std_logic_vector(idx, 19);
                        wb_we <= '0'; wb_stb <= '1'; wb_cyc <= '1';
                        ts <= T_RDACK;
                    when T_RDACK =>
                        if wb_ack = '1' then
                            wb_stb <= '0'; wb_cyc <= '0';
                            if wb_do /= expected(idx) then lat_ok <= '0'; end if;
                            if idx = NWORDS-1 then ts <= T_LATDONE;
                            else idx <= idx + 1; ts <= T_RD; end if;
                        end if;

                    when T_LATDONE =>
                        pass(lat) <= lat_ok;
                        if lat = 9 then idx <= 0; ts <= T_WR;   -- re-run continuously
                        else lat <= lat + 1; ts <= T_RDSET; end if;
                end case;
            end if;
        end if;
    end process;

    led(0) <= prescaler(23);   -- heartbeat
    led(1) <= pass(2);         -- read_lat 2 reads SDRAM OK
    led(2) <= pass(3);
    led(3) <= pass(4);
    led(4) <= pass(5);
    led(5) <= pass(6);
    led(6) <= pass(7);
    led(7) <= pass(8);
    led(8) <= pass(9);         -- read_lat 9 reads SDRAM OK
end architecture Behaviour;
