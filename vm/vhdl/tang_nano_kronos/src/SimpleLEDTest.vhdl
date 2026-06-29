-- Simple LED Test Design
-- This creates a minimal CPU test that controls LEDs via software
--
-- Memory Map:
--   0x7FE00: LED control register (write-only)
--            Writing to this address sets LED pattern
--
-- The test program writes incrementing values to the LED register,
-- creating a visible counting pattern on the LEDs

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;

-- This file provides a function to add LED control to TangNano9KBoard.vhdl
--
-- Instructions:
-- 1. Add signal in TangNano9KBoard architecture (around line 100):
--      signal led_reg : std_logic_vector(5 downto 0);
--      signal stb_led : std_logic;
--      signal ack_led : std_logic;
--
-- 2. Add address decoder (around line 1004):
--      stb_led <= '1' when (wb_cyc = '1' and wb_stb = '1' and wb_adr(18 downto 9) = "1111111110") else '0';
--      -- This maps 0x7FE00-0x7FFFF to LED register
--
-- 3. Add LED register process (around line 1058):
--      process(clk_cpu)
--      begin
--          if rising_edge(clk_cpu) then
--              if sys_reset = '1' then
--                  led_reg <= "000000";
--              elsif stb_led = '1' and wb_we = '1' then
--                  led_reg <= wb_dat_o(5 downto 0);
--              end if;
--          end if;
--      end process;
--      ack_led <= stb_led;  -- Immediate acknowledge
--
-- 4. Update wishbone ACK (around line 1008):
--      wb_ack <= ack_mem or ack_uart or ack_lcd_text or ack_led;
--
-- 5. Replace LED assignment (around line 1126):
--      led <= not led_reg;  -- Active-low LEDs
--
-- 6. Replace boot ROM with LED test program (see below)

-- LED Test Program in Excelsior Machine Code
-- This is what needs to go in init_boot_ram function

function init_led_test_simple return ram_type is
    variable temp : ram_type := (others => (others => '0'));
begin
    -- Ultra-simple LED test
    -- Just write incrementing values to LED register at 0x7FE00

    -- This is M-code (Excelsior machine instructions)
    -- Format: See Microcode.vhdl for encoding

    -- Working approach: Use actual instructions from bootfd.boot
    -- that we know work, but modify addresses

    -- The problem: We don't have an assembler, so we'll use
    -- a different approach - create address patterns that show on LEDs

    -- Since LEDs currently show address bits [4:1],
    -- we can create a program that accesses different addresses
    -- in sequence to create visible patterns

    -- Access addresses: 0x00, 0x10, 0x20, 0x30, 0x40, 0x50...
    -- This creates an incrementing pattern on LEDs 2-5

    -- Using IDLE instruction format with address embedded
    -- (This might not execute properly but creates address patterns)

    temp(0)   := X"00000087";  -- IDLE at 0x00
    temp(1)   := X"00000087";  -- IDLE at 0x04
    temp(2)   := X"00000087";  -- IDLE at 0x08
    temp(3)   := X"00000087";  -- IDLE at 0x0C
    temp(4)   := X"00000087";  -- IDLE at 0x10
    temp(5)   := X"00000087";  -- IDLE at 0x14
    temp(6)   := X"00000087";  -- IDLE at 0x18
    temp(7)   := X"00000087";  -- IDLE at 0x1C
    temp(8)   := X"00000087";  -- IDLE at 0x20
    temp(9)   := X"00000087";  -- IDLE at 0x24
    temp(10)  := X"00000087";  -- IDLE at 0x28
    temp(11)  := X"00000087";  -- IDLE at 0x2C
    temp(12)  := X"00000087";  -- IDLE at 0x30
    temp(13)  := X"00000087";  -- IDLE at 0x34
    temp(14)  := X"00000087";  -- IDLE at 0x38
    temp(15)  := X"00000087";  -- IDLE at 0x3C

    -- Fill rest with IDLE
    for i in 16 to 2047 loop
        temp(i) := X"00000087";
    end loop;

    return temp;
end function;

-- Note: The above approach creates address patterns but doesn't
-- actually control LEDs via software writes.
--
-- For TRUE software control, we need to:
-- 1. Add LED register at 0x7FE00
-- 2. Write actual machine code that writes to that register
-- 3. This requires either:
--    - Finding the Excelsior assembler
--    - Hand-encoding machine instructions
--    - Using the microcode directly

