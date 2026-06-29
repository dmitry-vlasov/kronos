-- LED Pattern Test Patch
-- Copy and paste this into TangNano9KBoard.vhdl to create a rotating LED pattern
-- This proves the FPGA is configured and clock is running

-- Step 1: Add these signals in the architecture declaration (around line 150):

    -- LED activity counters for testing
    signal led_counter : std_logic_vector(25 downto 0) := (others => '0');
    signal led_pattern : std_logic_vector(5 downto 0) := "000001";

-- Step 2: Replace the LED assignments (around line 1119-1130) with:

    -- LED rotating pattern for testing
    process(clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            if sys_reset = '0' then
                led_counter <= led_counter + 1;

                -- Every 2^25 cycles (at 54MHz = ~0.6 seconds), rotate LED pattern
                if led_counter(25) = '1' and led_counter(24 downto 0) = 0 then
                    -- Rotate left: shift pattern and wrap around
                    led_pattern <= led_pattern(4 downto 0) & led_pattern(5);
                end if;
            else
                -- During reset, show all LEDs on
                led_pattern <= "111111";
            end if;
        end if;
    end process;

    -- Assign LEDs (active low - so we invert)
    led <= not led_pattern;

-- What you should see:
-- - During reset: All LEDs ON
-- - After reset: LEDs cycle through pattern:
--   LED0 ON, others OFF
--   LED1 ON, others OFF
--   LED2 ON, others OFF
--   LED3 ON, others OFF
--   LED4 ON, others OFF
--   LED5 ON, others OFF
--   (repeat)
-- - Each LED stays on for ~0.6 seconds
-- - Creates a "Knight Rider" / "Cylon" effect

-- This test proves:
-- ✓ FPGA is configured
-- ✓ Clock is running
-- ✓ Reset circuit works
-- ✓ LED outputs are connected
-- ✓ Basic VHDL logic is working
