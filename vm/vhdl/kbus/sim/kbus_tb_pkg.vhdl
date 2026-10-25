-- kbus_tb_pkg -- helpers shared by the bus testbench (simulation only).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kbus_pkg.all;

package kbus_tb_pkg is
    constant NODES : natural := 3;
    type int_arr  is array (0 to NODES - 1) of integer;
    type time_arr is array (0 to NODES - 1) of time;
    type sl_arr   is array (0 to NODES - 1) of std_logic;
    type byte_arr is array (0 to NODES - 1) of std_logic_vector(7 downto 0);
    type nib4_arr is array (0 to NODES - 1) of std_logic_vector(3 downto 0);

    constant R_OK      : integer := 0;
    constant R_REFUSED : integer := 1;
    constant R_NAK     : integer := 2;
    constant R_ABORT   : integer := 3;
    constant R_TIMEOUT : integer := 9;     -- testbench only: the engine never answered
    constant T_STALL_E : integer := 1024;  -- kbus_engine's T_STALL default (bus cycles)

    -- The payload is a pure function of what the header carries, so a receiver
    -- can check every word with no side channel to the sender.
    function payload_word(src, seq, chan, idx : integer) return std_logic_vector;
    function mk_hdr(dst, src, chan, len, seq : integer) return std_logic_vector;
end package;

package body kbus_tb_pkg is
    function payload_word(src, seq, chan, idx : integer) return std_logic_vector is
    begin                                   -- the project's one test pattern (kbus_pkg)
        return kbus_pattern(std_logic_vector(to_unsigned(src mod 16, 4)),
                            std_logic_vector(to_unsigned(seq mod 16, 4)),
                            std_logic_vector(to_unsigned(chan mod 256, 8)),
                            std_logic_vector(to_unsigned(idx mod 65536, 16)));
    end function;

    function mk_hdr(dst, src, chan, len, seq : integer) return std_logic_vector is
    begin
        return "0000" & std_logic_vector(to_unsigned(seq mod 16, 4))
               & std_logic_vector(to_unsigned(len, 8))
               & std_logic_vector(to_unsigned(chan, 8))
               & std_logic_vector(to_unsigned(dst, 4))
               & std_logic_vector(to_unsigned(src, 4));
    end function;
end package body;
