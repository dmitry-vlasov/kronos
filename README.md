# Kronos on Tang Nano 9K FPGA

Kronos is a 32-bit RISC CPU originally designed for Excelsior! OS. This port runs Kronos on the Tang Nano 9K development board (Gowin GW1NR-9C FPGA) with LCD display.

> **For current status, see [STATUS.md](STATUS.md).** Some details below describe
> earlier iterations (e.g. the `DirectUARTtoLCD` UART-monitor approach and a
> `0x7E000` UART address) that have been superseded: the console is now mapped
> directly to the LCD text buffer at `0x7F000`.

## Hardware

**Tang Nano 9K Board:**
- FPGA: Gowin GW1NR-9C (8640 LUTs, 6480 FFs, 26 x 18Kbit BRAM)
- Clock: 27 MHz crystal
- Display: 240x135 SPI LCD (ST7789 controller)
- Serial: USB-UART bridge (CH340 chip)
- LEDs: 6 onboard RGB LEDs
- Buttons: S1, S2 (reset, user)
- Flash: 32Mbit SPI flash (for FPGA config only - not accessible to user logic)

## Architecture

```
┌─────────────────────────────────────────────────────┐
│            Tang Nano 9K (GW1NR-9C)                  │
│                                                     │
│  ┌─────────────────────────────────────────────┐   │
│  │        Kronos 32-bit CPU Core               │   │
│  │  - Microcode ROM (40-bit instructions)      │   │
│  │  - Instruction Cache, Data Cache            │   │
│  │  - ALU, Registers, Wishbone Bus Master      │   │
│  └─────────────┬───────────────────────────────┘   │
│                │ Wishbone Bus (19-bit address)     │
│  ┌─────────────┴───────────────────────────────┐   │
│  │         Memory-Mapped Peripherals           │   │
│  │                                             │   │
│  │  0x00000: RAM (8KB BRAM, boot code)         │   │
│  │  0x7E000: UART (57600 baud)                 │   │
│  │  0x7EE00: LED output register               │   │
│  │  0x7F010: Disk controller (16 sectors)      │   │
│  │  0x7F800: LCD text buffer (30x16 chars)     │   │
│  └──────┬────────────────┬─────────────────────┘   │
│         │                │                         │
│  ┌──────┴───────┐  ┌────┴──────────────┐          │
│  │ DirectUART   │  │  SPI LCD Display   │          │
│  │   toLCD      │  │   240x135 pixels   │          │
│  │  (monitors   │  │   Text: 30x16      │          │
│  │ UART writes) │  │   8x8 font         │          │
│  └──────────────┘  └────────────────────┘          │
└─────────────────────────────────────────────────────┘
```

## Memory Map

```
19-Bit Address Space (0x00000 - 0x7FFFF):
  0x00000 - 0x01FFF : Boot RAM (8KB BRAM, loaded from BootROM.vhdl at startup)
  0x7F000           : Console -> LCD text buffer (also copied to UART TX)
  0x7EE00 - 0x7EEFF : LED output (6 LEDs, bit 0-5)
  0x7F010 - 0x7F01F : Disk controller (RAMDiskController, 16 sectors x 512 bytes)
  0x7F800 - 0x7FBFF : LCD text buffer (30 columns x 16 rows)
```

## Key Components

### Kronos CPU
- **Source:** `vm/vhdl/5.0/core/*.vhdl`
- **Features:** 32-bit architecture, microcode-based, Wishbone master
- **Clock:** 27 MHz (same as system clock)

### DirectUARTtoLCD
- **Source:** `vm/vhdl/tang_nano_kronos/src/DirectUARTtoLCD.vhdl`
- **Purpose:** Monitors Wishbone bus for UART writes, displays characters on LCD
- **Bypasses:** Serial encoding/decoding - captures writes directly from bus

### LCD Text Display
- **Source:** `vm/vhdl/tang_nano_kronos/src/ScrollingTextLCD.vhdl`
- **Format:** 30 columns x 16 rows, 8x8 font
- **Buffer:** 480 bytes at 0x7F800-0x7FBFF

### Boot ROM
- **Source:** Boot sector from `xd0.dsk` (first 512 bytes)
- **Location:** Initialized in BRAM at synthesis time
- **Function:** Checks memory, attempts to mount XD0 disk, loads OS

## Building

### Prerequisites
- Gowin EDA (IDE for synthesis, place & route, bitstream generation)
- openFPGALoader (command-line FPGA programmer)

### Synthesis
```bash
cd /home/dmitry/dev/kronos/vm/vhdl/tang_nano_kronos

# Open in Gowin IDE
gowin

# Or use command-line (if configured):
gw_sh tang_nano_kronos.tcl
```

### Programming
```bash
# Program SRAM (volatile - lost on power cycle)
openFPGALoader -b tangnano9k impl/pnr/tang_nano_kronos.fs

# Program Flash (persistent)
openFPGALoader -b tangnano9k -f impl/pnr/tang_nano_kronos.fs
```

## Project Structure

```
kronos/
├── vm/vhdl/
│   ├── 5.0/
│   │   ├── core/           # Kronos CPU VHDL files
│   │   └── board/          # Reference board implementations
│   └── tang_nano_kronos/
│       ├── src/            # Tang Nano 9K specific VHDL
│       │   ├── TangNano9KBoard.vhdl       # Top-level
│       │   ├── DirectUARTtoLCD.vhdl       # UART capture
│       │   ├── ScrollingTextLCD.vhdl      # LCD driver
│       │   ├── RAMDiskController.vhdl     # Disk emulation
│       │   ├── SerialPort.vhdl            # UART peripheral
│       │   └── tangnano9k.cst             # Pin constraints
│       ├── sim/            # Simulation testbenches
│       └── impl/           # Build output (bitstreams)
├── xd0.dsk                 # Excelsior! OS disk image (790KB)
└── README.md               # This file
```

## Debugging

### LED Indicators
- **LED0:** Heartbeat (1 Hz blink) - system clock working
- **LED1:** CPU halted status
- **LED2:** CPU idle status
- **LED3:** Wishbone bus cycle active
- **LED4:** Wishbone strobe (memory access)
- **LED5:** Wishbone acknowledge

### UART Output
```bash
# Monitor UART (57600 baud)
screen /dev/ttyUSB0 57600

# Or with minicom
minicom -D /dev/ttyUSB0 -b 57600
```

### Simulation
```bash
cd vm/vhdl/tang_nano_kronos/sim
ghdl -a --std=08 ../src/*.vhdl ../../5.0/core/*.vhdl tb_kronos_simple.vhdl
ghdl -e --std=08 tb_kronos_simple
ghdl -r --std=08 tb_kronos_simple --vcd=kronos.vcd
gtkwave kronos.vcd
```

## Known Issues

See [STATUS.md](STATUS.md) for current working status and technical details.

## Resources

- **Kronos Original:** Proprietary, part of Excelsior! system
- **Tang Nano 9K:** https://wiki.sipeed.com/hardware/en/tang/Tang-Nano-9K/Nano-9K.html
- **Gowin EDA:** http://www.gowinsemi.com/en/support/download_eda/
- **openFPGALoader:** https://github.com/trabucayre/openFPGALoader
