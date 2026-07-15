library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Behavioural SDR SDRAM model for simulation (16-bit, CAS latency 2, BL=2).
-- Models enough of the protocol to verify sdram_controller: ACTIVE latches the
-- open row per bank; READ drives DQ CAS_LAT cycles later for BL words; WRITE
-- captures DQ from the command cycle for BL words. Storage is a modest array
-- indexed by a truncated {bank,row,col}, so any address works (aliased far
-- apart, which the tests avoid). Not a timing-accurate device model.

entity sdram_model is
    generic (
        CAS_LAT  : integer := 2;
        BL       : integer := 2;
        MEM_HW   : integer := 65536      -- storage in 16-bit half-words
    );
    port (
        clk    : in    std_logic;
        a      : in    std_logic_vector(12 downto 0);
        ba     : in    std_logic_vector(1 downto 0);
        dq     : inout std_logic_vector(15 downto 0);
        cke    : in    std_logic;
        cs_n   : in    std_logic;
        ras_n  : in    std_logic;
        cas_n  : in    std_logic;
        we_n   : in    std_logic;
        dqml   : in    std_logic;
        dqmh   : in    std_logic
    );
end sdram_model;

architecture sim of sdram_model is
    type mem_t is array (0 to MEM_HW-1) of std_logic_vector(15 downto 0);
    signal mem : mem_t := (others => (others => '0'));

    type row_t is array (0 to 3) of std_logic_vector(12 downto 0);
    signal open_row : row_t := (others => (others => '0'));

    -- linear half-word address from {bank,row,col}, truncated to the array
    function lin(bank : std_logic_vector; row : std_logic_vector; col : std_logic_vector)
        return integer is
        variable v : unsigned(23 downto 0);
    begin
        v := unsigned(bank) & unsigned(row(12 downto 0)) & unsigned(col(8 downto 0));
        return to_integer(v) mod MEM_HW;
    end function;

    signal rd_delay : integer range 0 to 7 := 0;
    signal rd_left  : integer range 0 to 4 := 0;
    signal rd_addr  : integer range 0 to MEM_HW-1 := 0;
    signal wr_left  : integer range 0 to 4 := 0;
    signal wr_addr  : integer range 0 to MEM_HW-1 := 0;
    signal dq_drive : std_logic_vector(15 downto 0) := (others => '0');
    signal dq_oe    : std_logic := '0';
begin
    dq <= dq_drive when dq_oe = '1' else (others => 'Z');

    process (clk)
        variable cmd : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            cmd := cs_n & ras_n & cas_n & we_n;
            dq_oe <= '0';

            -- ---- write data capture (BL words from the WRITE cycle onward) ----
            if wr_left > 0 then
                if dqml = '0' then mem(wr_addr)(7 downto 0)  <= dq(7 downto 0);  end if;
                if dqmh = '0' then mem(wr_addr)(15 downto 8) <= dq(15 downto 8); end if;
                wr_addr <= (wr_addr + 1) mod MEM_HW;
                wr_left <= wr_left - 1;
            end if;

            -- ---- read data pipeline ----
            if rd_delay > 1 then
                rd_delay <= rd_delay - 1;
            elsif rd_delay = 1 then
                rd_delay <= 0;
                dq_drive <= mem(rd_addr); dq_oe <= '1';
                rd_addr  <= (rd_addr + 1) mod MEM_HW;
                rd_left  <= BL - 1;
            elsif rd_left > 0 then
                dq_drive <= mem(rd_addr); dq_oe <= '1';
                rd_addr  <= (rd_addr + 1) mod MEM_HW;
                rd_left  <= rd_left - 1;
            end if;

            -- ---- command decode ----
            if cke = '1' and cs_n = '0' then
                case cmd is
                    when "0011" =>                       -- ACTIVE
                        open_row(to_integer(unsigned(ba))) <= a;
                    when "0101" =>                       -- READ
                        rd_addr  <= lin(ba, open_row(to_integer(unsigned(ba))), a(8 downto 0));
                        rd_delay <= CAS_LAT;
                    when "0100" =>                       -- WRITE (data present this cycle)
                        wr_addr <= (lin(ba, open_row(to_integer(unsigned(ba))), a(8 downto 0)) + 1) mod MEM_HW;
                        wr_left <= BL - 1;
                        if dqml = '0' then mem(lin(ba, open_row(to_integer(unsigned(ba))), a(8 downto 0)))(7 downto 0)  <= dq(7 downto 0);  end if;
                        if dqmh = '0' then mem(lin(ba, open_row(to_integer(unsigned(ba))), a(8 downto 0)))(15 downto 8) <= dq(15 downto 8); end if;
                    when others => null;                 -- NOP/PRE/REF/MRS: no storage effect
                end case;
            end if;
        end if;
    end process;
end sim;
