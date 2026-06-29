# Technical Findings and Debugging History

This document captures key technical discoveries, root causes, and debugging insights from the Kronos Tang Nano 9K porting effort.

## Summary of Current Problem

**Symptom:** LCD screen remains black - bootloader output not visible
**Root Cause:** Address mismatch between UART peripheral and DirectUARTtoLCD monitor
**Status:** UNRESOLVED - investigating correct UART address

---

## Critical Discovery: UART Address Confusion

### The Mystery

There are conflicting address values throughout the codebase for the UART peripheral.

**TangNano9KBoard.vhdl Line 1014:**
```vhdl
stb_uart <= '1' when (wb_cyc = '1' and wb_stb = '1' and
    wb_adr(18 downto 0) = "0111111000000000000") else '0';  -- Comment: 0x7E000
```

**Binary to Hex Conversion:**
```
Binary: 0111111000000000000 (19 bits)
Grouped: 0_0111_1110_0000_0000_0000
Hex:     0x3E000 (NOT 0x7E000 as comment claims!)
```

**UARTDiagnostic.vhdl (which successfully captured output):**
```vhdl
if wb_adr(18 downto 12) = "1111111" then  -- Comment: 0x7E000-0x7FFFF
    -- This is actually 0x7F000-0x7FFFF range
```

### Address Calculation

For a 19-bit address (wb_adr(18 downto 0)):

| Address | Binary (19 bits) | Hex |
|---------|------------------|-----|
| 0x3E000 | 0111111000000000000 | Used in stb_uart |
| 0x7E000 | 1111110000000000000 | What comments claim |
| 0x7F000 | 1111111000000000000 | Top 7 bits all 1s |

**Problem:** The binary doesn't match the hex in comments!

### Test Results

| DirectUARTtoLCD Check | Result |
|----------------------|--------|
| Range: wb_adr(18:12) = "1111111" (0x7F000-0x7FFFF) | Repetitive corrupted output "00000000=00000090 ?20" |
| Exact: wb_adr(18:0) = "0111111000000000000" (0x3E000) | Black screen |

---

## Previous Debugging Sessions

### 1. UART Timing Issues (UARTtoLCD Serial Decoding)

**Problem:** LCD showed corrupted output "H H &&LL ML..." instead of "G00000050..."

**Approach:** Adjusted SAMPLE_OFFSET in UARTtoLCD serial decoder
- Tested values from 1 to 699
- At SAMPLE_OFFSET=1: Got "H H $L 000050 F" (close but wrong)
- At 100-180: Progressive improvement but always 'H' instead of 'G'
- At 300+: Completely garbled

**Root Cause:** Serial timing synchronization at 57,600 baud with 27 MHz clock (465 clocks per bit) is very sensitive to sample point.

**Outcome:** Could not achieve 100% reliable serial decoding. Led to DirectUARTtoLCD approach.

### 2. DirectUARTtoLCD - Bypass Serial Encoding

**Concept:** Monitor Wishbone bus directly for UART writes, bypass serial protocol entirely.

**Advantage:** No baud rate timing, no start/stop bits, no sampling issues.

**Implementation:**
```vhdl
entity DirectUARTtoLCD is
    port (
        wb_cyc, wb_stb, wb_we : in std_logic;
        wb_adr : in std_logic_vector(18 downto 0);
        wb_dat : in std_logic_vector(7 downto 0);
        text_data : out std_logic_vector(7 downto 0);
        text_wr   : out std_logic;
        text_addr : out std_logic_vector(9 downto 0)
    );
end DirectUARTtoLCD;
```

**Challenge:** Finding the correct address to monitor.

### 3. Simulation Success vs Hardware Failure

**Simulation (tb_kronos_simple.vhdl):**
- Bootloader successfully outputs via UART
- Detected writes to address (need to verify which)
- Characters correctly captured: "G 00050 F 000C0 PC..."

**Hardware:**
- Black screen - no output visible
- Indicates address mismatch between simulator and synthesized design

### 4. Resource Limit Issues

**Problem:** Initial DirectUARTtoLCD with scrolling buffer exceeded FPGA resources:
```
ERROR (RP0006): The number(17146) of logic exceeds the resource limit(8640)
```

**Solution:** Removed text_buffer array, simplified to cursor-only tracking:
- Before: 480-byte text buffer for scrolling
- After: Simple cursor position (cursor_x, cursor_y), write directly to LCD

**Result:** Synthesis successful, fits in GW1NR-9C.

### 5. LCD Hardware Verification

**Test:** Direct write to LCD buffer bypassing UART
```vhdl
text_addr <= std_logic_vector(to_unsigned(17, 10));  -- Position 17
text_data <= X"5A";  -- 'Z'
text_wr <= '1';
```

**Result:** ✅ 'Z' appeared on screen at position 17
**Conclusion:** LCD hardware, buffer, and display pipeline all functional.

### 6. UARTDiagnostic Success

**What it did:** Displayed hex dump of ALL writes in peripheral range
- Address check: `wb_adr(18 downto 12) = "1111111"`
- Range: 0x7F000-0x7FFFF (confirmed working)
- Output: Showed bootloader writing to memory

**Why it worked:** Captured EVERYTHING in upper address range, including:
- Disk controller writes
- LCD buffer writes
- UART writes
- All other peripherals

**Problem:** Too broad - captured non-UART traffic too.

---

## Architectural Insights

### Memory Map (19-bit Address Space)

```
0x00000 - 0x01FFF : Boot RAM (8KB BRAM)
0x02000 - 0x7DFFF : Unmapped (would be extended RAM)
0x7E000           : UART data register (SerialPort) [DISPUTED ADDRESS]
0x7EE00 - 0x7EEFF : LED output register
0x7F010 - 0x7F01F : Disk controller (RAMDiskController)
0x7F800 - 0x7FBFF : LCD text buffer (30x16 chars)
```

### Wishbone Bus Protocol

**Write Transaction:**
```
Clock cycle 1: Master asserts CYC=1, STB=1, WE=1, ADR=address, DAT=data
Clock cycle 2: Slave asserts ACK=1
Clock cycle 3: Master deasserts CYC, STB
```

**Key for DirectUARTtoLCD:** Must detect on cycle when CYC=1, STB=1, WE=1, and address matches.

### SerialPort Peripheral

**Interface:** Simple single-register device
- No internal address decoding (only one register)
- Write to address → transmit FIFO
- Read from address → receive FIFO
- Status via `tx_full`, `rx_empty` signals

**Connection:**
```vhdl
uart : entity work.SerialPort
    port map (
        stb_i => uart_stb_mux,  -- Controlled by address decoder
        we_i  => uart_we_mux,
        dat_i => uart_dat_mux,
        ...
    );
```

Where `uart_stb_mux` is enabled by stb_uart signal from address decoder.

---

## Boot Sequence Analysis

### From Simulation

**Bootloader execution trace:**
1. CPU starts at PC=0x00000
2. Executes memory check routine
3. Writes to UART for diagnostics:
   - Carriage returns
   - "G 00050 F 000C0 PC" (memory size, flags, program counter)
4. Attempts to read disk boot sector
5. Looks for "sys.CXE" in sectors 192-197
6. Fails (RAMDiskController only has 16 sectors)
7. Outputs "failed to mount XD0"

### Expected UART Output

```
[CR][LF]G 00050 F 000C0 PC
00000000 -> 00000000
00000000=00000090
failed to mount XD0
```

This is what should appear on LCD if DirectUARTtoLCD works correctly.

---

## Library and Synthesis Issues (Resolved)

### VHDL Library Conflicts

**Problem:** Mixing std_logic_arith/std_logic_unsigned with numeric_std
```
ERROR: operator "=" is overloaded
```

**Solution:** Use only numeric_std, explicit conversions:
```vhdl
-- Instead of: signal_a = conv_std_logic_vector(value, width)
-- Use: signal_a = std_logic_vector(to_unsigned(value, width))
```

### Gowin vs Xilinx Primitives

**Problem:** Xilinx SRL16E, RAMB16 primitives not available in Gowin

**Solutions:**
- SRL16E → Custom shift register FIFO
- RAMB16 → Gowin DPB (dual-port BRAM) primitive
- BUFG → Direct clock assignment (Gowin handles clock buffering automatically)

---

## Current Hypothesis

**The address "0111111000000000000" in stb_uart might be CORRECT for 0x3E000, not 0x7E000.**

Evidence:
1. Binary 0111111000000000000 = 0x3E000, not 0x7E000 as claimed in comments
2. DirectUARTtoLCD with this address → black screen
3. UARTDiagnostic with range 0x7F000-0x7FFFF → captured output (but too broad)

**Possible explanations:**
1. Comments are wrong, actual address IS 0x3E000
2. There's a missing high bit (maybe address should be 20 bits?)
3. The reference board uses different address mapping

**Next investigation needed:**
1. Check what address the bootloader actually writes to in simulation
2. Verify UARTDiagnostic captured UART data at which exact address
3. Check reference board implementation carefully

---

## Lessons Learned

1. **Binary/Hex Comments Must Match:** Found multiple instances where comments claimed one hex value but binary was different
2. **Simulation vs Synthesis:** Testbench may use different address decoding than actual hardware
3. **Resource Awareness:** GW1NR-9C has limited LUTs - avoid large arrays, use BRAM primitives
4. **Serial Timing is Hard:** 57600 baud with 27 MHz clock = 465 clocks/bit, very sensitive to sample offset
5. **Direct Bus Monitoring > Serial Decoding:** Bypassing protocol layers simplifies debugging
6. **Verify Working Components:** UARTDiagnostic worked - use same address range approach

---

## Files Modified (Chronological)

1. `vm/vhdl/tang_nano_kronos/src/UARTtoLCD.vhdl` - Serial decoder timing adjustments (abandoned)
2. `vm/vhdl/tang_nano_kronos/src/DirectUARTtoLCD.vhdl` - Created, multiple address attempts
3. `vm/vhdl/tang_nano_kronos/src/TangNano9KBoard.vhdl` - Integrated DirectUARTtoLCD
4. `vm/vhdl/tang_nano_kronos/sim/tb_kronos_simple.vhdl` - Added LCD/UART status read support
5. `vm/vhdl/tang_nano_kronos/sim/tb_direct_uart.vhdl` - Created testbench for DirectUARTtoLCD

---

## Tools Used

- **Gowin EDA:** Synthesis, place & route, bitstream generation
- **openFPGALoader:** FPGA programming via USB
- **GHDL:** VHDL simulation
- **GTKWave:** Waveform viewing
- **Python:** Boot sector extraction, binary manipulation
