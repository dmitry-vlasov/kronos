#!/usr/bin/env python3
"""The Kronos OneChipBook internal-slot carrier for the Tang Nano 20K -- the data model.

One file holds every number: the board outline (OneChipBook Technical Reference
Rev1.01 p.12), the slot header, the module, every part with its position, and
every net.  gen_sch.py and gen_pcb.py both read it, so the schematic and the
board cannot disagree.

Board frame: mm, origin = the board's top-left corner seen from the component
side, x to the right, y DOWN (KiCad's convention).  The slot header runs along
the top edge (y = 0); the notch for the laptop's I/O window is in the bottom
edge; the two tabs with the lower mounting holes hang below it.
"""
import uuid

# ---------------------------------------------------------------- outline
BOARD_W, BOARD_H = 120.40, 74.00      # overall, tabs included
BODY_H = 66.00                        # the body; the 8.00 mm tabs are below it
NOTCH_X0, NOTCH_X1 = 27.80, 107.00    # the notch = the I/O window (79.20 wide)
RTAB_X1 = 115.00                      # right tab: 107.00 .. 115.00 (8.00 wide)
OUTLINE = [(0, 0), (BOARD_W, 0), (BOARD_W, BODY_H), (RTAB_X1, BODY_H),
           (RTAB_X1, BOARD_H), (NOTCH_X1, BOARD_H), (NOTCH_X1, BODY_H),
           (NOTCH_X0, BODY_H), (NOTCH_X0, BOARD_H), (0, BOARD_H)]
HOLES = [(4.70, 11.50), (111.00, 11.50), (4.70, 70.00), (111.00, 70.00)]  # 2.7 mm, M2.5

# ---------------------------------------------------------------- J1: the slot header
# 2 x 25 right-angle male header on the top edge.  Column c (1..25) at
# x = 8.07 + 2.54 (c - 1) (TR: column 1 is 8.07 mm from the left edge).  The row of
# holes nearer the edge carries the EVEN contacts, the inner row the ODD ones,
# contact 1 is in the inner row (measured on the proven perfboard carrier).
# The inner row sits 4.46 mm from the edge (TR: the pin tails reach 4.78 mm in).
J1_X0, J1_Y_ODD, J1_Y_EVEN = 8.07, 4.46, 1.92

def j1_pad_xy(contact):
    c = (contact + 1) // 2
    return (J1_X0 + 2.54 * (c - 1), J1_Y_ODD if contact % 2 else J1_Y_EVEN)

# ---------------------------------------------------------------- U1: the Tang Nano 20K
# 54.04 x 22.55 mm, 2 x 20 holes, 2.54 mm pitch, rows 20.32 mm apart (Sipeed
# drawing v3921), the first hole 2.891 mm from each short edge (symmetric).
# Mounted with its USB-C end on the notch edge (y = 66) so the plug comes in
# through the I/O window; the module is turned 180 deg from Sipeed's pin diagram.
# Pad names = the module's printed pin numbers.  Row R is the diagram's LEFT
# column, row L the diagram's RIGHT column; j = 1 is the USB-C end.
U1_LEN, U1_WID, U1_ROWSEP, U1_END = 54.04, 22.55, 20.32, 2.891
U1_X, U1_Y = 42.0425, 38.4325          # centre; pads on the router grid; USB-C end 0.55 mm inside the notch edge
U1_ROW_R = ['73', '74', '75', '85', '77', '15', '16', '27', '28', '25',
            '26', '29', '30', '31', '17', '20', '19', '18', '3V3_A', 'GND_A']
U1_ROW_L = ['5V', 'GND_B', '76', '80', '42', '41', '56', '54', '51', '48',
            '55', '49', '86', '79', 'GND_C', '3V3_B', '72', '71', '53', '52']
U1_FUNC = {'73': 'IOT40A', '74': 'IOT34B/HSPI', '75': 'IOT34A/HSPI', '85': 'IOT4B/SDIO_D1',
           '77': 'IOT30A/LCD_CLK', '15': 'LED0', '16': 'LED1', '27': 'IOB8A/LCD_B7',
           '28': 'IOB8B/LCD_B6', '25': 'IOB6A/LCD_HS', '26': 'IOB6B/LCD_VS',
           '29': 'IOB14A/LCD_B5', '30': 'IOB14B/LCD_B4', '31': 'IOB29A/LCD_B3',
           '17': 'LED2', '20': 'LED5', '19': 'LED4', '18': 'LED3', '3V3_A': '3V3', 'GND_A': 'GND',
           '5V': '5V', 'GND_B': 'GND', '76': 'IOT30B/HSPI', '80': 'IOT27A/SDIO_D2',
           '42': 'IOB42B/LCD_R3', '41': 'IOB43A/LCD_R4', '56': 'IOR36A/I2S_BCLK',
           '54': 'IOR38A/I2S_DIN', '51': 'IOR45A/PA_EN', '48': 'IOR49B/LCD_DE',
           '55': 'IOR36B/I2S_LRCK', '49': 'IOR49A/LCD_BL', '86': 'IOT4A/HSPI_CSN',
           '79': 'IOT27B/WS2812', 'GND_C': 'GND', '3V3_B': '3V3', '72': 'IOT40B',
           '71': 'IOT44A', '53': 'IOR38B/EDID_CLK', '52': 'IOR39A/EDID_DAT'}

def u1_pad_local(name):
    """Footprint-local position (mm, y down) of a module pad."""
    if name in U1_ROW_R:
        j, x = U1_ROW_R.index(name) + 1, +U1_ROWSEP / 2
    else:
        j, x = U1_ROW_L.index(name) + 1, -U1_ROWSEP / 2
    y = U1_LEN / 2 - U1_END - 2.54 * (j - 1)       # j = 1 nearest the USB-C end (+y)
    return (round(x, 4), round(y, 4))

# ---------------------------------------------------------------- the signals
# slot contact -> net on the slot side (BUS.md 5b for the bus, GPU.md 10 for video)
SLOT = {1: 'REQ1_n', 2: 'GNT1_n', 7: 'CON_TX', 8: 'PCLK', 9: 'VD0', 10: 'VD1', 11: 'VD2',
        12: 'VD3', 13: 'VD4', 14: 'VD5', 15: 'RST_n', 16: 'VD6', 17: 'VD7', 18: 'HS', 19: 'VS',
        26: 'BD0', 27: 'BD1', 28: 'BD2', 29: 'BD3', 30: 'BD4', 31: 'BD5', 32: 'BD6', 33: 'BD7',
        37: 'VLD_n', 38: 'RDY_n', 40: 'FRAME_n', 41: 'GND', 42: 'BCLK', 43: 'GND',
        45: '+5V_SLOT', 47: '+5V_SLOT', 49: 'AUDIO_SLOT'}
SPARE_SLOT = [3, 4, 5, 6, 20, 21, 22, 23, 24, 25, 34, 35, 36, 39, 44, 46]   # -> J2 pins 1..16
NC_SLOT = [48, 50]                                                           # +12 V / -12 V: cut these header pins

# module pad -> net on the module side (CON_TX 25 / VD6 26 as wired on the perfboard 2026-11-22)
U1_NET = {'73': 'BD0_K', '72': 'BD1_K', '71': 'BD2_K', '27': 'BD3_K', '28': 'BD4_K',
          '29': 'BD5_K', '30': 'BD6_K', '31': 'BD7_K', '74': 'RDY_n_K', '48': 'VLD_n_K',
          '76': 'FRAME_n_K', '41': 'REQ1_n_K', '77': 'BCLK', '42': 'GNT1_n', '86': 'RST_n',
          '49': 'PCLK_K', '54': 'HS_K', '55': 'VS_K', '15': 'VD0_K', '16': 'VD1_K',
          '17': 'VD2_K', '18': 'VD3_K', '19': 'VD4_K', '20': 'VD5_K', '26': 'VD6_K',
          '79': 'VD7_K', '25': 'CON_TX', '56': 'AUD_K', '51': 'PA_EN',
          '5V': '+5V_K', 'GND_A': 'GND', 'GND_B': 'GND', 'GND_C': 'GND',
          '3V3_A': '+3V3', '3V3_B': '+3V3',
          '75': 'K75', '80': 'K80', '85': 'K85', '53': 'K53', '52': 'K52'}
SPARE_U1 = ['75', '80', '85', '53', '52']                                    # -> J3 pins 1..5, pin 6 = GND

# series resistors: (ref, value, slot-side net, module-side net, module pad)
SERIES = [('R1', '47', 'BD0', 'BD0_K', '73'), ('R2', '47', 'BD1', 'BD1_K', '72'),
          ('R3', '47', 'BD2', 'BD2_K', '71'), ('R4', '47', 'BD3', 'BD3_K', '27'),
          ('R5', '47', 'BD4', 'BD4_K', '28'), ('R6', '47', 'BD5', 'BD5_K', '29'),
          ('R7', '47', 'BD6', 'BD6_K', '30'), ('R8', '47', 'BD7', 'BD7_K', '31'),
          ('R9', '47', 'RDY_n', 'RDY_n_K', '74'), ('R10', '47', 'VLD_n', 'VLD_n_K', '48'),
          ('R11', '47', 'FRAME_n', 'FRAME_n_K', '76'), ('R12', '47', 'REQ1_n', 'REQ1_n_K', '41'),
          ('R13', '33', 'PCLK', 'PCLK_K', '49'), ('R14', '33', 'HS', 'HS_K', '54'),
          ('R15', '33', 'VS', 'VS_K', '55'), ('R16', '33', 'VD0', 'VD0_K', '15'),
          ('R17', '33', 'VD1', 'VD1_K', '16'), ('R18', '33', 'VD2', 'VD2_K', '17'),
          ('R19', '33', 'VD3', 'VD3_K', '18'), ('R20', '33', 'VD4', 'VD4_K', '19'),
          ('R21', '33', 'VD5', 'VD5_K', '20'), ('R22', '33', 'VD6', 'VD6_K', '26'),
          ('R23', '33', 'VD7', 'VD7_K', '79')]
PULLUPS = [('R24', '10k', 'FRAME_n'), ('R25', '10k', 'VLD_n'), ('R26', '10k', 'RDY_n'),
           ('R27', '10k', 'REQ1_n')]                                          # to +3V3
# audio: pad 56 -> 1k -> AUD1 -> 10n -> GND -> 1k -> AUD2 -> 10n -> GND -> 1u -> AUD3 -> 10k -> slot 49; 2k2 to GND
AUDIO_R = [('R29', '1k', 'AUD_K', 'AUD1'), ('R30', '1k', 'AUD1', 'AUD2'),
           ('R31', '10k', 'AUD3', 'AUDIO_SLOT'), ('R32', '2k2', 'AUDIO_SLOT', 'GND')]
AUDIO_C = [('C4', '10n', 'AUD1', 'GND', '0805'), ('C5', '10n', 'AUD2', 'GND', '0805'),
           ('C6', '1u', 'AUD2', 'AUD3', '1206')]

# ---------------------------------------------------------------- footprints and symbols
FP = {'R0805': ('Resistor_SMD', 'R_0805_2012Metric_Pad1.20x1.40mm_HandSolder'),
      'C0805': ('Capacitor_SMD', 'C_0805_2012Metric_Pad1.18x1.45mm_HandSolder'),
      'C1206': ('Capacitor_SMD', 'C_1206_3216Metric_Pad1.33x1.80mm_HandSolder'),
      'CP':    ('Capacitor_THT', 'CP_Radial_D6.3mm_P2.50mm'),
      'PTC':   ('Capacitor_THT', 'C_Disc_D7.5mm_W5.0mm_P5.00mm'),
      'DO201': ('Diode_THT', 'D_DO-201AD_P15.24mm_Horizontal'),
      'H2x10': ('Connector_PinHeader_2.54mm', 'PinHeader_2x10_P2.54mm_Vertical'),
      'H1x6':  ('Connector_PinHeader_2.54mm', 'PinHeader_1x06_P2.54mm_Vertical'),
      'TP':    ('TestPoint', 'TestPoint_THTPad_D1.5mm_Drill0.7mm'),
      'HOLE':  ('MountingHole', 'MountingHole_2.7mm_M2.5'),
      'SLOT':  ('carrier20k', 'OCB_Slot_2x25_RA'),
      'TN20K': ('carrier20k', 'TangNano20K')}
SYM = {'R': 'Device:R', 'C': 'Device:C', 'CP': 'Device:C_Polarized', 'D': 'Device:D_Schottky',
       'F': 'Device:Polyfuse', 'TP': 'Connector:TestPoint', 'HOLE': 'Mechanical:MountingHole',
       'J2x25': 'Connector_Generic:Conn_02x25_Odd_Even', 'J2x10': 'Connector_Generic:Conn_02x10_Odd_Even',
       'J1x6': 'Connector_Generic:Conn_01x06', 'PWR': 'power:PWR_FLAG', 'TN20K': 'carrier20k:TangNano20K'}

# ---------------------------------------------------------------- placement (board frame)
# Series resistors stand in two columns beside the module, each level with the
# module pad it serves (pad 1 = module side, pad 2 = slot side).
def _col(refs, x, y0, pitch, pad1_toward_module):
    out = {}
    for k, r in enumerate(refs):
        out[r] = (x, round(y0 + pitch * k, 3), 0 if pad1_toward_module else 180)
    return out

def _u1_pad_board_y(pad):
    return U1_Y + u1_pad_local(pad)[1]

# every series resistor sits level with the module pad it serves (2.54 mm raster):
# the module-side connection is then a straight 3 mm stub and costs no corridor
PLACE = {}
for ref, val, a, b, pad in SERIES + [('R28', '10k', 'PA_EN', 'PA_EN', '51'), ('R29', '1k', 'AUD_K', 'AUD1', '56')]:
    y = round(_u1_pad_board_y(pad), 4)
    if pad in U1_ROW_R: PLACE[ref] = (57.5, y, 0)       # right of the module, pad 1 (left) -> module
    else:               PLACE[ref] = (26.0, y, 180)     # left of the module, pad 1 (right) -> module
# pull-ups beside the series resistor of their own line (FRAME 76 / VLD 48 / REQ1 41 are left-row pads, RDY 74 right-row)
PLACE.update({'R24': (21.0, round(_u1_pad_board_y('76'), 4), 180), 'R25': (21.0, round(_u1_pad_board_y('48'), 4), 180),
              'R27': (21.0, round(_u1_pad_board_y('41'), 4), 180), 'R26': (62.0, round(_u1_pad_board_y('74'), 4), 0)})
PLACE.update({'F1': (7.0, 37.0, 0), 'D1': (6.0, 44.5, 0), 'C1': (14.0, 56.0, 0),
              'C2': (24.0, 60.0, 0), 'C3': (24.0, 62.4, 0),
              'R30': (14.5, 65.5, 0), 'R31': (19.0, 65.5, 0), 'R32': (23.5, 65.5, 0),
              'C4': (10.0, 68.0, 0), 'C5': (14.5, 68.0, 0), 'C6': (19.5, 68.0, 0),
              'J2': (100.0, 20.0, 0), 'J3': (100.0, 50.0, 0), 'TP1': (88.0, 60.0, 0), 'TP2': (70.0, 62.0, 0),
              'J1': (J1_X0, J1_Y_ODD, 0), 'U1': (U1_X, U1_Y, 0)})
for k, h in enumerate(HOLES):
    PLACE['H%d' % (k + 1)] = (h[0], h[1], 0)

# ---------------------------------------------------------------- the parts
# (ref, value, footprint key, symbol key, {pad: net})
def parts():
    P = []
    j1 = {str(c): n for c, n in SLOT.items()}
    for k, c in enumerate(SPARE_SLOT):
        j1[str(c)] = 'SLOT%d' % c
    P.append(('J1', 'OCB internal slot', 'SLOT', 'J2x25', j1))
    P.append(('U1', 'Tang Nano 20K', 'TN20K', 'TN20K', dict(U1_NET)))
    for ref, val, a, b, pad in SERIES:
        P.append((ref, val, 'R0805', 'R', {'1': b, '2': a}))
    for ref, val, net in PULLUPS:
        P.append((ref, val, 'R0805', 'R', {'1': net, '2': '+3V3'}))
    P.append(('R28', '10k', 'R0805', 'R', {'1': 'PA_EN', '2': 'GND'}))
    for ref, val, a, b in AUDIO_R:
        P.append((ref, val, 'R0805', 'R', {'1': a, '2': b}))
    for ref, val, a, b, size in AUDIO_C:
        P.append((ref, val, 'C' + size, 'C', {'1': a, '2': b}))
    P.append(('F1', 'PTC 0.5A', 'PTC', 'F', {'1': '+5V_SLOT', '2': '+5V_F'}))
    P.append(('D1', '1N5822', 'DO201', 'D', {'1': '+5V_K', '2': '+5V_F'}))   # D_Schottky: pin 1 = K, pin 2 = A
    P.append(('C1', '100u', 'CP', 'CP', {'1': '+5V_K', '2': 'GND'}))        # CP_Radial: pad 1 = +
    P.append(('C2', '10u', 'C1206', 'C', {'1': '+5V_K', '2': 'GND'}))
    P.append(('C3', '100n', 'C0805', 'C', {'1': '+5V_K', '2': 'GND'}))
    j2 = {str(k + 1): 'SLOT%d' % c for k, c in enumerate(SPARE_SLOT)}
    j2.update({'17': 'GND', '18': 'GND'})
    P.append(('J2', 'slot spares', 'H2x10', 'J2x10', j2))
    j3 = {str(k + 1): 'K' + p for k, p in enumerate(SPARE_U1)}
    j3['6'] = 'GND'
    P.append(('J3', '20K spares', 'H1x6', 'J1x6', j3))
    P.append(('TP1', 'GND', 'TP', 'TP', {'1': 'GND'}))
    P.append(('TP2', 'GND', 'TP', 'TP', {'1': 'GND'}))
    for k in range(4):
        P.append(('H%d' % (k + 1), 'M2.5', 'HOLE', 'HOLE', {}))
    return P

PARTS = parts()
NC_PADS = {'J1': [str(c) for c in NC_SLOT], 'J2': ['19', '20']}   # no-connects
PWR_FLAGS = ['+5V_SLOT', '+5V_K', 'GND']

def nets():
    N = {}
    for ref, val, fpk, symk, pads in PARTS:
        for pad, net in pads.items():
            N.setdefault(net, []).append((ref, pad))
    return N
NETS = nets()

# a stable uuid per part, shared by the schematic symbol and the footprint path
NS = uuid.UUID('8d2c7b1e-5c2a-4c3f-9f1e-2a6b7c8d9e01')
def part_uuid(ref):
    return str(uuid.uuid5(NS, 'carrier20k/' + ref))
ROOT_UUID = str(uuid.uuid5(NS, 'carrier20k/root'))

# track widths: everything 0.3 mm except the power nets
POWER_NETS = ['+5V_SLOT', '+5V_F', '+5V_K']
TRACK_W, POWER_W = 0.30, 0.80
CLEARANCE, VIA_D, VIA_DRILL, EDGE_CLR = 0.20, 0.80, 0.40, 0.30

if __name__ == '__main__':
    print('parts', len(PARTS), 'nets', len(NETS))
    for n in sorted(NETS):
        print('%-12s %s' % (n, ' '.join('%s.%s' % p for p in NETS[n])))
