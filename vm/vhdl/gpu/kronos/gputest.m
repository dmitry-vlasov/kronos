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
      DOOM0 = 1B8000h; DOOM1 = 1BC000h; FULL = 1C0000h;
      RED = 0E0h; YELLOW = 0FCh; GREEN = 1Ch; CYAN = 1Fh; BLUE = 03h;
      MAGENTA = 0E3h; WHITE = 0FFh; GREY = 49h; BLACK = 0;

TYPE  WORDS = ARRAY [0..3FFFFh] OF INTEGER;             (* 256K words: a full frame is 196,608 *)
VAR   fb: POINTER TO WORDS;
      bars: ARRAY [0..7] OF INTEGER;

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

VAR n, k: INTEGER;

BEGIN
  bars[0] := RED; bars[1] := YELLOW; bars[2] := GREEN; bars[3] := CYAN;
  bars[4] := BLUE; bars[5] := MAGENTA; bars[6] := WHITE; bars[7] := GREY;
  IF arg.flag('-','-') OR word("help") OR (HIGH(arg.words) < 0) THEN
    std.print('gputest regs | doom [k=0|1] | full | flip [n=100] | fill [n=10] | text\n');
    HALT
  END;
  IF word("regs") THEN regs; HALT END;
  IF word("text") THEN out(VMODE, 0); regs; HALT END;
  out(WIN, 1);                                           (* the CPU may read the framebuffers *)
  fb := sys.ADDRESS(DOOM0);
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
  ELSE
    std.print('gputest: what? try "gputest help"\n')
  END;
  regs
END gputest.
