-- kbus_pkg -- shared definitions of the Kronos interprocessor bus (doc/BUS.md).
--
-- Header word, low byte first on the wire:
--   byte 0  DST[7:4] SRC[3:0]     byte 1  CHAN
--   byte 2  LEN (payload words)   byte 3  FLAGS[7:4] SEQ[3:0]
-- then LEN words (4 bytes each, low byte first), then CRC-16 high byte, low byte.
-- The CRC is CRC-16/CCITT-FALSE (poly 1021h, init FFFFh, MSB first) over header
-- and payload; because it is appended high byte first, a receiver that runs the
-- same CRC over everything including the two CRC bytes ends at 0000h.
library ieee;
use ieee.std_logic_1164.all;

package kbus_pkg is
    -- result of one transmit attempt (tx_result)
    constant TXR_OK      : std_logic_vector(1 downto 0) := "00";  -- acknowledged
    constant TXR_REFUSED : std_logic_vector(1 downto 0) := "01";  -- nobody accepted the header
    constant TXR_NAK     : std_logic_vector(1 downto 0) := "10";  -- no ACK in the status cycle
    constant TXR_ABORT   : std_logic_vector(1 downto 0) := "11";  -- stall timeout or grant withdrawn

    function crc16_byte(crc : std_logic_vector(15 downto 0);
                        d   : std_logic_vector(7 downto 0)) return std_logic_vector;

    -- THE test pattern: payload word idx of a packet is a pure function of what
    -- its header carries, so any receiver can check any sender with no side
    -- channel -- the testbenches, the hardware exerciser, and one day a driver
    -- on the Kronos all use this one. seed = SRC & SEQ & CHAN & idx, xor
    -- A5C3961Eh (1 if that is 0), then xorshift32 (13, 17, 5) twice.
    function kbus_pattern(src  : std_logic_vector(3 downto 0);
                          seq  : std_logic_vector(3 downto 0);
                          chan : std_logic_vector(7 downto 0);
                          idx  : std_logic_vector(15 downto 0)) return std_logic_vector;
end package;

package body kbus_pkg is
    function crc16_byte(crc : std_logic_vector(15 downto 0);
                        d   : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable c  : std_logic_vector(15 downto 0) := crc;
        variable fb : std_logic;
    begin
        for i in 7 downto 0 loop
            fb := c(15) xor d(i);
            c  := c(14 downto 0) & '0';
            if fb = '1' then
                c := c xor x"1021";
            end if;
        end loop;
        return c;
    end function;

    function kbus_pattern(src  : std_logic_vector(3 downto 0);
                          seq  : std_logic_vector(3 downto 0);
                          chan : std_logic_vector(7 downto 0);
                          idx  : std_logic_vector(15 downto 0)) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0);
    begin
        v := (src & seq & chan & idx) xor x"A5C3961E";
        if v = x"00000000" then
            v := x"00000001";
        end if;
        for r in 1 to 2 loop
            v := v xor (v(18 downto 0) & "0000000000000");          -- << 13
            v := v xor ("00000000000000000" & v(31 downto 17));     -- >> 17
            v := v xor (v(26 downto 0) & "00000");                  -- << 5
        end loop;
        return v;
    end function;
end package body;
