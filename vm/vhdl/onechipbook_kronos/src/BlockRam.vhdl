library ieee;
use ieee.std_logic_1164.all;
library altera_mf;
use altera_mf.altera_mf_components.all;

-- True dual-port block RAM (512 x 32) as an EXPLICIT Altera altsyncram, so it maps
-- to Cyclone M4K. DataCacheFM's cache_keys/cache_data write on BOTH ports (true
-- dual-port); Quartus CANNOT INFER that into an M4K from behavioural code -- it
-- builds ~16k registers per RAM instead (a 5x logic blow-up that won't fit the
-- EP1C12). The Xilinx port used RAMB16_S36_S36 and the Gowin port used a DPB
-- primitive for exactly this reason; on Altera the equivalent is altsyncram.
--
-- Dual-clock form (clock0/clock1 both = clock, clocken0/1 = en0/en1) so each port
-- keeps its independent clock-enable (the TLB instances gate reads with en0/en1).
-- Read latency is 1 cycle (outdata UNREGISTERED = address-registered only), matching
-- the original RAMB16 / behavioural model. Mixed-port read-during-write is
-- DONT_CARE (the only mode Cyclone M4K true dual-port supports); the cache accesses
-- its two ports at independent hash addresses, and the data cache is re-validated
-- on hardware regardless (its RDW behaviour was the Gowin failure -> bypass fallback).
--
-- GHDL can't elaborate altsyncram; the simulation build uses the behavioural
-- BlockRam in sim/ instead (see compile_onechip.sh).

entity BlockRam is
    port (
        clock  : in std_logic;
        reset  : in std_logic := '0';   -- unused (kept for interface compatibility)
        en0    : in std_logic;
        en1    : in std_logic;
        we0    : in std_logic;
        we1    : in std_logic;
        a0     : in std_logic_vector(8 downto 0);
        a1     : in std_logic_vector(8 downto 0);
        di0    : in std_logic_vector(31 downto 0);
        di1    : in std_logic_vector(31 downto 0);
        do0    : out std_logic_vector(31 downto 0);
        do1    : out std_logic_vector(31 downto 0)
    );
end BlockRam;

architecture altera of BlockRam is
begin
    ram : altsyncram
        generic map (
            operation_mode                     => "BIDIR_DUAL_PORT",
            width_a       => 32, widthad_a => 9, numwords_a => 512,
            width_b       => 32, widthad_b => 9, numwords_b => 512,
            width_byteena_a => 1, width_byteena_b => 1,
            outdata_reg_a                      => "UNREGISTERED",
            outdata_reg_b                      => "UNREGISTERED",
            address_reg_b                      => "CLOCK1",
            indata_reg_b                       => "CLOCK1",
            wrcontrol_wraddress_reg_b          => "CLOCK1",
            read_during_write_mode_mixed_ports => "DONT_CARE",
            power_up_uninitialized             => "FALSE",
            intended_device_family             => "Cyclone",
            lpm_type                           => "altsyncram"
        )
        port map (
            clock0    => clock,   clock1    => clock,
            clocken0  => en0,     clocken1  => en1,
            address_a => a0,      address_b => a1,
            data_a    => di0,     data_b    => di1,
            wren_a    => we0,     wren_b    => we1,
            q_a       => do0,     q_b       => do1
        );
end architecture altera;
