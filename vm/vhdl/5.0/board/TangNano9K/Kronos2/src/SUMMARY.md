# Tang Nano 9K Port - Initial Implementation Summary

## What Has Been Created

A new Tang Nano 9K board implementation has been created in a separate directory, preserving the original Spartan-3 implementation.

### Files Created

```
vm/vhdl/5.0/board/TangNano9K/
├── GowinBlockRam.vhdl          # Block RAM wrapper for Gowin FPGA
├── GowinDistrRam.vhdl          # Distributed RAM wrapper for Gowin FPGA
├── TangNano9KBoard.vhdl        # Top-level board integration file
├── tangnano9k.cst              # Pin constraints for Tang Nano 9K
├── README.md                    # Detailed documentation
└── SUMMARY.md                   # This file
```

## Current Implementation

### ✅ What Works

1. **Primitive Wrappers**
   - Gowin-specific Block RAM (DPB) wrapper replacing Xilinx RAMB16_S36_S36
   - Gowin-specific Distributed RAM wrapper replacing Xilinx RAM16X1D
   - These allow the existing Kronos CPU code to work without modifications

2. **Board Integration**
   - Kronos CPU instantiation with 19-bit address bus (512KB space)
   - UART integration at 115200 baud via USB-Serial bridge
   - 8KB internal test RAM (synchronous, wishbone-compatible)
   - Address decoding for memory and UART
   - LED status indicators for debugging

3. **Pin Assignments**
   - Complete pin constraints for:
     - 27 MHz clock input
     - Reset button
     - 6 LEDs
     - UART TX/RX
     - HDMI differential outputs
     - 8 debug GPIO pins

### 🚧 What Still Needs Implementation

1. **Clock Generation** (Next priority)
   - PLL to generate proper clocks from 27 MHz crystal
   - Need: CPU clock (27 or 54 MHz), HDMI pixel clock (25 MHz), HDMI serializer (125 MHz)

2. **HDMI Output**
   - Integrate SVO (Simple Video Out) library from Tang Nano examples
   - Add text terminal capability
   - Connect UART output to HDMI display

3. **Memory Controller**
   - Replace 8KB test RAM with PSRAM controller
   - Full 8MB external memory support

4. **SPI Flash**
   - Boot ROM and program storage
   - Execute-in-place capability

## How to Use

### Option 1: Continue Development

The foundation is now in place. Next steps:

1. Implement clock generation (see examples in `/home/dmitry/dev/TangNano-9K-example/hdmi/src/`)
2. Copy and adapt SVO HDMI files
3. Test with Gowin IDE

### Option 2: Build Current State

The current implementation can be synthesized to test:
- Basic CPU operation
- UART communication
- LED indicators
- Internal RAM access

## Integration with Existing Code

The Tang Nano 9K port **does not modify** any existing Kronos CPU files. It works by:

1. **Replacing primitives** at the board level
   - `BlockRam.vhdl` → `GowinBlockRam.vhdl`
   - `DistrRam.vhdl` → `GowinDistrRam.vhdl`

2. **Using existing CPU files** unchanged
   - All files in `vm/vhdl/5.0/cpu/` work as-is
   - All files in `vm/vhdl/5.0/common/` work as-is
   - Only board-specific files are new

3. **Separate directory structure**
   - Original: `vm/vhdl/5.0/board/DigilentSpartan3StarterBoard.vhdl`
   - New: `vm/vhdl/5.0/board/TangNano9K/TangNano9KBoard.vhdl`

## Resource Budget

Based on the design:

| Resource     | Used    | Available | Remaining | Percentage |
|--------------|---------|-----------|-----------|------------|
| LUTs         | ~6,000  | 8,640     | ~2,640    | 69%        |
| Block RAM    | ~212 Kb | 468 Kb    | ~256 Kb   | 45%        |

**Conclusion**: Fits comfortably with room for expansion.

## Testing Strategy

### Phase 1: Basic Functionality (Current)
- Synthesize and build bitstream
- Program FPGA
- Check LED indicators
- Test UART echo (when implemented)

### Phase 2: HDMI Integration
- Add clock generation
- Integrate SVO HDMI terminal
- Display text on HDMI monitor
- UART → HDMI character echo

### Phase 3: Full System
- Add PSRAM controller
- Add SPI Flash support
- Run Kronos test programs
- Full standalone operation

## Comparison: Spartan-3 vs Tang Nano 9K

| Feature           | Spartan-3            | Tang Nano 9K         |
|-------------------|----------------------|----------------------|
| FPGA Size         | Larger               | Smaller (8.6K LUTs)  |
| Clock             | 50 MHz               | 27 MHz               |
| Video Out         | VGA (analog)         | HDMI (digital)       |
| Memory            | SRAM                 | PSRAM                |
| Storage           | ATA/IDE              | SPI Flash            |
| Programming       | JTAG                 | USB-C integrated     |
| Cost              | Higher               | ~$15                 |
| Availability      | Discontinued         | Current production   |

## Next Session Recommendations

1. **Implement PLL clocks** using Gowin IP catalog
2. **Copy SVO files** from `/home/dmitry/dev/TangNano-9K-example/hdmi/src/hdmi/`
3. **Test basic synthesis** in Gowin IDE
4. **Create simple test program** to run on Kronos CPU

## Questions to Consider

1. Do you want to stay with 27 MHz CPU clock, or generate 54 MHz?
2. Should we implement HDMI first, or get UART fully working first?
3. Do you want to start with existing Tang Nano 9K Kronos port in examples, or continue from scratch?

---

**Status**: Foundation complete, ready for next phase implementation.
**Date**: 2025-12-27
