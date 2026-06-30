library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_sd_boot is
end tb_sd_boot;

architecture sim of tb_sd_boot is
    signal clk     : std_logic := '0';
    signal reset   : std_logic := '1';
    signal wr_addr : std_logic_vector(8 downto 0);
    signal wr_data : std_logic_vector(31 downto 0);
    signal wr_en   : std_logic;
    signal done    : std_logic;
    signal fail    : std_logic;
    signal sclk, scs, smosi, smiso : std_logic;

    signal writes  : integer := 0;
    signal errors  : integer := 0;

    -- model serves byte j of sector S = (S + j) mod 256
    function expected(addr : integer) return std_logic_vector is
        variable sector : integer := addr / 128;
        variable wcnt   : integer := addr mod 128;
        variable b0,b1,b2,b3 : integer;
    begin
        b0 := (sector + 4*wcnt + 0) mod 256;
        b1 := (sector + 4*wcnt + 1) mod 256;
        b2 := (sector + 4*wcnt + 2) mod 256;
        b3 := (sector + 4*wcnt + 3) mod 256;
        return std_logic_vector(to_unsigned(b3,8)) & std_logic_vector(to_unsigned(b2,8)) &
               std_logic_vector(to_unsigned(b1,8)) & std_logic_vector(to_unsigned(b0,8));
    end function;
begin
    clk <= not clk after 18.5 ns;

    dut : entity work.sd_boot_loader
        generic map (NUM_SECTORS => 4, CLK_DIV => 2)
        port map (clk=>clk, reset=>reset, wr_addr=>wr_addr, wr_data=>wr_data,
                  wr_en=>wr_en, done=>done, fail=>fail,
                  sd_clk=>sclk, sd_cs=>scs, sd_mosi=>smosi, sd_miso=>smiso);

    card : entity work.sd_model
        port map (sclk=>sclk, cs=>scs, mosi=>smosi, miso=>smiso);

    -- check every RAM write against the expected assembled word
    process (clk)
    begin
        if rising_edge(clk) then
            if wr_en = '1' then
                if wr_data /= expected(to_integer(unsigned(wr_addr))) then
                    if errors < 8 then
                        report "MISMATCH at word " & integer'image(to_integer(unsigned(wr_addr))) severity warning;
                    end if;
                    errors <= errors + 1;
                end if;
                writes <= writes + 1;
            end if;
        end if;
    end process;

    stim : process
    begin
        reset <= '1'; wait for 1 us; reset <= '0';
        wait until done = '1' for 5 ms;
        if done /= '1' then
            report "FAIL: loader never finished (fail=" & std_logic'image(fail) &
                   ", writes=" & integer'image(writes) & ")" severity failure;
        end if;
        if writes = 512 and errors = 0 then
            report "*** PASS: 512 words loaded from SD, all assembled correctly ***" severity note;
        else
            report "*** FAIL: writes=" & integer'image(writes) & " errors=" & integer'image(errors)
                   severity failure;
        end if;
        wait for 2 us;
        std.env.stop;
    end process;
end sim;
