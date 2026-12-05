# OneChipBook-12 pin assignments (authoritative)

FPGA: **Altera Cyclone EP1C12Q240** (12,060 LE, 239,616 bits M4K RAM), 240-pin PQFP.
Speed grade **C8N CONFIRMED** — the TR Rev1.01 schematic names U1 as EP1C12Q240C8N.
Source: *OneChipBook Series-12 Technical Reference, Rev 1.0* (8086YES!). All numbers below are FPGA pin numbers.

## Clock (confirmed from schematic p.17)
- **Master oscillator: 21.47727 MHz → pin 28** (`CLK0/LVDSCLK1p`, net `CLK21M`). This is the CPU clock input.
- Pin 29 (`CLK1/LVDSCLK1n`, net `EXTCLK`) = alternate external clock input.
- Pin 38 (`IO38/PLL1_OUTp`, net `MCLK`, via R8 33Ω) = **SDRAM clock, a PLL1 output** — the SDRAM is clocked by the FPGA's PLL, not the raw oscillator. Pin 39 (`PLL1_OUTn`) = `MCKE`.
- The shipped build feeds pin 28 into `src/system_pll.vhdl` (altpll, ×6/5 = 25.77 MHz CPU clock); `sd_clk` (pin 38) follows the system clock with no phase shift. `src/video_pll.vhdl` (×3 = 64.43 MHz) clocks the no-card fallback raster of `video_in`.
- Active Serial config pins (from schematic): 24 nCSO/AS_CS, 25 DATA0/AS_DI, 36 DCLK/AS_CK, 37 ASDO/AS_DO, 26 nCONFIG.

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

## Serial — two DB9 ports.  **MEASURED, 2026-07-19.  3.3 V TTL, NOT RS-232.**

The vendor Technical Reference's DB9 table is WRONG for this hardware. It says
`conn pin N → FPGA pin N, pin8 GND, pin9 VCC`; the board does not do that, and
following it cost a long debugging detour. These numbers were measured on the
real machine with a meter (black lead on the VGA connector shell) and then
confirmed by receiving actual console text:

  1# DB9 = the LEFT of the two (external rear view; the console port)
    - **pin 9 = GND**
    - **pin 2 = board TX**  (this is FPGA pin 3 = uart_txd, 57600 8N1)
    - pin 5 = +5 V VCC — KEEP A TTL ADAPTER OFF THIS PIN
    - the remaining pins read +3.3 V (unused FPGA pins are reserved
      AS INPUT TRI-STATED, so weak pull-ups hold them high, and an idle
      uart_txd sits at 3.3 V too — which is why voltage alone cannot pick
      TX out of the group; find it by connecting and power-cycling)

TX on pin 2 is **DCE** convention (the board transmits on 2, receives on 3), so
a straight-through cable to a PC is correct and a null-modem is not.

**LEVELS: the DB9 pins go straight to FPGA I/O through 100 Ω series resistors
(R9–R22 in the schematic). There is no MAX232 or any transceiver on this path.**
Use a 3.3 V USB-TTL adapter. Connecting a real ±12 V RS-232 port would destroy
the FPGA.

Receive is on (`UART_RX_EN`, default true in OneChipBook): uart_rxd = FPGA 2 =
DB9 pin 6 (measured 2026-09-05, see the ribbon section below).

FPGA-side pin groups, for reference: 1#DB9 uses FPGA 1..7,
2#DB9 uses FPGA 8,11,12,13,14,15,16.

## Audio — 6-bit R/L resistor DACs
- R[5:0] = 120,119,118,117,116,115 ; L[5:0] = 114,113,108,107,106,105
- Used by `../gpu/host/audio_in.vhdl` (the card's sound, I/O 046h-047h).

## USB (Type-A socket = HOST side, used by `usb_mouse`)
- DP 239, DN 238 (TR p.13: DP2/DN2), straight to the FPGA. Pin 1 carries **5 V** (measured
  2026-11-26), so a device plugged in is powered. Used as a low-speed host for a mouse:
  `src/usb/usb_mouse.vhdl` (registers 0x044-0x045, bench `sim/usb/run_usb.sh`).

## DIP switches (×8)
- SW1..8 = 53,54,55,56,57,58,59,60. SW1 & SW2 also drive the VGA line-scan generator.

## Expansion slots (50-pin, 42 GPIO + RESET + power) — full contact map, TR Rev1.01 p.9/p.11

The INTERNAL card slot (item 17) and the EXTERNAL cartridge slot (item 4) carry
THE SAME FPGA pins in parallel (TR p.5 states it; the two tables agree) with
**ONE exception: contact 4 = FPGA 125 on the external slot but FPGA 121 on the
internal slot** (both IOs exist with their own series resistors in the
schematic, so this is a real difference, not a typo — treat contact 4 as
slot-dependent). Only one slot usable at a time; the idle slot is a stub on
every line. **Every slot IO passes through a 100Ω series resistor on the
motherboard (R51–R94).** Only TWO ground contacts (41/43) serve all 42
signals — mind simultaneous-switching noise on wide fast buses (slow slew,
consider halving the link clock if flaky).

| contact | FPGA | contact | FPGA |
|---|------|---|------|
| 1 | 122 | 2 | 123 |
| 3 | 124 | 4 | **125 ext / 121 int** |
| 5 | 126 | 6 | 127 |
| 7 | 128 | 8 | 131 (DPCLK5) |
| 9 | 132 | 10 | 133 |
| 11 | 134 | 12 | 135 |
| 13 | 136 | 14 | 137 |
| 15 | RESET (153) | 16 | 138 |
| 17 | 139 | 18 | 140 |
| 19 | 141 | 20 | 143 (PLL2_OUTn) |
| 21 | 156 | 22 | 158 |
| 23 | 159 | 24 | 160 |
| 25 | 161 | 26 | 162 |
| 27 | 163 | 28 | 164 |
| 29 | 165 | 30 | 166 |
| 31 | 167 | 32 | 168 |
| 33 | 169 | 34 | 170 (DPCLK4) |
| 35 | 173 | 36 | 174 |
| 37 | 175 | 38 | 176 |
| 39 | 177 | 40 | 178 |
| 41 | GND | 42 | 144 (PLL2_OUTp) |
| 43 | GND | 44 | 179 |
| 45 | +5V | 46 | 180 |
| 47 | +5V | 48 | **+12V** |
| 49 | Audio-L | 50 | **−12V** |

**What `kronos_onechip` drives on the slot** (kronos_onechip.qsf; the bus is
doc/BUS.md §4/§5b, the video return path doc/GPU.md §10):

| contact | FPGA | signal | | contact | FPGA | signal |
|---|---|---|---|---|---|---|
| 42 | 144 | XB_CLK (bus clock out) | | 1 / 3 / 6 | 122 / 124 / 127 | REQ1# / REQ2# / REQ3# |
| 26-33 | 162-169 | BD0-BD7 | | 2 / 5 / 21 | 123 / 126 / 156 | GNT1# / GNT2# / GNT3# |
| 40 | 178 | FRAME# | | 8 | 131 (DPCLK5) | PCLK (card video clock in) |
| 37 | 175 | VLD# | | 18 / 19 | 140 / 141 | HS / VS in |
| 38 | 176 | RDY# | | 9-14, 16, 17 | 132-139 | VD0-VD7 in |
| | | | | 7 | 128 | CON_TX (console bytes out to the card) |

Notes:
- **PLL2_OUTp/n = FPGA 144/143 = contacts 42/20** (schematic U1: IO144/PLL2_OUTp,
  IO143/PLL2_OUTn). Contact 42 sits between the GND contacts — ideal for a
  forwarded clock output.
- DPCLK5/DPCLK4 (FPGA 131/170, contacts 8/34) are dedicated clock-network
  inputs on the Cyclone — use these if a card ever drives a clock INTO the FPGA.
- **Audio-L (contact 49) ties into the board's SOUND_L analog path** — an
  expansion card can inject audio into the built-in amplifier/speakers/volume
  knob (mono; DC-block and attenuate to the 6-bit-ladder's level range).
- ±12V on 48/50: keep card pins and probes away unless deliberately used.

## OSD / FN keys (handled by the keyboard MCU, independent of the FPGA)
FN+1 LCD↔VGA, FN+3 backlight, FN+4 built-in↔external kbd, FN+F3/F4/F5 OSD menus, **FN+R = assert RESET**.

## Built-in module interface (TR item 18) = an ESP-01S WiFi socket, P15

**The 2x4 header next to the internal ASP header is a factory ESP-01S socket.**
The TR calls it "18. Built-in module Interface" (p.5) and does not document it,
but the Rev0.3 schematic (TR p.19) names the component outright: `P15`,
value **`ESP-01S`**, with the module's own pinout
`1 GND / 2 TXD / 3 IO2 / 4 EN / 5 IO0 / 6 RST / 7 RXD / 8 3V3`.
The silkscreen on the board says `ESP-01S` too.

| P15 | ESP signal | net | connects to | evidence |
|-----|-----------|-----|-------------|----------|
| 1 | GND  | GND    | ground                   | `PIP1501` in the GND net |
| 2 | TXD  | USBP1  | **FPGA 237** (R184 10k)  | `NLUSBP1 = {PIP1502, PIR18402, PIU10237}` |
| 3 | IO2  | —      | **not connected**        | `PIP1503` in the single-pin block |
| 4 | EN   | VCC33  | tied high (always enabled)| `PIP1504` in the VCC33 net |
| 5 | IO0  | —      | **not connected**        | `PIP1505` in the single-pin block |
| 6 | RST  | —      | **not connected**        | `PIP1506` in the single-pin block |
| 7 | RXD  | USBN1  | **FPGA 236** (R185 10k)  | **MEASURED 2026-09-05** — see below |
| 8 | 3V3  | VCC33  | the board's 3.3 V rail   | `PIP1508` in the VCC33 net |

- The net names `USBP1`/`USBN1` are **legacy**: the real USB device port is
  `USBP2`/`USBN2` = FPGA **239/238** (TR p.13). Nothing USB is on P15.
- FPGA 236 for RXD started as an inference (the PDF's text layer drops tokens,
  so R185's pin refs are missing and absence proved nothing). **It is now
  CONFIRMED BY MEASUREMENT, 2026-09-05**: with the `esp_bridge` bitstream
  loaded, a SLIP-framed ICMP echo sent from the host to the ESP over the
  console DB9 was answered. That packet's only path to the module is
  DB9 p6 -> FPGA 2 -> bridge -> **FPGA 236** -> P15 p7, so both ESP pins are
  established. Nothing about the ESP wiring is inferred any more.
- **IO0 and RST are unconnected → the FPGA cannot put the module into flash
  mode.** Use the stock AT firmware (`AT+CIPMODE=1` = transparent TCP<->UART);
  reflashing needs IO0 jumpered to GND at power-up plus an external USB-serial
  adapter on the socket pins.
- Only TXD/RXD are wired: **no hardware flow control.** The FPGA-side UART must
  keep up at whatever baud is set or bytes are lost.
- 236/237 are `esp_txd`/`esp_rxd` in `kronos_onechip.qsf` (115200 8N1, the
  second DL11 at I/O 0F0h). Careful: 235/234/233 next door are SDRAM A4/A5/A6.

## Why the vendor DB9 table is wrong — the ribbon, not the table

The schematic shows the two DB9s are **not** on the motherboard: they are
`P9`/`P10`, **PH2.0-9P** headers labelled **PLAYER1 / PLAYER2** (the MSX
joystick-port convention: 7 IO + GND + VCC), joined to the rear D-sub shells by
ribbon cables (visible in TR p.5). The TR p.13 table gives the FPGA -> PH2.0
mapping; **the ribbon re-orders it on the way to the DB9.** That is the whole
explanation for the 2026-07-19 measurement disagreeing with the document.
So the FPGA-side pin sets are right (1#DB9 = FPGA 1-7, 2#DB9 = FPGA 8, 11-16)
while the DB9 contact positions must still be measured per connector.

## The DB9s are P9/P10 (PH2.0-9P) — FULL FPGA<->connector map from the schematic

The rear D-sub shells are NOT on the motherboard. They hang off **`P9`/`P10`,
PH2.0-9P** headers labelled **PLAYER1 / PLAYER2** (MSX general-purpose I/O
convention) by ribbon. Every signal passes a **100R series resistor (R9-R22)**.
Traced net by net from the Rev0.3 netlist (`NLIO1`..`NLIO8`, `NLIO11`..`NLIO16`
= {connector pin, R<n>.1}; `R<n>.2` = the FPGA pin):

| PH2.0 pin | P10 = **1# DB9** | P9 = **2# DB9** | via |
|---|---|---|---|
| 1 | **+5 V (VCC)** | **+5 V (VCC)** | — |
| 2 | **GND** | **GND** | — |
| 3 | FPGA 7 | FPGA 16 | R15 / R22 |
| 4 | FPGA 6 | FPGA 15 | R14 / R21 |
| 5 | FPGA 5 | FPGA 14 | R13 / R20 |
| 6 | FPGA 4 | FPGA 13 | R12 / R19 |
| 7 | **FPGA 3 = uart_txd** | FPGA 12 | R11 / R18 |
| 8 | **FPGA 2 = uart_rxd** | FPGA 11 | R10 / R17 |
| 9 | FPGA 1 | FPGA 8 | R9 / R16 |

Note the FPGA pins run in ASCENDING order as the connector pin DESCENDS 9->3.
P10 = 1# DB9 because the TR p.13 gives 1# DB9 = FPGA 1-7.

### The PH2.0 -> D-sub ribbon permutation — SOLVED 2026-09-05

It is the **standard 10-pin-IDC-to-DE9 pattern**, applied with the PH2.0 pins in
REVERSE order (PH2.0 pin p behaves as IDC position 10-p; IDC odd 2m-1 -> DB9 m,
IDC even 2m -> DB9 5+m):

| PH2.0 pin | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|---|---|---|---|
| **DB9 pin** | **5** | **9** | 4 | 8 | 3 | 7 | **2** | **6** | 1 |

**Four independent measured anchors, all fitting:** DB9 5 = +5 V and DB9 9 = GND
(both ports, 2026-09-05), DB9 2 = FPGA 3 = uart_txd (2026-07-19), DB9 6 =
FPGA 2 = uart_rxd (2026-09-05 — this also closes the long-open "which DB9 pin is
the console RX" question). That it reproduces an industry-standard convention
rather than a random permutation is strong corroboration.

**Careful with TX/RX wording.** Board-side names: **DB9 pin 2 = uart_txd (the
board TRANSMITS), DB9 pin 6 = uart_rxd (the board RECEIVES)**. A USB-TTL adapter
therefore takes its RX from pin 2 and drives pin 6.

### Resulting full rear-connector maps

| DB9 pin | 1# DB9 (P10) | 2# DB9 (P9) |
|---|---|---|
| 1 | FPGA 1 | FPGA 8 |
| 2 | **FPGA 3 = uart_txd** | FPGA 12 |
| 3 | FPGA 5 | FPGA 14 |
| 4 | FPGA 7 | FPGA 16 |
| 5 | **+5 V** | **+5 V** |
| 6 | **FPGA 2 = uart_rxd** | FPGA 11 |
| 7 | FPGA 4 | FPGA 13 |
| 8 | FPGA 6 | FPGA 15 |
| 9 | **GND** | **GND** |

Rows 5/9 and (for P10) 2/6 are MEASURED; the other five follow from the
convention above and should be beacon-confirmed before being relied on. Getting
one wrong is harmless in itself — a mis-identified signal pin lands on a
tri-stated Cyclone input, not on a rail — provided power and ground come from
the measured pins 5 and 9.

**Tapping at P9 avoids the ribbon entirely** — a PH2.0-9P pigtail gives 7 FPGA
GPIOs plus power inside the case, with the map above known exactly.

## No RTC on the board — a DS3231 was added (as built below)

Full IC list from the schematic: U1 EP1C12Q240 · U2 K4S561632E SDRAM ·
U4 74HC00 · U5 74HC74 · U6/U7 TS5V330 video muxes · U8 CH340C ·
U9 AMS1117-3.3 · U10 EPCS4N · U11 PAM8403 · U12 NC7WZU04 · U13 IP2312 charger ·
U14 SX1308 · U15 PW2224 · U16 XR2981. One crystal, `X1 = 21.47727 MHz`.
**No RTC chip, no 32.768 kHz crystal, no coin-cell holder.** The 1986 epoch is
a hardware fact, not a configuration ([[excelsior-clock-and-geometry]]).

The nets `I2C_CLK` / `I2C_DAT` do exist, but they land on **`P12` (CON15x2,
30-pin) = the keyboard-MCU / OSD interface** (TR item 22) alongside MCU_TXD/RXD,
the ASP signals, VCC33, VBATADC and CHGLED. That bus belongs to the MCU
subsystem, **not to the FPGA**. P12's spare pins (23, 25-28) are unconnected on
the motherboard side too, so they are not usable as GPIO.

**AS BUILT 2026-09-05** — DS3231 soldered inside the case:

| module pin | to | which is |
|---|---|---|
| `3V3` | `P15` pin 8, solder side | VCC33 |
| `GND` | `P15` pin 1, solder side | ground |
| `SDA` | `P9` pin 8 | **FPGA 11** |
| `SCL` | `P9` pin 9 | **FPGA 8** |
| `NC`  | — | unrouted on the module |

Module pull-ups measured 4.64k / 4.58k (marked `472`), tied to its own VCC, so
the bus idles at 3.3 V and the FPGA must drive **open-drain**. Bit-bang at
100 kHz. Bring-up bitstream: `rtc_probe` (DIP SW2 sets the clock from its
`SET_*` generics and clears OSF). FPGA 12 is no longer the supply and is free.

**FPGA 8 and 11 are now CLAIMED by `kronos_onechip`** (`rtc_scl` / `rtc_sda`,
weak pull-ups on, so an absent module reads as a clean NACK): `src/i2c_rtc.vhdl`
polls the DS3231 once a second and its reading feeds the io2 `gettime` in
`src/sd_disk_controller.vhdl`. They are no longer spare pins.

**FPGA 12 is the ESP RST wire (MEASURED 2026-09-14).** The ESP-01S module's
RST pin is soldered to contact 3 of the rear 2# DB9. The ribbon convention
above put that at FPGA 14, but a pulse on FPGA 14 rebooted nothing. Driving a
mask of all five spare lines (`src/esp_reset.vhdl`, I/O 0x0F4) and bisecting
(`esprst all` then one mask at a time, watching the ESP's boot banner arrive
as a FIFO overrun on the SLIP UART) showed that **only FPGA 12 reboots the
module** -- 14, 13, 15, 16 do nothing. So contact 3 of the 2# DB9 is FPGA 12
(the row this table gave as DB9 pin 2), not FPGA 14; the ribbon map is off by
one position for this connector. A 20 ms open-drain low pulse on FPGA 12
reboots the ESP, which then re-associates in ~40-45 s at RSSI ~-78 and reaches
the Internet again -- confirmed on 2026-09-14 from a silent-radio state.
`src/esp_reset.vhdl` keeps the full 5-line mask (harmless; unconnected
contacts just get pulled low); `esprst` with no argument now targets FPGA 12.
FPGA 13, 15, 16 (2# DB9 contacts 7, 8, 4) remain free.

Alternatives, if ever rebuilt: the 2# DB9 outside the case, or the expansion
card once it exists.
**Power it at 3.3 V, never from P9 pin 1 (+5 V).** The DS3231 datasheet allows
VCC = **2.3-5.5 V** (and VBAT the same), so 3.3 V is well inside spec -- that
range is what makes 3.3 V legal, not an argument for 5 V. Two independent
reasons the 5 V rail is wrong here:
1. SDA/SCL are **open-drain with no internal pull-ups**, so the bus idles at
   whatever the external pull-ups tie to. Modules that carry their own (the
   common ZS-042 has 4k7 to its VCC) would put 5 V on Cyclone 3.3 V inputs,
   which the 100R series resistor does not save.
2. **VIH = 0.7 x VCC** (VIL = 0.3 x VCC). At VCC = 5 V that is 3.5 V minimum
   for a logic high -- above anything a 3.3 V Cyclone output can produce, so
   the DS3231 would not reliably see the FPGA's highs. At VCC = 3.3 V,
   VIH = 2.31 V, comfortable.

**MEASURED 2026-09-05 on the actual module: SDA->VCC = 4.64k, SCL->VCC = 4.58k**
= 4k7 nominal pull-ups present, tied to the module's own VCC (the SMD parts are
marked **472** = 47 x 10^2; the readings are -1.3% / -2.6% off 4k7, but would be
+8% / +6.5% off a 4k3, so marking and meter agree). So: **do not add
pull-ups**, and the bus idles at whatever the module's VCC is -- which is the
whole reason its VCC must be 3.3 V and not P9's +5 V. The FPGA side must be
**open-drain** -- drive low, release to 'Z' -- never push-pull.

The 100R series resistors on the P9/P10 lines do NOT break the bus (checked):
pull-down current is 3.3 V / 4.6k = 0.72 mA, so the drop across 100R is 72 mV.
The RTC sees a low of ~0.12 V against VIL = 0.3 x 3.3 = 0.99 V; the FPGA sees
the RTC's ACK low at ~0.17 V against a 0.8 V VIL. Rise time with 4.6k and a
generous 100 pF of pigtail + pin capacitance is ~0.4 us measured 30-70%,
against the 1 us standard-mode limit -- so **bit-bang at 100 kHz** (400 kHz
would be marginal on a long cable, and there is no reason to want it: seven BCD
registers at 100 kHz is ~0.8 ms, once per second).

**Coin cell:** many of these modules trickle-charge a *rechargeable* LIR cell
through a resistor + diode from VCC. At VCC = 3.3 V the cell sees ~2.7 V after
the diode, far under a LIR's ~3.6 V nominal, so it never recharges and the
clock quietly loses its backup over months. Fit a primary CR2032/CR2450 **and**
disable the charger (lift the series diode or its resistor) -- charging a
primary cell is the well-known leak/vent hazard.


## 3.3 V tap points (the TR is wrong about one of them)

Connector pins carrying `VCC33`, from the `NLVCC33` net. **These are verified;
the regulator's identity is NOT** -- `PIU1504`/`PIU1505` put **U15, a PW2224
buck**, on the net, while U9 (AMS1117-3.3) looks like it feeds the CH340C's own
rail. The PDF text layer drops tokens, so do not tap a regulator output on the
strength of this file -- use a connector pin below and meter it.

| where | pin | note |
|---|---|---|
| `P18` ASP header | **pin 4** | TR p.16 calls this "NC" — **it is VCC33.** Pins 2 and 10 are GND. |
| `P15` ESP socket | 4 (EN), 8 (3V3) | occupied by the ESP-01S |
| `P12` keyboard MCU | 10, 12 | occupied |
| `P11` SD socket | 4 | occupied |
| `P20` LCD/VGA | 1, 2 | occupied |

**P18 pin 4 is the only easily reachable one**, but P18 is also the (single)
Active Serial programming header, so a plug there blocks flashing — take the
wire off the pin's solder side, or off any `VCC33` decoupling-cap pad. A DS3231
draws 200 uA active / 110 uA standby, i.e. nothing against this rail.
