MODULE gputest; (* $N+ *)
(* The 20K's GPU, step 2d: pokes the scanout registers (I/O words 100h..,
   doc/GPU.md 6), draws into the framebuffers above RAM_TOP and times the
   drawing with the GPU's own frame counter (16.7 ms a frame).

     gputest regs          print the registers
     gputest doom [k=0]    draw test picture k (0 or 1) into DOOM buffer 0 (320x200
                           at 1B8000h, 80 words a row) and show it scaled 16/5 x 96/25
     gputest full          draw the 1024x768 test picture at 1C0000h and show it
     gputest flip [n=100]  picture 0 in buffer 0, picture 1 in buffer 1, then n flips
                           through FB_NEXT, one per frame; reports frames per flip
     gputest fill [n=10]   n plain word fills of the full frame: words per second
     gputest text          back to the console (mode 0)
     gputest blt           the blitter (GPU.md 6, registers 110h-117h): the test picture
                           copied, copied shifted by a pixel, copied with white transparent
                           -- each checked by reading the pixels back, each timed
     gputest bfill [n=10]  n blitter fills of the full frame: words per second
     gputest bscroll [n=30]  twelve colour bands, then n scrolls up by 14 rows (1024x754)
     gputest check         compare DOOM buffer 0 with test picture 0 and buffer 1 with
                           picture 1, word by word (what the host's gpush stream leaves
                           there: the end-to-end check of the host's send path)
     gputest glyph         the text drawer (TXT_CHAR, 118h): a title, the character set,
                           transparent text over colour bands, 'A' checked pixel by pixel
                           against the font ROM (aligned and shifted), a screen of text timed

     gputest igd [row=151] [col=16]  the IGD480 mode (GPU.md 13): four 512x512 bit planes
                           drawn at 1B0000h (index = x DIV 32 + y DIV 32, a frame of index 15
                           round the 480x360 window), PLANE_BASE/IGD_SHIFT set, VMODE 2;
                           row/col pan the window (wrapping); the host's palette entries
                           0..15 colour it (RGB332 by default: dark shades)
   The top band of the DOOM picture is the BYTE-ORDER check (GPU.md decision 5):
   every word holds the pixels red, green, blue, white in bytes 0..3, so the
   screen must show stripes in that order left to right; reversed = byte 0 high. *)
IMPORT  sys: SYSTEM;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST VMODE = 100h; FBBASE = 101h; FBNEXT = 102h; STRIDE = 103h; SRCW = 104h;
      SRCH = 105h; STATUS = 106h; IRQ = 107h; WIN = 108h;
      BLTDST = 110h; BLTSRC = 111h; BLTW = 112h; BLTH = 113h; BLTDS = 114h; BLTSS = 115h;
      BLTCOL = 116h; BLTOP = 117h; TXTCHAR = 118h;
      PLBASE = 109h; IGDSHIFT = 10Ah; IGDPAUSE = 10Bh; PLANES = 1F8000h;
      IGDM = 1F0000h;                                      (* the driver's registers: memory words
                                                              SHIFT +0, LOCK +0Fh, PALET +10h.., pause +20h, PALSTAT +21h *)
      bFILL = 0; bCOPY = 1; bTRANS = 2;
      DOOM0 = 1B8000h; DOOM1 = 1BC000h; FULL = 1C0000h;
      RED = 0E0h; YELLOW = 0FCh; GREEN = 1Ch; CYAN = 1Fh; BLUE = 03h;
      MAGENTA = 0E3h; WHITE = 0FFh; GREY = 49h; BLACK = 0;

TYPE  WORDS = ARRAY [0..3FFFFh] OF INTEGER;             (* 256K words: a full frame is 196,608 *)
VAR   fb: POINTER TO WORDS;
      bars: ARRAY [0..7] OF INTEGER;
      glyphA: ARRAY [0..13] OF INTEGER;                   (* the font ROM's 'A', MSB = leftmost *)

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

PROCEDURE pack(p0,p1,p2,p3: INTEGER): INTEGER;            (* four pixels, byte 0 low *)
BEGIN
  RETURN INTEGER(BITSET(p0) + (BITSET(p1)<<8) + (BITSET(p2)<<16) + (BITSET(p3)<<24))
END pack;

PROCEDURE frames(): INTEGER;
BEGIN RETURN INTEGER((BITSET(inp(STATUS))>>16) * {0..15}) END frames;

PROCEDURE flipping(): BOOLEAN;
BEGIN RETURN 1 IN BITSET(inp(STATUS)) END flipping;

PROCEDURE regs;
  VAR s: INTEGER;
BEGIN
  s := inp(STATUS);
  std.print('VMODE %d  FB_BASE %$6h  FB_NEXT %$6h  STRIDE %d  SRC %dx%d  WIN %d  IRQ %d\n',
            inp(VMODE), inp(FBBASE), inp(FBNEXT), inp(STRIDE), inp(SRCW), inp(SRCH), inp(WIN), inp(IRQ));
  std.print('STATUS %$8h: frames %d, vblank %d, flip pending %d, underrun %d\n',
            s, frames(), INTEGER(BITSET(s) * {0}), INTEGER((BITSET(s)>>1) * {0}), INTEGER((BITSET(s)>>2) * {0}))
END regs;

(* pixel (x, y) of DOOM picture k: top band = the byte-order stripes, then eight
   colour bars, a white border and both diagonals; k = 1 reverses the bars *)
PROCEDURE dpix(k,x,y: INTEGER): INTEGER;
  VAR c: INTEGER;
BEGIN
  IF y < 16 THEN
    CASE x MOD 4 OF 0: RETURN RED | 1: RETURN GREEN | 2: RETURN BLUE ELSE RETURN WHITE END
  END;
  IF (x < 2) OR (x >= 318) OR (y >= 198) THEN RETURN WHITE END;
  IF (x * 200 DIV 320 = y) OR ((319 - x) * 200 DIV 320 = y) THEN RETURN WHITE END;
  c := x DIV 40;
  IF k = 1 THEN c := 7 - c END;
  RETURN bars[c]
END dpix;

PROCEDURE doom(base,k: INTEGER);
  VAR x4, y: INTEGER;
BEGIN
  fb := sys.ADDRESS(base);
  FOR y := 0 TO 199 DO
    FOR x4 := 0 TO 79 DO
      fb^[y*80 + x4] := pack(dpix(k,4*x4,y), dpix(k,4*x4+1,y), dpix(k,4*x4+2,y), dpix(k,4*x4+3,y))
    END
  END
END doom;

PROCEDURE showdoom(base: INTEGER);
BEGIN
  out(FBBASE, base); out(STRIDE, 80); out(SRCW, 320); out(SRCH, 200); out(VMODE, 1)
END showdoom;

(* the full picture: a diagonal gradient through every palette entry, a white
   grid every 64 pixels, a white border *)
PROCEDURE fpix(x,y: INTEGER): INTEGER;
BEGIN
  IF (x < 2) OR (x >= 1022) OR (y < 2) OR (y >= 766) THEN RETURN WHITE END;
  IF (x MOD 64 = 0) OR (y MOD 64 = 0) THEN RETURN WHITE END;
  RETURN (x DIV 4 + y DIV 3) MOD 256
END fpix;

PROCEDURE full;
  VAR x4, y, f0: INTEGER;
BEGIN
  fb := sys.ADDRESS(FULL);
  f0 := frames();
  FOR y := 0 TO 767 DO
    FOR x4 := 0 TO 255 DO
      fb^[y*256 + x4] := pack(fpix(4*x4,y), fpix(4*x4+1,y), fpix(4*x4+2,y), fpix(4*x4+3,y))
    END
  END;
  std.print('full picture drawn in %d frames\n', (frames() - f0) MOD 10000h);
  out(FBBASE, FULL); out(STRIDE, 256); out(SRCW, 1024); out(SRCH, 768); out(VMODE, 1)
END full;

PROCEDURE fill(n: INTEGER);
  VAR i, r, f0, f: INTEGER;
BEGIN
  fb := sys.ADDRESS(FULL);
  f0 := frames();
  FOR r := 1 TO n DO
    FOR i := 0 TO 196607 DO fb^[i] := r * 01010101h END
  END;
  f := (frames() - f0) MOD 10000h;
  IF f = 0 THEN f := 1 END;
  std.print('%d fills of 196608 words in %d frames: %d words/s\n', n, f, n * 196608 * 60 DIV f);
  out(FBBASE, FULL); out(STRIDE, 256); out(SRCW, 1024); out(SRCH, 768); out(VMODE, 1)
END fill;

PROCEDURE flip(n: INTEGER);
  VAR i, f0, guard: INTEGER;
BEGIN
  doom(DOOM0, 0); doom(DOOM1, 1); showdoom(DOOM0);
  f0 := frames();
  FOR i := 1 TO n DO
    IF ODD(i) THEN out(FBNEXT, DOOM1) ELSE out(FBNEXT, DOOM0) END;
    guard := 0;
    WHILE flipping() AND (guard < 100000) DO INC(guard) END
  END;
  std.print('%d flips in %d frames\n', n, (frames() - f0) MOD 10000h)
END flip;

VAR bltus: INTEGER;                                      (* the last blitter operation's time, us *)

(* one blitter operation: PIXEL addresses and strides (4 x the word address + the
   byte); waits for it; FALSE if the engine rejected it. bltus from its clock count. *)
PROCEDURE blit(op,dst,src,w,h,ds,ss,col: INTEGER): BOOLEAN;
  VAR s, guard: INTEGER;
BEGIN
  out(BLTDST, dst); out(BLTSRC, src); out(BLTW, w); out(BLTH, h);
  out(BLTDS, ds); out(BLTSS, ss); out(BLTCOL, col);
  out(BLTOP, INTEGER(BITSET(op) + {31}));
  guard := 0;
  REPEAT s := inp(BLTOP); INC(guard) UNTIL NOT (31 IN BITSET(s)) OR (guard > 1000000);
  bltus := INTEGER((BITSET(s)>>16) * {0..13}) * 33;        (* 1024 clocks = 33 us *)
  IF 31 IN BITSET(s) THEN std.print('blit: still busy after %d polls\n', guard); RETURN FALSE END;
  RETURN NOT (30 IN BITSET(s))
END blit;

PROCEDURE byte(w,b: INTEGER): INTEGER;
BEGIN RETURN INTEGER((BITSET(w) >> (8*b)) * {0..7}) END byte;

PROCEDURE getpix(base,x,y: INTEGER): INTEGER;           (* pixel (x, y) of the DOOM buffer at base *)
  VAR p: POINTER TO WORDS;
BEGIN
  p := sys.ADDRESS(base);
  RETURN byte(p^[y*80 + x DIV 4], x MOD 4)
END getpix;

PROCEDURE blt;
  VAR x, y, bad, i: INTEGER; p0, p1: POINTER TO WORDS;
BEGIN
  doom(DOOM0, 0); p0 := sys.ADDRESS(DOOM0); p1 := sys.ADDRESS(DOOM1);
  (* 1. the whole frame copied by the blitter *)
  IF NOT blit(bCOPY, 4*DOOM1, 4*DOOM0, 320, 200, 320, 320, 0) THEN std.print('blt: copy rejected\n'); RETURN END;
  bad := 0;
  FOR i := 0 TO 15999 DO IF p1^[i] # p0^[i] THEN INC(bad) END END;
  std.print('blt: copy 320x200 in about %d us, %d of 16000 words wrong\n', bltus, bad);
  (* 2. shifted right by one pixel onto grey *)
  IF NOT blit(bFILL, 4*DOOM1, 0, 320, 200, 320, 0, GREY) THEN std.print('blt: fill rejected\n'); RETURN END;
  IF NOT blit(bCOPY, 4*DOOM1 + 1, 4*DOOM0, 319, 200, 320, 320, 0) THEN std.print('blt: shifted copy rejected\n'); RETURN END;
  bad := 0;
  FOR y := 0 TO 199 BY 7 DO
    IF getpix(DOOM1, 0, y) # GREY THEN INC(bad) END;
    FOR x := 0 TO 318 DO IF getpix(DOOM1, x+1, y) # getpix(DOOM0, x, y) THEN INC(bad) END END
  END;
  std.print('blt: copy shifted +1 pixel in about %d us, %d bytes wrong (29 rows checked)\n', bltus, bad);
  (* 3. white transparent onto grey *)
  IF NOT blit(bFILL, 4*DOOM1, 0, 320, 200, 320, 0, GREY) THEN RETURN END;
  IF NOT blit(bTRANS, 4*DOOM1, 4*DOOM0, 320, 200, 320, 320, WHITE) THEN std.print('blt: transparent copy rejected\n'); RETURN END;
  bad := 0;
  FOR y := 0 TO 199 BY 7 DO
    FOR x := 0 TO 319 DO
      IF getpix(DOOM0, x, y) = WHITE THEN
        IF getpix(DOOM1, x, y) # GREY THEN INC(bad) END
      ELSIF getpix(DOOM1, x, y) # getpix(DOOM0, x, y) THEN INC(bad) END
    END
  END;
  std.print('blt: transparent copy (white -> grey) in about %d us, %d bytes wrong (29 rows checked)\n', bltus, bad);
  showdoom(DOOM1);
  std.print('blt: the panel shows the test picture with GREY where it was white\n')
END blt;

PROCEDURE bfill(n: INTEGER);
  VAR i, f0, f: INTEGER;
BEGIN
  out(FBBASE, FULL); out(STRIDE, 256); out(SRCW, 1024); out(SRCH, 768); out(VMODE, 1);
  f0 := frames();
  FOR i := 1 TO n DO
    IF NOT blit(bFILL, 4*FULL, 0, 1024, 768, 1024, 0, (i * 37) MOD 256) THEN std.print('bfill: rejected\n'); RETURN END
  END;
  f := (frames() - f0) MOD 10000h;
  IF f = 0 THEN f := 1 END;
  std.print('%d blitter fills of 1024x768 in %d frames (the last: about %d us): %d words/s\n',
            n, f, bltus, n * 196608 DIV f * 60)
END bfill;

PROCEDURE bscroll(n: INTEGER);
  VAR i, f0, f: INTEGER;
BEGIN
  FOR i := 0 TO 11 DO                                    (* twelve colour bands of 64 rows *)
    IF NOT blit(bFILL, 4*FULL + i*64*1024, 0, 1024, 64, 1024, 0, (i*21 + 40) MOD 256) THEN RETURN END
  END;
  out(FBBASE, FULL); out(STRIDE, 256); out(SRCW, 1024); out(SRCH, 768); out(VMODE, 1);
  f0 := frames();
  FOR i := 1 TO n DO                                     (* up by 14 rows: a text line *)
    IF NOT blit(bCOPY, 4*FULL, 4*FULL + 14*1024, 1024, 754, 1024, 1024, 0) THEN std.print('bscroll: rejected\n'); RETURN END
  END;
  f := (frames() - f0) MOD 10000h;
  std.print('%d blitter scrolls of 1024x754 in %d frames (the last: about %d us)\n', n, f, bltus)
END bscroll;

PROCEDURE getp(base,stride,x,y: INTEGER): INTEGER;      (* pixel (x, y) of a buffer; stride in words *)
  VAR p: POINTER TO WORDS;
BEGIN
  p := sys.ADDRESS(base);
  RETURN byte(p^[y*stride + x DIV 4], x MOD 4)
END getp;

(* one glyph at BLT_DST, which then advances by 8 pixels: TXT_CHAR = char + fg<<8 + bg<<16, bit 24 = transparent bg *)
PROCEDURE putc(ch,fg,bg: INTEGER; tbg: BOOLEAN): BOOLEAN;
  VAR w, s, guard: INTEGER;
BEGIN
  w := ch + fg*256 + bg*65536;
  IF tbg THEN w := INTEGER(BITSET(w) + {24}) END;
  out(TXTCHAR, w);
  guard := 0;
  REPEAT s := inp(BLTOP); INC(guard) UNTIL NOT (31 IN BITSET(s)) OR (guard > 100000);
  RETURN NOT (31 IN BITSET(s)) & NOT (30 IN BITSET(s))
END putc;

PROCEDURE puts(x,y: INTEGER; s: ARRAY OF CHAR; fg,bg: INTEGER; tbg: BOOLEAN);   (* on the full screen *)
  VAR i: INTEGER;
BEGIN
  out(BLTDST, 4*FULL + y*1024 + x); out(BLTDS, 1024);
  i := 0;
  WHILE (i <= HIGH(s)) & (s[i] # 0C) DO
    IF NOT putc(ORD(s[i]), fg, bg, tbg) THEN RETURN END;
    INC(i)
  END
END puts;

PROCEDURE glyph;
  VAR c, r, x, bad, f0, f, i, fr: INTEGER;
BEGIN
  IF NOT blit(bFILL, 4*FULL, 0, 1024, 768, 1024, 0, BLUE) THEN std.print('glyph: fill rejected\n'); RETURN END;
  out(FBBASE, FULL); out(STRIDE, 256); out(SRCW, 1024); out(SRCH, 768); out(VMODE, 1);
  puts(0, 14, "Kronos 20K GPU: the text drawer, 2026-11-23", WHITE, BLUE, FALSE);
  FOR r := 0 TO 1 DO                                     (* the character set 20h..FFh in two lines *)
    out(BLTDST, 4*FULL + (42 + 14*r)*1024); out(BLTDS, 1024);
    FOR c := 0 TO 111 DO IF NOT putc(32 + 112*r + c, YELLOW, BLUE, FALSE) THEN RETURN END END
  END;
  FOR i := 0 TO 31 DO                                    (* colour bands, transparent text over them *)
    IF NOT blit(bFILL, 4*FULL + 84*1024 + 32*i, 0, 32, 14, 1024, 0, (i*8) MOD 256) THEN RETURN END
  END;
  puts(0, 84, "transparent text over thirty-two colour bands", WHITE, 0, TRUE);
  (* 'A' with fg 1 / bg 0 at (0, 112): each row against the font ROM's glyph *)
  out(BLTDST, 4*FULL + 112*1024); out(BLTDS, 1024);
  IF NOT putc(ORD('A'), 1, 0, FALSE) THEN RETURN END;
  bad := 0;
  FOR r := 0 TO 13 DO
    fr := 0;
    FOR x := 0 TO 7 DO fr := fr*2 + getp(FULL, 256, x, 112 + r) END;
    IF fr # glyphA[r] THEN INC(bad) END
  END;
  std.print("glyph: 'A' against the font ROM: %d of 14 rows wrong\n", bad);
  (* the same 'A' at pixel 11 (byte 3 of a word): pixel for pixel the same *)
  out(BLTDST, 4*FULL + 112*1024 + 11);
  IF NOT putc(ORD('A'), 1, 0, FALSE) THEN RETURN END;
  bad := 0;
  FOR r := 0 TO 13 DO
    FOR x := 0 TO 7 DO IF getp(FULL, 256, 11 + x, 112 + r) # getp(FULL, 256, x, 112 + r) THEN INC(bad) END END
  END;
  std.print("glyph: 'A' at pixel offset 3: %d of 112 pixels differ from the aligned one\n", bad);
  (* a screen of text, timed *)
  f0 := frames();
  FOR r := 0 TO 53 DO
    out(BLTDST, 4*FULL + 14*r*1024); out(BLTDS, 1024);
    FOR c := 0 TO 127 DO IF NOT putc(32 + (c + r) MOD 224, WHITE, BLACK, FALSE) THEN RETURN END END
  END;
  f := (frames() - f0) MOD 10000h;
  std.print('glyph: 6912 glyphs (128x54, a screen of text) in %d frames\n', f);
  puts(0, 14, "Kronos 20K GPU: the text drawer, 2026-11-23", WHITE, BLUE, FALSE)
END glyph;

PROCEDURE check;
  VAR x4, y, bad0, bad1, w: INTEGER; p0, p1: POINTER TO WORDS;
BEGIN
  p0 := sys.ADDRESS(DOOM0); p1 := sys.ADDRESS(DOOM1); bad0 := 0; bad1 := 0;
  FOR y := 0 TO 199 DO
    FOR x4 := 0 TO 79 DO
      w := pack(dpix(0,4*x4,y), dpix(0,4*x4+1,y), dpix(0,4*x4+2,y), dpix(0,4*x4+3,y));
      IF p0^[y*80 + x4] # w THEN INC(bad0) END;
      w := pack(dpix(1,4*x4,y), dpix(1,4*x4+1,y), dpix(1,4*x4+2,y), dpix(1,4*x4+3,y));
      IF p1^[y*80 + x4] # w THEN INC(bad1) END
    END
  END;
  std.print('check: DOOM buffer 0 against picture 0: %d of 16000 words differ; buffer 1 against picture 1: %d differ\n', bad0, bad1)
END check;

(* the IGD480 mode: four planes at PLANES (the original 1F8000h since ADDR_BITS 22,
   GPU.md 13 step 2; 1B0000h, the spare region, for step 1), the picture = index
   (x DIV 32 + y DIV 32) MOD 16 over the 512x512 planes, a one-pixel frame of index 15
   round the 480x360 window at (row, col); then VMODE 2 *)
PROCEDURE igd;
  VAR p, r, w, b, idx, row, col, c0, c1: INTEGER; pl, rg: POINTER TO WORDS; v: BITSET;
BEGIN
  IF NOT arg.number("row",row) THEN row := 151 END;
  IF NOT arg.number("col",col) THEN col := 16 END;
  row := row MOD 512; col := col MOD 512;
  pl := sys.ADDRESS(PLANES);
  FOR p := 0 TO 3 DO
    FOR r := 0 TO 511 DO
      FOR w := 0 TO 15 DO
        idx := (w + r DIV 32) MOD 16;
        IF p IN BITSET(idx) THEN v := {0..31} ELSE v := {} END;
        c0 := (r + 512 - row) MOD 512;                        (* the window's top and bottom rows *)
        IF (c0 = 0) OR (c0 = 359) THEN v := {0..31} END;
        c1 := (w*32 + 512 - col) MOD 512;                     (* its left and right columns, in this word? *)
        FOR b := 0 TO 31 DO
          IF ((c1 + b) MOD 512 = 0) OR ((c1 + b) MOD 512 = 479) THEN INCL(v, b) END
        END;
        pl^[p*2000h + r*16 + w] := INTEGER(v)
      END
    END
  END;
  rg := sys.ADDRESS(IGDM);
  out(PLBASE, PLANES); rg^[0] := row*80000h + col*400h; out(VMODE, 2);   (* SHIFT the driver's way *)
  std.print('igd: planes at %$6h, window at row %d column %d; PLANE_BASE %$6h, SHIFT (1F0000h) %$8h = I/O IGD_SHIFT %$8h, pause %d, LOCK %$8h\n',
            PLANES, row, col, inp(PLBASE), rg^[0], inp(IGDSHIFT), rg^[20h], rg^[0Fh])
END igd;

(* the driver's register block at 1F0000h: the 16 PALET words written (the driver's default
   palette palet0, or the test pattern i*111h+5 with "test") and read back; PALSTAT goes 1
   and, within a few frames, kbusd's palette daemon takes it (clears it) and sends the words
   to the host, whose palette RAM then colours the picture *)
PROCEDURE pal;
  CONST palet0 = ARRAY OF INTEGER
                 { 0FFFh, 0FFEh, 0FEFh, 0FEEh, 0EFFh, 0EFEh, 0EEFh, 0EEEh,
                   0DDDh, 0FFCh, 0FCFh, 0FCCh, 0CFFh, 0CFCh, 0CCFh, 0CCCh };
  VAR rg: POINTER TO WORDS; i, bad, v: INTEGER; test: BOOLEAN;
BEGIN
  test := word("test");
  rg := sys.ADDRESS(IGDM);
  rg^[0Fh] := 1;
  FOR i := 0 TO 15 DO
    IF test THEN v := i*111h + 5 ELSE v := palet0[i] END;
    rg^[10h+i] := v
  END;
  bad := 0;
  FOR i := 0 TO 15 DO
    IF test THEN v := i*111h + 5 ELSE v := palet0[i] END;
    IF rg^[10h+i] # v THEN INC(bad) END
  END;
  std.print('pal: 16 PALET words written (%s), %d read back wrong, PALSTAT %d right after; ',
            arg.words[HIGH(arg.words)], bad, rg^[21h]);
  FOR i := 1 TO 4 DO REPEAT UNTIL NOT ODD(rg^[20h]); REPEAT UNTIL ODD(rg^[20h]) END;   (* 4 frames *)
  std.print('%d four frames later (0 = kbusd took it); LOCK written 1 reads %d, word +5 reads %d\n',
            rg^[21h], rg^[0Fh], rg^[5])
END pal;

(* the vertical blanking as the driver sees it: the duty of pause bit 0, then its own init wait *)
PROCEDURE vbl;
  VAR rg: POINTER TO WORDS; i, n, m: INTEGER;
BEGIN
  rg := sys.ADDRESS(IGDM);
  n := 0;
  FOR i := 1 TO 100000 DO IF ODD(rg^[20h]) THEN INC(n) END END;
  std.print('vbl: pause bit set in %d of 100000 reads (the blanking is 38 of 806 lines, 4.7 percent); ', n);
  REPEAT UNTIL NOT ODD(rg^[0]); REPEAT UNTIL ODD(rg^[0]);      (* the driver's init *)
  n := 0; REPEAT INC(n) UNTIL NOT ODD(rg^[0]);                  (* the rest of this blanking *)
  m := 0; REPEAT INC(m) UNTIL ODD(rg^[0]);                      (* the visible lines, 768 *)
  n := 0; REPEAT INC(n) UNTIL NOT ODD(rg^[0]);                  (* one whole blanking, 38 lines *)
  std.print("the driver's 0-then-1 wait on SHIFT returned; then %d reads visible, %d reads blanking: %d lines of blanking per 806\n",
            m, n, (806*n) DIV (m+n))
END vbl;

VAR n, k: INTEGER;

BEGIN
  bars[0] := RED; bars[1] := YELLOW; bars[2] := GREEN; bars[3] := CYAN;
  bars[4] := BLUE; bars[5] := MAGENTA; bars[6] := WHITE; bars[7] := GREY;
  glyphA[0] := 00h; glyphA[1] := 00h; glyphA[2] := 10h; glyphA[3] := 38h; glyphA[4] := 6Ch;
  glyphA[5] := 0C6h; glyphA[6] := 0C6h; glyphA[7] := 0FEh; glyphA[8] := 0C6h; glyphA[9] := 0C6h;
  glyphA[10] := 0C6h; glyphA[11] := 0C6h; glyphA[12] := 00h; glyphA[13] := 00h;
  IF arg.flag('-','-') OR word("help") OR (HIGH(arg.words) < 0) THEN
    std.print('gputest regs | doom [k=0|1] | full | flip [n=100] | fill [n=10] | blt | bfill [n=10] | bscroll [n=30] | glyph | check | igd [row= col=] | pal [test] | vbl | text\n');
    HALT
  END;
  IF word("regs") THEN regs; HALT END;
  IF word("text") THEN out(VMODE, 0); regs; HALT END;
  out(WIN, 1);                                           (* the CPU may read the framebuffers *)
  fb := sys.ADDRESS(FULL + 196607);                      (* the probe word: the last of the full frame,
                                                            so the DOOM buffers stay as the host left them *)
  fb^[0] := 12345678h;
  IF fb^[0] # 12345678h THEN
    std.print('gputest: the GPU memory does not read back (%$8h) -- is the step-2d bitstream running?\n', fb^[0]);
    HALT(1)
  END;
  IF word("doom") THEN
    IF NOT arg.number("k",k) THEN k := 0 END;
    doom(DOOM0, k); showdoom(DOOM0)
  ELSIF word("full") THEN
    full
  ELSIF word("flip") THEN
    IF NOT arg.number("n",n) THEN n := 100 END;
    flip(n)
  ELSIF word("fill") THEN
    IF NOT arg.number("n",n) THEN n := 10 END;
    fill(n)
  ELSIF word("blt") THEN
    blt
  ELSIF word("bfill") THEN
    IF NOT arg.number("n",n) THEN n := 10 END;
    bfill(n)
  ELSIF word("bscroll") THEN
    IF NOT arg.number("n",n) THEN n := 30 END;
    bscroll(n)
  ELSIF word("glyph") THEN
    glyph
  ELSIF word("check") THEN
    check
  ELSIF word("igd") THEN
    igd
  ELSIF word("pal") THEN
    pal
  ELSIF word("vbl") THEN
    vbl
  ELSE
    std.print('gputest: what? try "gputest help"\n')
  END;
  regs
END gputest.
