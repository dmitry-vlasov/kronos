IMPLEMENTATION MODULE LabtamVDU; (* 2026-11-25: the Labtam VDU of the 1988 Kronos games on the
   20K's FRAMEBUFFER. The original kept two 800x300 bit planes in the Labtam terminal's
   shared memory and asked its 8086 to transfer rectangles. Here the two planes are RAM
   arrays behind the same `layer` pointers, and `block` converts the rectangle into an
   800x300 8-bit framebuffer (VMODE 1 at 1C0000h, stride 200 words) that the scanout's
   scaler STRETCHES to the full 1024x768 panel: the original 4:3 monitor's proportions,
   whose pixels were 2.56 times taller than wide (2026-11-25). Pixel value = bit of
   layer 0 + 2 * bit of layer 1, four colours set through the IGD480 palette registers
   (black, white, red, yellow -> the host's palette entries 0..3). Nothing else changes:
   the games draw into the planes and call block, as they always did. Leo's interface. *)

IMPORT  sys: SYSTEM;
IMPORT  tsk: tskEnv;

CONST VMODE = 100h; FBBASE = 101h; STRIDE = 103h; SRCW = 104h; SRCH = 105h;
      FULL  = 1C0000h;                       (* the 1024x768 framebuffer *)
      FSTRIDE = 200;                         (* 800 pixels = 200 words a line *)
      PALET = 1F0010h;                       (* the IGD480's 16 palette words (igd_regs) *)
      W = 800;  H = 300;  WPL = 25;

PROCEDURE out(reg,val: INTEGER); CODE 91h END out;

VAR lay0, lay1: ARRAY [0..H-1] OF Line;
    tab   : ARRAY [0..255] OF BITSET;        (* nibble of layer 0 + 16 * nibble of layer 1 -> a framebuffer word *)
    bcb   : RECORD flag,len,hei,ofs: INTEGER END;
    fb    : POINTER TO ARRAY [0..196607] OF BITSET;
    runned, autoRe: BOOLEAN;

PROCEDURE block(lay,x,y: INTEGER; w,h: INTEGER);
(* the rectangle (x,y)-(x+w-1,y+h-1) of the planes, y = the line from the top, to the panel *)
  VAR r,g,g0,g1,nib,k,row: INTEGER; w0,w1: BITSET;
BEGIN
  IF NOT runned THEN RETURN END;
  IF x<0 THEN INC(w,x); x:=0 END;
  IF y<0 THEN INC(h,y); y:=0 END;
  IF x+w>W THEN w:=W-x END;
  IF y+h>H THEN h:=H-y END;
  IF (w<=0) OR (h<=0) THEN RETURN END;
  g0:=x DIV 4;  g1:=(x+w-1) DIV 4;           (* 4-pixel groups = framebuffer words *)
  FOR r:=y TO y+h-1 DO
    row:=r*FSTRIDE;
    FOR g:=g0 TO g1 DO
      k:=(g MOD 8)*4;
      w0:=lay0[r][g DIV 8];  w1:=lay1[r][g DIV 8];
      nib:=INTEGER((w0>>k)*{0..3}) + 16*INTEGER((w1>>k)*{0..3});     (* >> rotates: masked *)
      fb^[row+g]:=tab[nib]
    END
  END
END block;

PROCEDURE update;  BEGIN END update;
PROCEDURE ready(): BOOLEAN;  BEGIN RETURN TRUE END ready;
PROCEDURE running(): BOOLEAN;  BEGIN RETURN runned END running;

PROCEDURE palette;
(* entries 0..3: black, white, red, yellow -- ptrans-coded nibbles, as the IGD480 driver writes them *)
  VAR p: POINTER TO ARRAY [0..15] OF INTEGER;
BEGIN
  p:=sys.ADDRESS(PALET);
  p^[0]:=0FFFh; p^[1]:=0000h; p^[2]:=0FF0h; p^[3]:=0F00h
END palette;

PROCEDURE runVDU;
  VAR i: INTEGER;
BEGIN
  IF runned THEN RETURN END;
  fb:=sys.ADDRESS(FULL);
  FOR i:=0 TO H*FSTRIDE-1 DO fb^[i]:={} END;
  out(FBBASE,FULL); out(STRIDE,FSTRIDE); out(SRCW,W); out(SRCH,H);   (* the scaler does the rest *)
  palette;
  out(VMODE,1);
  runned:=TRUE;
  block(0,0,0,W,H)
END runVDU;

PROCEDURE stopVDU;
BEGIN
  IF NOT runned THEN RETURN END;
  out(VMODE,0);                                 (* the console comes back to the panel *)
  runned:=FALSE
END stopVDU;

PROCEDURE auto(resh: BOOLEAN);
BEGIN autoRe:=resh END auto;                    (* every change arrives through block *)

PROCEDURE final;
BEGIN stopVDU END final;

VAR i,j,v: INTEGER; wd: BITSET;

BEGIN
  layer[0]:=sys.ADR(lay0);  layer[1]:=sys.ADR(lay1);
  FOR i:=0 TO H-1 DO FOR j:=0 TO WPL-1 DO lay0[i][j]:={}; lay1[i][j]:={} END END;
  FOR i:=0 TO 255 DO                           (* pixel k of the group -> byte k, byte 0 leftmost *)
    wd:={};
    FOR j:=0 TO 3 DO
      v:=0;
      IF j IN BITSET(i MOD 16) THEN v:=1 END;
      IF j IN BITSET(i DIV 16) THEN INC(v,2) END;
      wd:=wd+(BITSET(v)<<(8*j))
    END;
    tab[i]:=wd
  END;
  bcb.flag:=0; bcb.len:=0; bcb.hei:=0; bcb.ofs:=0;
  control:=sys.ADR(bcb);
  runned:=FALSE;  autoRe:=FALSE;
  tsk.final(final);
  runVDU;
  auto(TRUE)
END LabtamVDU.
