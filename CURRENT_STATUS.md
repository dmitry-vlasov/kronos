# Kronos Tang Nano 9K - Current Status

**Date:** 2026-02-08
**Status:** ✅ **DISPLAY WORKING** - Console output functional, bootloader running

## What's Working

### ✅ Hardware & Display
- **LCD Display**: Fully functional, 240x135 SPI LCD (ST7789)
- **Text Mode**: 30 columns x 16 rows with 8x8 font
- **Character Rendering**: All ASCII characters (0x20-0x7E) display correctly
- **Font Quality**: Clean, readable text including numbers, letters, symbols

### ✅ Console Output System
- **Direct Console Writes**: CPU writes to address 0x7F000 display on LCD
- **Character Filtering**: Only printable ASCII (0x20-0x7E) plus CR/LF
- **Cursor Tracking**: Proper line wrapping and newline handling
- **Display Stops at Line 15**: Prevents overwriting (no scrolling due to resource limits)

### ✅ Kronos CPU & Peripherals
- **CPU**: Running at 27 MHz
- **Boot ROM**: 8KB BRAM initialized with xd0.dsk boot sector
- **UART Peripheral**: SerialPort at 0x7F000 (mapped to console output)
- **RAM Disk**: 16 sectors (empty - cleared for testing)
- **Wishbone Bus**: Functional, all peripherals responding

### ✅ FPGA Synthesis
- **Target**: Gowin GW1NR-9C (Tang Nano 9K)
- **Resource Usage**: ~40% LUTs, ~30% FFs, ~46% BRAM
- **Build Time**: ~55 seconds total
- **Programming**: Via openFPGALoader, both SRAM and Flash modes work

## Current Behavior

**On Power-Up:**
1. LCD initializes with blank screen
2. Kronos CPU boots from xd0.dsk boot sector
3. Bootloader outputs diagnostic information to console
4. Display shows bootloader output (first 16 lines visible)

**Visible Output:**
```
G 00000050 F <many zeros>
<diagnostic hex data>
<patterns with zeros, '=' and '?' symbols>
```

## Known Issues

### ⚠️ Bootloader Looping
**Symptom**: Bootloader outputs excessive diagnostic data and appears to loop
**Impact**: "failed to mount XD0" message not visible (likely beyond line 15 or not reached)
**Root Cause**: Bootloader behavior differs from simulation - may be stuck in diagnostic/memory dump loop

**Evidence:**
- Display shows many lines of zeros and hex patterns
- Characters on bottom line overwrite rapidly (indicates continuous output)
- Expected error message not appearing in first 16 lines

### ⚠️ No Scrolling
**Limitation**: Display stops at line 15, cannot see output beyond first 16 lines
**Reason**: Scrolling implementation exceeds FPGA resource limits (11,731 LUTs > 8,640 available)
**Workaround**: None currently - limited to first 16 lines of output

## Code Cleanup Completed

### Removed
- ✅ Mock boot message from `init_lcd_buffer` (restored to blank)
- ✅ Unused signal declarations (`lcd_uart_*`, `lcd_scroll_*`, `scroll_enable`)
- ✅ Simplified LCD multiplexer (removed unused sources)
- ✅ Backup files ("TangNano9KBoard copy.vhdl", "*.backup")

### Current Architecture
```
CPU (0x7F000 write) → Console Output Logic → LCD Text Buffer → LCD Display
                      (character filtering)   (30x16 chars)     (ST7789 SPI)
```

## Files in Project

### Core Components (ACTIVE)
- `TangNano9KBoard.vhdl` - Top-level integration
- `Kronos.vhdl` - CPU core (32-bit, microcode-based)
- `SerialPort.vhdl` - UART peripheral (mapped to console)
- `RAMDiskController.vhdl` - Disk emulation (16 sectors)
- `lcd_text_display.v` - Verilog LCD controller with font ROM

### Debug/Test Modules (NOT INSTANTIATED)
- `DirectUARTtoLCD.vhdl` - Old UART capture approach (unused)
- `UARTtoLCD.vhdl` - Serial decoder (abandoned due to timing issues)
- `UARTDiagnostic.vhdl` - Hex dump display (used for early debugging)
- `TextScroller.vhdl` - Scrolling logic (resource limit issues)
- `UARTTestPattern.vhdl` - Test code

### Support Files
- `xd0.dsk` - Excelsior! OS disk image (790KB)
- `tangnano9k.cst` - Pin constraints
- `*.sdc` - Timing constraints

## Next Steps (If Desired)

### Option 1: Debug Bootloader Looping
- Investigate why bootloader outputs excessive diagnostic data
- Compare hardware execution with simulation
- Possibly modify boot ROM to skip diagnostic loops

### Option 2: Implement Resource-Efficient Scrolling
- Use dual-port BRAM primitives instead of distributed RAM
- Implement circular buffer with line offset instead of copying data
- Would allow viewing bootloader output beyond line 15

### Option 3: Accept Current Behavior
- Display is working correctly
- Bootloader is running
- Can see first 16 lines of output
- Serves as proof of concept for Kronos on Tang Nano 9K

## Technical Achievements

1. ✅ **Successfully ported Kronos CPU** from Xilinx to Gowin FPGA
2. ✅ **Replaced Xilinx primitives** (SRL16E, RAMB16) with Gowin equivalents
3. ✅ **Fixed multiple initialization bugs** (halted signal, Wishbone timing)
4. ✅ **Implemented direct console output** without UART serial encoding
5. ✅ **Verified LCD display chain** from CPU writes to screen pixels
6. ✅ **Characterized FPGA resource usage** and constraints

## Key Learnings

1. **Address Decoding**: Binary literals in VHDL must match hex comments exactly
2. **BRAM Inference**: Large arrays need explicit BRAM primitives to avoid LUT explosion
3. **Serial Timing**: 57,600 baud at 27 MHz (465 clocks/bit) is sensitive to sampling
4. **Direct Bus Monitoring**: Simpler than serial protocol decoding for debug
5. **Resource Planning**: GW1NR-9C is capable but requires careful resource management

## Contact Info

**Hardware**: Tang Nano 9K (Sipeed)
**FPGA**: Gowin GW1NR-9C (8640 LUTs, 26 BRAM blocks)
**Tools**: Gowin EDA, openFPGALoader, GHDL
**Original Design**: Kronos v5.0 (Excelsior! OS)
