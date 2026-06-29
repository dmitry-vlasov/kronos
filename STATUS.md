# Kronos Tang Nano 9K - Current Status

**Last Updated:** 2026-02-08

## Current Issue: Black LCD Screen

### Symptom
- FPGA synthesizes and programs successfully
- Heartbeat LED blinking (system clock works)
- LCD screen remains black (no bootloader output visible)

### What Should Appear
```
G00000050 F 000000C0 PC
00000000 -> 00000000
00000000=00000090
```

### Root Cause Investigation
The DirectUARTtoLCD module is supposed to capture CPU writes to UART address (0x7E000) and display them on LCD. Current status after multiple address fixes:

1. ✅ **Verified in simulation:** CPU writes to UART correctly
2. ✅ **LCD hardware works:** Direct writes to LCD buffer (0x7F800) display correctly
3. ❌ **DirectUARTtoLCD not capturing:** Screen black despite correct address checks

**Latest attempt:** Changed DirectUARTtoLCD to match exact UART address `"0111111000000000000"` used by SerialPort peripheral (TangNano9KBoard.vhdl line 1014), but screen still black.

## Working Features

### ✅ Confirmed Working
- FPGA synthesis and programming
- 27 MHz system clock (heartbeat LED proves this)
- LCD hardware (manual buffer writes display correctly)
- Kronos CPU execution (simulation shows boot sequence)
- UART writes from CPU (visible in simulation at 0x7E000)
- Wishbone bus infrastructure
- Memory (8KB BRAM with boot sector)

### ✅ Successfully Ported
- Xilinx primitives → Gowin equivalents
  - SRL16E → shift register logic
  - RAMB16 → DPB (Dual Port Block RAM)
- Fixed `halted` signal initialization bug (Decode.vhdl)
- Fixed Wishbone RAM timing (proper ACK delays)
- Address decoding to prevent bus hangs

## Not Working

### ❌ DirectUARTtoLCD Capture
**Problem:** UART writes from CPU not being captured and displayed on LCD

**Symptoms:**
- Screen remains black
- No characters appear despite bootloader running
- Multiple address configurations tried (range match, exact match) - all result in black screen

**Theories:**
1. Address value in TangNano9KBoard.vhdl comment may be wrong (says 0x7E000 but binary is different)
2. Wishbone bus timing issue - write happening but not latched
3. CPU might not be executing far enough to output UART text
4. DirectUARTtoLCD state machine issue

### ❌ Serial Output to PC
**Status:** Not implemented

**Reason:** Focus on LCD display first. Physical SerialPort exists but TX line not connected to external world in current design.

## Resource Usage

### FPGA Utilization (Estimated)
- LUTs: ~3500 / 8640 (40%)
- Flip-Flops: ~2000 / 6480 (30%)
- Block RAM: ~12 / 26 blocks (46%)
- Plenty of resources available

### Build Time
- Synthesis: ~20 seconds
- Place & Route: ~30 seconds
- Bitstream: ~5 seconds

## Hardware Configuration

### Tang Nano 9K Connections
```
Pin Assignments (tangnano9k.cst):
  27 MHz Clock: 52
  LED0-5: 10, 11, 13, 14, 15, 16
  UART: 17 (TX), 18 (RX)
  LCD SPI: 76 (CS), 49 (CLK), 48 (MOSI), 47 (DC), 77 (RESET)
  Button S1: 3 (system reset)
```

### Memory Configuration
- **Boot ROM:** 8KB at 0x00000, initialized with first 2048 bytes of xd0.dsk
- **Disk:** 16 sectors (8KB) in RAMDiskController, initialized with xd0.dsk sectors 0-15
- **LCD Buffer:** 480 bytes at 0x7F800

### Clock Configuration
- System clock: 27 MHz (direct from crystal, no PLL)
- CPU clock: 27 MHz (same as system)
- UART: 57600 baud (465 clocks per bit at 27 MHz)

## Test Results

### Simulation Results ✅
```
UART writes detected at 0x7E000:
  0x0D (CR)
  0x0A (LF)
  'G', '0', '0', '0', '5', '0', ' ', 'F'
  ...
```

Simulation confirms bootloader executes and writes to UART correctly.

### Hardware Results ❌
- LED0: Blinking (heartbeat OK)
- LED1-5: Various states (CPU running)
- LCD: Black screen (DirectUARTtoLCD not working)

## Next Steps

### Immediate Debug Tasks
1. **Verify CPU is actually reaching UART writes in hardware**
   - Add LED indicator when DirectUARTtoLCD detects write
   - Verify wb_cyc, wb_stb, wb_we, wb_adr signals in hardware

2. **Check if address binary value is actually 0x7E000**
   - Convert "0111111000000000000" to hex properly
   - May be 0x3E000 instead of 0x7E000

3. **Try capturing ANY Wishbone write**
   - Temporarily modify DirectUARTtoLCD to capture all writes
   - See if any bus activity is happening at all

4. **Check UARTDiagnostic approach**
   - Previous hex dump display worked (showed "00000000=00000090")
   - Compare UARTDiagnostic address check with DirectUARTtoLCD

### Alternative Approaches
1. **Use UARTDiagnostic instead of DirectUARTtoLCD**
   - UARTDiagnostic successfully captured writes before
   - Displays as hex dump instead of ASCII text
   - At least proves capture mechanism works

2. **Add hardware debugging signals**
   - Export DirectUARTtoLCD internal signals to LEDs
   - Monitor write_detected, state machine, cursor position

3. **Simplify DirectUARTtoLCD further**
   - Remove state machine
   - Directly write captured byte to LCD position 0
   - Increment position on each write

## File Status

### Modified Files (Latest Session)
- `vm/vhdl/tang_nano_kronos/src/DirectUARTtoLCD.vhdl` - Multiple address check variations
- `vm/vhdl/tang_nano_kronos/src/TangNano9KBoard.vhdl` - UART routing and muxing

### Backup Files
- Multiple .backup and "copy" files exist in src/ directory
- Should be cleaned up after working solution found

### Documentation
- Too many .md files created during debugging
- Being consolidated into: README.md, STATUS.md (this file), FINDINGS.md

## Known Good States

### Last Working Configuration
**UARTDiagnostic hex dump display** (before DirectUARTtoLCD):
- Successfully showed "00000000=00000090 ?20" on LCD
- Proved CPU writes to bus are happening
- Used address range check: `wb_adr(18 downto 12) = "1111111"`

This proves the hardware chain works:
- CPU → Wishbone bus → Capture module → LCD buffer → LCD display

The issue is specifically with DirectUARTtoLCD's address matching logic.

## Contact / Support

**Hardware:**
- Board: Tang Nano 9K (Sipeed)
- FPGA: Gowin GW1NR-9C
- LCD: ST7789 240x135

**Software:**
- Gowin EDA: Latest version
- openFPGALoader: Latest from GitHub
- Simulation: GHDL 2.0+

**Disk Images:**
- xd0.dsk: 790KB Excelsior! OS disk (located in project root)
- xd1.dsk: 21MB extended disk (not used yet)
