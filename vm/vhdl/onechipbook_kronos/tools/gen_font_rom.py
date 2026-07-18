#!/usr/bin/env python3
"""Generate src/font_rom.vhdl -- the text-console font ROM.

Default source is the PSF 8x14 fixed font. The OS's terminal driver hardcodes
an 80x50 terminal (sys/drvvm/TT2ANSI.m: lines:=50, columns:=80), and at 8x14
the 1024x768 video mode gives 128x54 -- covering 80x50 with margin, in large
crisp glyphs, while keeping 8-pixel cells so the console indexes columns with a
shift rather than a divider.

FONT=6x10 selects the X11 misc-fixed 6x10 face instead (85x48 in a 512x480
mode). That one ships only as PCF with no extraction tool installed, so this
also parses PCF directly: header -> table of contents -> PCF_BDF_ENCODINGS
(code -> glyph index) and PCF_BITMAPS (glyph bitmaps).

Glyph rows are emitted left-aligned in a byte (MSB = leftmost pixel), so the
console can shift them out of an 8-bit register regardless of the real width.
Set FONT=vga8x16 to fall back to the old PSF 8x16 face.
"""
import glob
import gzip
import os
import struct
import sys

FIRST, LAST = 0x20, 0xFF
OUT = os.path.join(os.path.dirname(__file__), "..", "src", "font_rom.vhdl")

PCF_BITMAPS = 1 << 3
PCF_BDF_ENCODINGS = 1 << 5


def _u32(b, o, be):
    return struct.unpack(">I" if be else "<I", b[o:o + 4])[0]


def _u16(b, o, be):
    return struct.unpack(">H" if be else "<H", b[o:o + 2])[0]


def read_pcf(path, width, height):
    d = gzip.open(path, "rb").read() if path.endswith(".gz") else open(path, "rb").read()
    if d[:4] != b"\x01fcp":
        sys.exit("not a PCF file: %s" % path)
    ntab = struct.unpack("<I", d[4:8])[0]
    tables = {}
    for i in range(ntab):
        t, fmt, size, off = struct.unpack("<4I", d[8 + i * 16:24 + i * 16])
        tables[t] = (fmt, size, off)

    # ---- encodings: character code -> glyph index
    fmt, size, off = tables[PCF_BDF_ENCODINGS]
    efmt = struct.unpack("<I", d[off:off + 4])[0]
    be = bool(efmt & 4)
    p = off + 4
    min2, max2, min1, max1, _def = [_u16(d, p + 2 * i, be) for i in range(5)]
    p += 10
    enc = {}
    for hi in range(min1, max1 + 1):
        for lo in range(min2, max2 + 1):
            gi = _u16(d, p, be)
            p += 2
            if gi != 0xFFFF:
                enc[(hi << 8) | lo if max1 else lo] = gi

    # ---- bitmaps
    fmt, size, off = tables[PCF_BITMAPS]
    bfmt = struct.unpack("<I", d[off:off + 4])[0]
    be = bool(bfmt & 4)
    msb_first = bool(bfmt & 8)
    glyphpad = 1 << (bfmt & 3)
    n = _u32(d, off + 4, be)
    offsets = [_u32(d, off + 8 + 4 * i, be) for i in range(n)]
    sizes = [_u32(d, off + 8 + 4 * n + 4 * i, be) for i in range(4)]
    data = off + 8 + 4 * n + 16
    row_bytes = glyphpad          # 6-pixel rows fit in one padded unit

    glyphs = {}
    for code, gi in enc.items():
        base = data + offsets[gi]
        rows = []
        for r in range(height):
            byte = d[base + r * row_bytes]
            if not msb_first:     # reverse bit order within the byte
                byte = int('{:08b}'.format(byte)[::-1], 2)
            rows.append(byte & (0xFF << (8 - width)) & 0xFF)
        glyphs[code] = rows
    return glyphs


def read_psf(path, height):
    d = gzip.open(path, "rb").read()
    if d[0] != 0x36 or d[1] != 0x04:
        sys.exit("not a PSF1 font")
    cs = d[3]
    return {c: list(d[4 + c * cs:4 + c * cs + height]) for c in range(256)}


def main():
    which = os.environ.get("FONT", "8x14")
    if which == "vga8x16":
        width, height = 8, 16
        src = "/usr/share/consolefonts/Lat15-VGA16.psf.gz"
        glyphs = read_psf(src, height)
    elif which == "8x14":
        # 1024x768 / 14 = 54 rows, /8 = 128 cols -- covers the OS's 80x50 with
        # room to spare, keeps 8-pixel cells (shift, not divide) and a
        # power-of-two text-RAM stride.
        width, height = 8, 14
        src = "/usr/share/consolefonts/Lat15-Fixed14.psf.gz"
        glyphs = read_psf(src, height)
    else:
        width, height = 6, 10
        cands = sorted(glob.glob("/usr/share/fonts/X11/misc/6x10-ISO8859-1.pcf.gz"))
        if not cands:
            sys.exit("6x10 PCF not found (install xfonts-base)")
        src = cands[0]
        glyphs = read_pcf(src, width, height)

    # Pad each glyph to the next power of two so the console can form the ROM
    # address by CONCATENATION instead of multiplying by the glyph height.
    # (char-32)*14 + row put a multiplier between two RAMs and broke timing at
    # the 64.43 MHz pixel clock by ~0.9 ns; a 16-row stride costs nothing here
    # because the ROM rounds up to 2048 bytes either way.
    stride = 1
    while stride < height:
        stride *= 2
    # Pseudographics. The OS's terminal driver draws frames with a CUSTOM
    # high-range set (sys/drvvm/TT2ANSI.m): HBAR/VBAR plus a 3x3 BARS array of
    # corners and tees. It is NOT CP437 -- only 0xBF and 0xB4 happen to land in
    # the same slots -- so no stock font has these, and they are drawn here.
    # Without them the file manager's panels rendered as blank space.
    V     = 0x10            # vertical stroke, column 3
    LEFT  = 0xF0            # columns 0..3
    RIGHT = 0x1F            # columns 3..7
    FULL  = 0xFF
    mid   = height // 2 - 1
    def frame(up, down, left, right):
        g = []
        for r in range(height):
            v = 0
            if (r < mid and up) or (r > mid and down):
                v |= V
            if r == mid:
                v |= V
                if left:  v |= LEFT
                if right: v |= RIGHT
            g.append(v)
        return g
    box = {
        0xA4: [FULL if r == mid else 0 for r in range(height)],   # HBAR
        0xB3: [V] * height,                                       # VBAR
        0x8A: frame(0, 1, 0, 1),   # top-left
        0xA2: frame(0, 1, 1, 1),   # top tee
        0xBF: frame(0, 1, 1, 0),   # top-right
        0xA3: frame(1, 1, 0, 1),   # left tee
        0xA5: frame(1, 1, 1, 1),   # cross
        0xB4: frame(1, 1, 1, 0),   # right tee
        0xA0: frame(1, 0, 0, 1),   # bottom-left
        0xA1: frame(1, 0, 1, 1),   # bottom tee
        0x89: frame(1, 0, 1, 0),   # bottom-right
    }

    rows = []
    for code in range(FIRST, LAST + 1):
        if code in box:
            g = box[code]
        else:
            g = glyphs.get(code) or [0] * height
        rows.extend((g[:height] + [0] * stride)[:stride])
    depth = 1
    while depth < len(rows):
        depth *= 2
    padded = rows + [0] * (depth - len(rows))

    lines = []
    for i in range(0, len(padded), 16):
        lines.append("        " + ", ".join('x"%02X"' % b for b in padded[i:i + 16]))

    abits = (depth - 1).bit_length()
    with open(OUT, "w") as f:
        f.write("""library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;

-- %dx%d text font ROM -- GENERATED by tools/gen_font_rom.py, do not hand-edit.
-- Source: %s
--
-- Holds printable ASCII 0x%02X..0x%02X; a character outside that range must be
-- folded to a space by the caller. Address = (char - 32) * %d + row.
-- Each byte is one glyph row, LEFT-ALIGNED with MSB = leftmost pixel, so the
-- console shifts it out of an 8-bit register whatever the real glyph width is.
entity font_rom is
    port (
        clk  : in  std_logic;
        addr : in  std_logic_vector(%d downto 0);   -- (char-32)*%d + row
        data : out std_logic_vector(7 downto 0));   -- registered, 1 cycle late
end font_rom;

architecture rom of font_rom is
    type rom_t is array(0 to %d) of std_logic_vector(7 downto 0);
    constant FONT : rom_t := (
%s);
begin
    process (clk)
    begin
        if rising_edge(clk) then
            data <= FONT(conv_integer(addr));
        end if;
    end process;
end architecture rom;
""" % (width, height, src, FIRST, LAST, stride, abits - 1, stride,
       depth - 1, ",\n".join(lines)))
    print("wrote %s: %dx%d, %d glyphs, %d ROM bytes, addr %d bits"
          % (OUT, width, height, LAST - FIRST + 1, depth, abits))

    # visual check -- a wrong bit order or pad shows up instantly here
    for ch in "AKg":
        print("--- '%s' ---" % ch)
        for r in glyphs.get(ord(ch), [0] * height)[:height]:
            print("   " + "".join("#" if r & (0x80 >> b) else "." for b in range(width)))
    for code, nm in ((0xA5, "cross"), (0x8A, "top-left")):
        print("--- 0x%02X %s ---" % (code, nm))
        for r in box[code]:
            print("   " + "".join("#" if r & (0x80 >> b) else "." for b in range(width)))


if __name__ == "__main__":
    main()
