-- LED Blink Test Program
-- This program creates a visible LED pattern to verify the CPU is working
--
-- Memory map:
--   0x7F800: LED control register (hypothetical - would need to be added)
--   For now, we'll use memory writes at specific addresses to create patterns
--
-- Strategy: Write to different memory addresses in a loop
-- The address bits will show on LEDs 2-5, creating a visible pattern

function init_led_test return ram_type is
    variable temp : ram_type := (others => (others => '0'));
begin
    -- LED Test Program
    -- Creates a counting pattern on LEDs by accessing different addresses
    -- Each instruction takes ~100 cycles, so pattern changes every few hundred cycles

    -- Program start at address 0x000
    -- R1 = counter
    -- Loop: increment R1, write to memory at address based on R1, repeat

    -- Initialize R1 = 0
    temp(0) := X"00000210";  -- LIB 0 -> R1 (Load immediate byte 0 into R1)

    -- Loop start (address 0x004)
    temp(1) := X"01000211";  -- ADDI R1, 1 -> R1 (R1 = R1 + 1)

    -- Shift R1 left by 2 to create address offset (multiply by 4)
    temp(2) := X"02000251";  -- SHL R1, 2 -> R2 (R2 = R1 << 2)

    -- Write to memory at address in R2 (this creates LED pattern)
    temp(3) := X"03AA0282";  -- STW R2, [R2] (Store word at address R2)

    -- Delay loop - waste cycles to make pattern visible
    temp(4) := X"04100210";  -- LIB 0x10 -> R3 (R3 = 16 for inner loop)

    -- Inner delay loop (address 0x014)
    temp(5) := X"05FFFF13";  -- SUBI R3, 1 -> R3 (R3--)
    temp(6) := X"06FFF923";  -- BNZ -7 (branch back if R3 != 0)

    -- Check if counter too high, reset if needed
    temp(7) := X"07FF0011";  -- CMPI R1, 0xFF
    temp(8) := X"08FFF821";  -- BLT loop_start (if R1 < 255, continue)

    -- Reset counter
    temp(9) := X"09000210";  -- LIB 0 -> R1
    temp(10) := X"0AFFF521";  -- JMP loop_start (jump to address 0x004)

    -- Fill rest with IDLE to prevent runaway execution
    for i in 11 to 2047 loop
        temp(i) := X"00000087";  -- IDLE instruction
    end loop;

    return temp;
end function;
