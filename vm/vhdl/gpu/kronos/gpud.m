MODULE gpud; (* $N+ *)
(* The GPU server on the Tang Nano 20K -- doc/GPU.md 7, step 2d second half,
   the software stage. Needs kbusd (the devices /dev/kbi0 and /dev/kbo0).

     gpud [-v] [-s] &

   Takes the GPU's two bus channels from kbusd; since 2026-11-23 FILL and COPY
   go to the blitter (registers 110h-117h), -s does them in software as before:

     channel 2  MEMWR   payload word 0 = SDRAM word address, words 1.. = data,
                        copied into the GPU's memory (1B0000h..1F3FFFh only)
     channel 3  GPUCMD  payload word 0 = opcode, then its arguments:
         0 STATUS                         reply on channel 3 to the sender (below)
         1 MODE   vmode base stride w h   the scanout registers, in that order
         2 FLIP   next                    FB_NEXT: shown from the next vblank
         3 FILL   dst w h dstride colour  w pixels (a multiple of 4), colour a byte
         4 COPY   dst src w h dstride sstride   word copy; rows in the overlap-safe order
         5 SETADR adr                     the DMA stream address (channel 4, hardware)
         6 TEXT   dst stride attr n chars...  n glyphs of the console font from the word
                                          dst (stride in words) through the text drawer;
                                          attr = fg + bg<<8 (+ 10000h: transparent
                                          background); the characters four to a word
     the STATUS reply, 20 words: 100h, VMODE FB_BASE FB_NEXT STRIDE SRC_W SRC_H
     STATUS IRQ WIN, then memory-write packets, their words, commands, errors,
     frames the last FILL/COPY took, messages on other channels, the DMA's
     DMA_ADR, DMA_STAT, DMA_WORDS, and the blitter's BLT_OP.
   With the node's DMA path in the bitstream (2026-11-23) channels 2 and 4 are
   served by hardware and never reach this program: a MEMWR seen here means the
   bitstream has no DMA (the counters tell which).

   A packet whose addresses leave the GPU's memory is dropped and counted; so
   is a command with too few words. -v logs every command (not the writes).  *)

IMPORT  sys: SYSTEM;
IMPORT  bio: BIO;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  low: lowLevel;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST VMODE = 100h; FBBASE = 101h; FBNEXT = 102h; STRIDE = 103h; SRCW = 104h;
      SRCH = 105h; STATUS = 106h; IRQ = 107h; WIN = 108h;
      DMAADR = 10Ch; DMASTAT = 10Dh; DMAWORDS = 10Eh;
      BLTDST = 110h; BLTSRC = 111h; BLTW = 112h; BLTH = 113h; BLTDS = 114h; BLTSS = 115h;
      BLTCOL = 116h; BLTOP = 117h; TXTCHAR = 118h;  bFILL = 0; bCOPY = 1;
      MEMWR = 2; GPUCMD = 3;
      cSTATUS = 0; cMODE = 1; cFLIP = 2; cFILL = 3; cCOPY = 4; cSETADR = 5; cTEXT = 6;
      REPLY = 100h;
      GPULO = 1B0000h; GPUHI = 1F4000h;          (* RAM_TOP .. the bus node's window *)

VAR   fi, fo: bio.FILE;
      ibuf: ARRAY [0..255] OF INTEGER;           (* header + payload, as kbi0 gives it *)
      obuf: ARRAY [0..20] OF INTEGER;            (* address word + the reply *)
      npk, nwords, ncmd, nerr, lastf, nother: INTEGER;
      verbose, soft: BOOLEAN;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF width = 4 THEN s := s * {0..3} ELSE s := s * {0..7} END;
  RETURN INTEGER(s)
END field;

PROCEDURE frames(): INTEGER;
BEGIN RETURN INTEGER((BITSET(inp(STATUS))>>16) * {0..15}) END frames;

PROCEDURE inside(a,n: INTEGER): BOOLEAN;         (* words a..a+n-1 are the GPU's *)
BEGIN RETURN (a >= GPULO) & (n >= 0) & (a + n <= GPUHI) END inside;

PROCEDURE memwr(len: INTEGER);
  VAR a, n: INTEGER;
BEGIN
  IF len < 1 THEN INC(nerr); RETURN END;
  a := ibuf[1]; n := len - 1;
  IF NOT inside(a, n) THEN INC(nerr); RETURN END;
  IF n > 0 THEN low.move(sys.ADDRESS(a), sys.ADR(ibuf[2]), n) END;
  INC(npk); INC(nwords, n)
END memwr;

PROCEDURE fill(dst,w,h,dstride,colour: INTEGER);
  VAR p: sys.ADDRESS; y, x, wd, v: INTEGER;
BEGIN
  wd := w DIV 4;
  IF (h < 1) OR (wd < 1) OR (dstride < wd) OR NOT inside(dst, (h-1)*dstride + wd) THEN
    INC(nerr); RETURN
  END;
  colour := colour MOD 256;
  v := INTEGER(BITSET(colour) + (BITSET(colour)<<8) + (BITSET(colour)<<16) + (BITSET(colour)<<24));
  FOR y := 0 TO h-1 DO
    p := sys.ADDRESS(dst + y*dstride);
    FOR x := 1 TO wd DO p^ := v; p := p + 1 END
  END
END fill;

PROCEDURE copy(dst,src,w,h,dstride,sstride: INTEGER);
  VAR y, wd: INTEGER;
BEGIN
  wd := w DIV 4;
  IF (h < 1) OR (wd < 1) OR (dstride < wd) OR (sstride < wd)
     OR NOT inside(dst, (h-1)*dstride + wd) OR NOT inside(src, (h-1)*sstride + wd) THEN
    INC(nerr); RETURN
  END;
  IF dst <= src THEN
    FOR y := 0 TO h-1 DO low.move(sys.ADDRESS(dst + y*dstride), sys.ADDRESS(src + y*sstride), wd) END
  ELSE
    FOR y := h-1 TO 0 BY -1 DO low.move(sys.ADDRESS(dst + y*dstride), sys.ADDRESS(src + y*sstride), wd) END
  END
END copy;

(* one blitter operation: pixel addresses and strides; FALSE if rejected *)
PROCEDURE blit(op,dst,src,w,h,ds,ss,col: INTEGER): BOOLEAN;
  VAR s, guard: INTEGER;
BEGIN
  out(BLTDST, dst); out(BLTSRC, src); out(BLTW, w); out(BLTH, h);
  out(BLTDS, ds); out(BLTSS, ss); out(BLTCOL, col);
  out(BLTOP, INTEGER(BITSET(op) + {31}));
  guard := 0;
  REPEAT s := inp(BLTOP); INC(guard) UNTIL NOT (31 IN BITSET(s)) OR (guard > 1000000);
  RETURN NOT (31 IN BITSET(s)) & NOT (30 IN BITSET(s))
END blit;

PROCEDURE command(src,len: INTEGER);
  VAR op, f0, i, ch, attr, s, guard: INTEGER;
BEGIN
  IF len < 1 THEN INC(nerr); RETURN END;
  op := ibuf[1]; INC(ncmd);
  IF verbose & (op # cSTATUS) THEN
    std.print('gpud: command %d from node %d, %d words\n', op, src, len-1)
  END;
  CASE op OF
  |cSTATUS:
      obuf[0] := INTEGER(BITSET(src) + (BITSET(GPUCMD)<<8));
      obuf[1] := REPLY + cSTATUS;
      obuf[2] := inp(VMODE);  obuf[3] := inp(FBBASE); obuf[4] := inp(FBNEXT); obuf[5] := inp(STRIDE);
      obuf[6] := inp(SRCW);   obuf[7] := inp(SRCH);   obuf[8] := inp(STATUS); obuf[9] := inp(IRQ);
      obuf[10] := inp(WIN);
      obuf[11] := npk; obuf[12] := nwords; obuf[13] := ncmd; obuf[14] := nerr;
      obuf[15] := lastf; obuf[16] := nother;
      obuf[17] := inp(DMAADR); obuf[18] := inp(DMASTAT); obuf[19] := inp(DMAWORDS);
      obuf[20] := inp(BLTOP);
      bio.write(fo, sys.ADR(obuf), 21*4);
      IF NOT bio.done THEN INC(nerr) END
  |cMODE:
      IF len >= 6 THEN
        out(FBBASE, ibuf[3]); out(STRIDE, ibuf[4]); out(SRCW, ibuf[5]); out(SRCH, ibuf[6]);
        out(VMODE, ibuf[2])
      ELSE INC(nerr) END
  |cFLIP:
      IF len >= 2 THEN out(FBNEXT, ibuf[2]) ELSE INC(nerr) END
  |cFILL:
      IF len >= 6 THEN
        f0 := frames();
        IF soft THEN fill(ibuf[2], ibuf[3], ibuf[4], ibuf[5], ibuf[6])
        ELSIF NOT blit(bFILL, ibuf[2]*4, 0, ibuf[3], ibuf[4], ibuf[5]*4, 0, ibuf[6]) THEN INC(nerr) END;
        lastf := (frames() - f0) MOD 10000h
      ELSE INC(nerr) END
  |cCOPY:
      IF len >= 7 THEN
        f0 := frames();
        IF soft THEN copy(ibuf[2], ibuf[3], ibuf[4], ibuf[5], ibuf[6], ibuf[7])
        ELSIF NOT blit(bCOPY, ibuf[2]*4, ibuf[3]*4, ibuf[4], ibuf[5], ibuf[6]*4, ibuf[7]*4, 0) THEN INC(nerr) END;
        lastf := (frames() - f0) MOD 10000h
      ELSE INC(nerr) END
  |cSETADR:
      IF len >= 2 THEN out(DMAADR, ibuf[2]) ELSE INC(nerr) END
  |cTEXT:
      IF (len >= 5) & (ibuf[5] >= 0) & (len >= 5 + (ibuf[5] + 3) DIV 4) THEN
        f0 := frames();
        out(BLTDST, ibuf[2]*4); out(BLTDS, ibuf[3]*4);
        attr := INTEGER(BITSET(ibuf[4]) << 8);
        FOR i := 0 TO ibuf[5]-1 DO
          ch := INTEGER((BITSET(ibuf[6 + i DIV 4]) >> (8*(i MOD 4))) * {0..7});
          out(TXTCHAR, ch + attr);
          guard := 0;
          REPEAT s := inp(BLTOP); INC(guard) UNTIL NOT (31 IN BITSET(s)) OR (guard > 100000);
          IF (31 IN BITSET(s)) OR (30 IN BITSET(s)) THEN INC(nerr) END
        END;
        lastf := (frames() - f0) MOD 10000h
      ELSE INC(nerr) END
  ELSE INC(nerr)
  END
END command;

VAR h, len, chan, src: INTEGER;

BEGIN
  IF arg.flag('-','-') OR arg.flag('-','h') THEN
    std.print('gpud [-v] [-s] &   -- the GPU server: bus channels 2 (memory write) and 3 (commands); -s = FILL/COPY in software\n'); HALT
  END;
  verbose := arg.flag('-','v'); soft := arg.flag('-','s');
  bio.check_io(FALSE);
  bio.open(fi, "/dev/kbi0", "r");
  IF NOT bio.done THEN std.print('gpud: cannot open /dev/kbi0 (%h) -- is kbusd running?\n', bio.error); HALT(1) END;
  bio.open(fo, "/dev/kbo0", "w");
  IF NOT bio.done THEN std.print('gpud: cannot open /dev/kbo0 (%h)\n', bio.error); HALT(1) END;
  out(WIN, 1);                                   (* COPY reads the GPU's memory *)
  npk := 0; nwords := 0; ncmd := 0; nerr := 0; lastf := 0; nother := 0;
  std.print('gpud: serving channel %d (memory write) and %d (commands)\n', MEMWR, GPUCMD);
  LOOP
    bio.fread(fi, sys.ADR(ibuf), 0, 1024);       (* waits for the next message *)
    IF NOT bio.done THEN
      std.print('gpud: read error %h -- stopping\n', bio.error); EXIT
    END;
    IF bio.iolen >= 4 THEN
      h := ibuf[0]; len := field(h,16,8); chan := field(h,8,8); src := field(h,0,4);
      IF bio.iolen < (len + 1) * 4 THEN INC(nerr)
      ELSIF chan = MEMWR THEN memwr(len)
      ELSIF chan = GPUCMD THEN command(src, len)
      ELSE INC(nother)
      END
    END
  END;
  bio.close(fi); bio.close(fo)
END gpud.
