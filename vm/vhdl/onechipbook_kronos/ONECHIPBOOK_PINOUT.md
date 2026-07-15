# OneChipBook-12 pin assignments (authoritative)

FPGA: **Altera Cyclone EP1C12Q240** (12,060 LE, 239,616 bits M4K RAM), 240-pin PQFP.
Confirm the exact speed grade from the chip marking — assumed **C8N** (Intel refs also list C6N).
Source: *OneChipBook Series-12 Technical Reference, Rev 1.0* (8086YES!). All numbers below are FPGA pin numbers.

## ⚠ Still needed: master clock
The Technical Reference tables do **not** list the input oscillator frequency or its
FPGA clock pin (it's only in the full schematic, p.17). This is the one missing
constraint for a build — see the question to the user. The FPGA drives the SDRAM
clock out on pin 38; the *input* reference clock pin is TBD.

## Configuration / programming
- **Active Serial (AS)** to an EPCS config flash via a USB Blaster (a "simplified"
  one is included as a spare; recommended cable: Intel PL-USB-BLASTER-RCN).
- Flow: Quartus `.sof` → convert to `.pof` (EPCS device) → program EPCS in **AS mode**
  → power-cycle. (No volatile JTAG SRAM port is exposed on the front panel.)
- Front-panel ASP header: 1 DCLK, 2 GND, 3 nCONFIG(? "C_DONE"), 4 NC, 5 nCONFIG,
  6 nCE, 7 DATA_in, 8 nCS, 9 DATA_out, 10 GND.

## Status LEDs (×9)  — used for the bring-up test
| LED | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|-----|---|---|---|---|---|---|---|---|---|
| pin |43 |44 |45 |46 |47 |48 |49 |50 |240|

## Reset
- **RESET, active-low → pin 153** (also on expansion-slot pin 15; asserted by FN+R on the keyboard).

## SDRAM — 32 MB, 16-bit SDR (13 addr, 2 bank; 256 Mbit)
| Data | pin | Data | pin | Addr | pin | Ctrl | pin |
|------|-----|------|-----|------|-----|------|-----|
| D0 |181| D8 |222| A0 |203| RAS# |196|
| D1 |182| D9 |219| A1 |206| CAS# |195|
| D2 |183| D10|218| A2 |207| WE#  |194|
| D3 |184| D11|217| A3 |208| CS#  |197|
| D4 |185| D12|216| A4 |235| CKE  | 39|
| D5 |186| D13|215| A5 |234| CLK  | 38|
| D6 |187| D14|214| A6 |233| LDQM |193|
| D7 |188| D15|213| A7 |228| UDQM |223|
|    |   |    |   | A8 |227| BA0  |200|
|    |   |    |   | A9 |226| BA1  |201|
|    |   |    |   | A10|202|      |   |
|    |   |    |   | A11|225|      |   |
|    |   |    |   | A12|224|      |   |

## VGA — 18-bit colour (6:6:6) via resistor DAC (shared with S-Video/CVBS by mux)
- HSYNC 75, VSYNC 74
- R[5:0] = 104,101,100,99,98,95
- G[5:0] = 94,93,88,87,86,85
- B[5:0] = 84,83,82,79,78,77

## PS/2 keyboard
- CLK 68, DATA 67  (built-in keyboard MCU is in parallel with the external PS/2 port; FN+4 toggles)

## SD card slot  (SPI-mode mapping in parentheses)
- CLK 63 (SCLK), CMD 64 (MOSI), DAT0 62 (MISO), DAT3 65 (CS), DAT1 61, DAT2 66

## Serial — two DB9 ports (RS-232 levels off-board)
- DB9 #1: conn pins 1-7 → FPGA 1,2,3,4,5,6,7 (pin8 GND, pin9 VCC)
- DB9 #2: conn pins 1-7 → FPGA 8,11,12,13,14,15,16 (pin8 GND, pin9 VCC)
- (RS-232 convention: DB9 pin2 = RXD, pin3 = TXD → e.g. DB9#1 RXD=FPGA2, TXD=FPGA3)

## Audio — 6-bit R/L resistor DACs
- R[5:0] = 120,119,118,117,116,115 ; L[5:0] = 114,113,108,107,106,105

## USB (device)
- DP 239, DN 238

## DIP switches (×8)
- SW1..8 = 53,54,55,56,57,58,59,60. SW1 & SW2 also drive the VGA line-scan generator.

## Expansion slot (50-pin: 42 GPIO + RESET + power)
GPIO FPGA pins: 122,123,124,125,126,127,128,131,132,133,134,135,136,137,138,
139,140,141,143,156,158,159,160,161,162,163,164,165,166,167,168,169,170,173,
174,175,176,177,178,144,179,180.  Pin15=RESET(153). 41/43 GND, 45/47 +5V, 48 +12V, 50 -12V, 49 Audio-L.

## OSD / FN keys (handled by the keyboard MCU, independent of the FPGA)
FN+1 LCD↔VGA, FN+3 backlight, FN+4 built-in↔external kbd, FN+F3/F4/F5 OSD menus, **FN+R = assert RESET**.
