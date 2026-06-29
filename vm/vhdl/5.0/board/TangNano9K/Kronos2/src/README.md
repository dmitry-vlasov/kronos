# Kronos CPU for Tang Nano 9K

This is a port of the Kronos 32-bit CPU to the Sipeed Tang Nano 9K FPGA development board.

## Board Specifications

- **FPGA**: Gowin GW1NR-9 (GW1NR-LV9QN88PC6/I5)
- **Logic Elements**: ~8,640 LUTs
- **Block RAM**: 468 Kbits
- **Clock**: 27 MHz crystal oscillator
- **USB**: USB-C with integrated UART bridge
- **Video**: HDMI output connector
- **Flash**: 32 Mbit SPI Flash
- **RAM**: 64 Mbit external PSRAM

## Current Implementation Status

### ✅ Completed

1. **Gowin Primitive Wrappers**
   - `GowinBlockRam.vhdl` - Block RAM wrapper (replaces Xilinx RAMB16_S36_S36)
   - `GowinDistrRam.vhdl` - Distributed RAM wrapper (replaces Xilinx RAM16X1D)

2. **Top-Level Board File**
   - `TangNano9KBoard.vhdl` - Main board integration
   - Kronos CPU instantiation
   - UART integration (115200 baud via USB-Serial)
   - Simple internal RAM (8KB for testing)
   - LED status indicators

3. **Pin Constraints**
   - `tangnano9k.cst` - Complete pin assignments
   - Clock, reset, LEDs, UART, HDMI outputs

### 🚧 In Progress / TODO

1. **Clock Generation**
   - Need to implement PLL for proper clock generation:
     - CPU clock: 27 MHz or 54 MHz
     - HDMI pixel clock: 25 MHz (640x480@60Hz)
     - HDMI serializer clock: 125 MHz (5x pixel clock)

2. **HDMI Terminal Integration**
   - Port SVO (Simple Video Out) HDMI library from examples
   - Integrate text terminal for video output
   - Connect UART output to HDMI display

3. **Memory Controller**
   - PSRAM controller for external memory (8MB)
   - Current: Only 8KB internal RAM for testing

4. **SPI Flash Controller**
   - Boot ROM / program storage
   - Execute-in-place (XIP) support

## Directory Structure

```
vm/vhdl/5.0/board/TangNano9K/
├── README.md                    # This file
├── TangNano9KBoard.vhdl         # Top-level board file
├── GowinBlockRam.vhdl           # Block RAM primitive wrapper
├── GowinDistrRam.vhdl           # Distributed RAM primitive wrapper
├── tangnano9k.cst               # Pin constraints file
└── kronos_tangnano9k.gprj       # Gowin project file (TODO)
```

## Resource Usage Estimates

| Component          | LUTs    | Block RAM |
|--------------------|---------|-----------|
| Kronos CPU Core    | ~5,000  | ~200 Kb   |
| HDMI Terminal      | ~600    | ~10 Kb    |
| UART               | ~100    | minimal   |
| PSRAM Controller   | ~300    | minimal   |
| **Total**          | ~6,000  | ~212 Kb   |
| **Available**      | 8,640   | 468 Kb    |
| **Remaining**      | ~2,640  | ~256 Kb   |

## Memory Map

```
0x00000 - 0x7FFFF : Main Memory (512KB address space)
                    Currently: 8KB internal RAM (0x00000 - 0x01FFF)
                    Future: External PSRAM
0x7FC00 - 0x7FC00 : UART (single byte register)
```

## Building the Project

### Prerequisites

1. Install Gowin IDE (Educational Edition is free)
2. Install RISC-V or similar toolchain for software development

### Steps

1. Open Gowin IDE
2. Create new project or open `kronos_tangnano9k.gprj`
3. Set device to: GW1NR-LV9QN88PC6/I5
4. Add all source files:
   - CPU core files from `vm/vhdl/5.0/cpu/*.vhdl`
   - Common files from `vm/vhdl/5.0/common/*.vhdl`
   - Board files from `vm/vhdl/5.0/board/TangNano9K/*.vhdl`
5. Set top-level entity to: `TangNano9KBoard`
6. Add constraints file: `tangnano9k.cst`
7. Run synthesis and place & route
8. Generate bitstream
9. Program FPGA via USB

## Using the UART Terminal

### Connection

The Tang Nano 9K has an integrated USB-to-UART bridge. When connected via USB-C:

- **Programming port**: For loading FPGA bitstreams
- **Serial port**: Appears as `/dev/ttyUSBx` (Linux) or `COMx` (Windows)
- **Baud rate**: 115200
- **Data bits**: 8
- **Parity**: None
- **Stop bits**: 1

### Linux Example

```bash
# Find the serial port
ls /dev/ttyUSB*

# Connect with screen
screen /dev/ttyUSB1 115200

# Or with minicom
minicom -D /dev/ttyUSB1 -b 115200
```

### Windows Example

Use PuTTY or any serial terminal:
- Port: COM3 (or whatever Windows assigns)
- Baud rate: 115200

## Differences from Spartan-3 Version

1. **Primitives**: Gowin DPB instead of Xilinx RAMB16_S36_S36
2. **Clock**: 27 MHz crystal instead of 50 MHz
3. **Video**: HDMI digital output instead of VGA analog
4. **Memory**: PSRAM instead of SRAM
5. **Storage**: SPI Flash instead of ATA/IDE
6. **Size**: Smaller FPGA, more careful resource management

## Testing

Current testing setup:

1. LEDs show CPU status:
   - LED[0]: CPU halted
   - LED[1]: CPU idle
   - LED[2]: Wishbone strobe
   - LED[3]: Memory access
   - LED[4]: UART access
   - LED[5]: PLL locked

2. UART echo test (once integrated)
3. HDMI test pattern (once integrated)

## Known Issues

- [ ] PLL clock generation not yet implemented (using direct 27 MHz)
- [ ] HDMI output tied to ground (integration pending)
- [ ] Only 8KB RAM instead of full PSRAM
- [ ] No SPI Flash support yet

## Next Steps

1. Implement PLL clock generation
2. Integrate SVO HDMI terminal
3. Test UART echo
4. Add PSRAM controller
5. Add SPI Flash support
6. Port test programs from Spartan-3 version

## References

- [Tang Nano 9K Wiki](https://wiki.sipeed.com/hardware/en/tang/Tang-Nano-9K/Nano-9K.html)
- [Gowin Semiconductor Documentation](http://www.gowinsemi.com/en/support/home/)
- [SVO - Simple Video Out](https://github.com/cliffordwolf/SimpleVOut)
- [Original Kronos CPU](../../../README.md)

## License

Same as original Kronos CPU - see parent directories for details.
