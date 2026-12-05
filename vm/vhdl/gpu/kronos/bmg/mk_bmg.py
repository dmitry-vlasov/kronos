#!/usr/bin/env python3
"""mk_bmg.py OUTDIR [--test]

The software BMG: sys/graph/BMG.m with its CODE wrappers for the Kronos 2.6
graphics microcode (bmg F9h, bblt EEh, bmv 97h) replaced by Modula-2 that does
what the microcode did, as the VM models it (vm/int/src/VM.cpp). Everything
else is the original, so the result compiles against the world's unchanged
BMG.sym and every client stays binary-compatible (GPU.md 13, step 5).

Writes OUTDIR/BMG.m. With --test also OUTDIR/BMGS.d and OUTDIR/BMGS.m -- the
same code as a module named BMGS, so bmgtest.m can run both libraries side by
side in the VM (where the original's microcode exists) and compare the planes;
--vmclip makes BMGS copy the VM's one-pixel-short line clipping (see _clip).
"""
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '../../../../..'))
SRC = os.path.join(ROOT, 'excelsior/src/sys/graph/BMG.m')
DEF = os.path.join(ROOT, 'excelsior/src/sys/graph/BMG.d')

SOFT = r'''
(* ------- the Kronos 2.6 graphics microcode, done in Modula-2 (2026-11-24) -------
   The FPGA Kronos (vm/vhdl/5.0/cpu) has no bmg/bblt/bmv opcodes, so these
   procedures do in software what the microcode did, as the VM models it
   (vm/int/src/VM.cpp: _gbblt, BitMove, vline, line, clip, circle, circlef,
   trif, dch). Coordinates here are ROW coordinates (y grows down in memory),
   the callers above convert. This file is generated from sys/graph/BMG.m by
   vm/vhdl/gpu/kronos/bmg/mk_bmg.py: only this block and `arc` differ. *)

TYPE BSP = POINTER TO BITSET;

CONST                                                       (* lowm[n] = {0..n-1} *)
  lowm = ARRAY OF BITSET {
      {},
      {0..00}, {0..01}, {0..02}, {0..03}, {0..04}, {0..05}, {0..06}, {0..07},
      {0..08}, {0..09}, {0..10}, {0..11}, {0..12}, {0..13}, {0..14}, {0..15},
      {0..16}, {0..17}, {0..18}, {0..19}, {0..20}, {0..21}, {0..22}, {0..23},
      {0..24}, {0..25}, {0..26}, {0..27}, {0..28}, {0..29}, {0..30}, {0..31} };

(* On the Kronos << and >> of a BITSET ROTATE (rol/ror): these are the shifts *)

PROCEDURE lowmask(n: INTEGER): BITSET;                      (* {0..n-1} *)
BEGIN
  IF n<=0 THEN RETURN {} END;
  IF n>=32 THEN RETURN {0..31} END;
  RETURN lowm[n]
END lowmask;

PROCEDURE shl(x: BITSET; n: INTEGER): BITSET;              (* x << n, zeros in *)
BEGIN
  IF n<=0 THEN RETURN x END;
  IF n>=32 THEN RETURN {} END;
  RETURN (x<<n)-lowm[n]
END shl;

PROCEDURE shr(x: BITSET; n: INTEGER): BITSET;              (* x >> n, zeros in *)
BEGIN
  IF n<=0 THEN RETURN x END;
  IF n>=32 THEN RETURN {} END;
  RETURN (x>>n)*lowm[32-n]
END shr;

PROCEDURE getbits(a: ADDRESS; ofs,n: INTEGER): BITSET;
(* the n (1..32) bits at bit offset ofs (0..31) of the words at a, moved down to bit 0 *)
  VAR p: BSP; s: BITSET;
BEGIN
  p:=a;  s:=shr(p^,ofs);
  IF (ofs>0) & (ofs+n>32) THEN p:=a+1; s:=s+shl(p^,32-ofs) END;
  RETURN s*lowmask(n)
END getbits;

PROCEDURE gbblt(mode,des,des_ofs,sou,sou_ofs,nobits: INTEGER);
(* nobits from bit sou_ofs of word sou to bit des_ofs of word des, a destination word at a time *)
  VAR d: BSP; n,db,sb: INTEGER; s,m: BITSET; da,sa: ADDRESS;
BEGIN
  IF nobits<=0 THEN RETURN END;
  da:=ADDRESS(des)+des_ofs DIV 32;  db:=des_ofs MOD 32;
  sa:=ADDRESS(sou)+sou_ofs DIV 32;  sb:=sou_ofs MOD 32;
  mode:=mode MOD 4;
  WHILE nobits>0 DO
    n:=32-db;  IF n>nobits THEN n:=nobits END;
    s:=shl(getbits(sa,sb,n),db);
    d:=da;
    CASE mode OF
    |rep: m:=shl(lowmask(n),db);  d^:=(d^-m)+s
    |or : d^:=d^+s
    |xor: d^:=d^/s
    |bic: d^:=d^-s
    ELSE
    END;
    DEC(nobits,n);  da:=da+1;  db:=0;
    INC(sb,n);  IF sb>=32 THEN DEC(sb,32); sa:=sa+1 END
  END
END gbblt;

PROCEDURE _bblt(des: ADDRESS; des_ofs: INTEGER;
                  sou: ADDRESS; sou_ofs: INTEGER; nobits: INTEGER);
BEGIN gbblt(rep,INTEGER(des),des_ofs,INTEGER(sou),sou_ofs,nobits) END _bblt;

PROCEDURE bmv(des,des_ofs,sou,sou_ofs,nobits: INTEGER);
(* a bit move that survives overlap: when the destination starts inside the
   source it goes through a buffer, or backwards bit by bit if too long *)
  VAR tmp: ARRAY [0..maxW DIV 32] OF WORD;  dbit,sbit,i,db,sb: INTEGER;  p,q: BSP;
BEGIN
  IF nobits<=0 THEN RETURN END;
  dbit:=des*32+des_ofs;  sbit:=sou*32+sou_ofs;
  IF (dbit<=sbit) OR (dbit>=sbit+nobits) THEN
    gbblt(rep,des,des_ofs,sou,sou_ofs,nobits)
  ELSIF nobits<=maxW THEN
    gbblt(rep,INTEGER(ADR(tmp)),0,sou,sou_ofs,nobits);
    gbblt(rep,des,des_ofs,INTEGER(ADR(tmp)),0,nobits)
  ELSE
    db:=des_ofs+nobits-1;  sb:=sou_ofs+nobits-1;
    FOR i:=1 TO nobits DO
      p:=ADDRESS(sou)+sb DIV 32;  q:=ADDRESS(des)+db DIV 32;
      IF (sb MOD 32) IN p^ THEN q^:=q^+{db MOD 32} ELSE q^:=q^-{db MOD 32} END;
      DEC(db);  DEC(sb)
    END
  END
END bmv;

PROCEDURE dch(m: INTEGER; bmd: BITMAP; x,y: INTEGER; f: FONT; ch: CHAR);
(* one cell of an unpacked font: W bits wide (<32), H rows from f^.BASE+ORD(ch)*H,
   into the layer bmd^.BASE from row y down; mode bit 2 inverts the glyph *)
  VAR w,h,i,x32: INTEGER;  wm,fl,fh,ml,mh,inv: BITSET;  L,F: ADDRESS;  p: BSP;
BEGIN
  w:=f^.W MOD 32;  h:=f^.H MOD 64;
  F:=f^.BASE+ORD(ch)*h;
  L:=bmd^.BASE+y*bmd^.WPL+x DIV 32;  x32:=x MOD 32;
  wm:=lowmask(w);
  IF (m DIV 4) MOD 2 = 1 THEN inv:={0..31} ELSE inv:={} END;
  m:=m MOD 4;
  FOR i:=1 TO h DO
    p:=F;  fl:=(p^/inv)*wm;
    IF x32=0 THEN ml:=wm; fh:={}; mh:={}
    ELSE ml:=shl(wm,x32); mh:=shr(wm,32-x32); fh:=shr(fl,32-x32); fl:=shl(fl,x32)
    END;
    p:=L;
    CASE m OF
    |rep: p^:=(p^-ml)+fl
    |or : p^:=p^+fl
    |xor: p^:=p^/fl
    |bic: p^:=p^-fl
    ELSE
    END;
    IF x32#0 THEN
      p:=L+1;
      CASE m OF
      |rep: p^:=(p^-mh)+fh
      |or : p^:=p^+fh
      |xor: p^:=p^/fh
      |bic: p^:=p^-fh
      ELSE
      END
    END;
    L:=L+bmd^.WPL;  F:=F+1
  END
END dch;

PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;
BEGIN RETURN (x>=0) & (y>=0) & (x<w) & (y<h) END in_rect;

PROCEDURE rchkz(x,hi: INTEGER): BOOLEAN;
BEGIN RETURN (x>=0) & (x<=hi) END rchkz;

PROCEDURE chk16(x: INTEGER): BOOLEAN;
CODE cod.lid 00h 80h cod.neg cod.lid 0FFh 7Fh cod.rchk END chk16;

PROCEDURE _vline(m: INTEGER; bmd: BITMAP; x,y,len: INTEGER);
(* len bits down column x from row y of the layer bmd^.BASE; rep sets, as the microcode did *)
  VAR a: BSP;  b: BITSET;  i,wpl: INTEGER;
BEGIN
  IF (x<0) OR (x>=bmd^.W) THEN RETURN END;
  a:=bmd^.BASE+y*bmd^.WPL+x DIV 32;  b:={x MOD 32};  wpl:=bmd^.WPL;
  CASE m MOD 4 OF
  |rep,or: FOR i:=1 TO len DO a^:=a^+b; a:=ADDRESS(a)+wpl END
  |xor:    FOR i:=1 TO len DO a^:=a^/b; a:=ADDRESS(a)+wpl END
  |bic:    FOR i:=1 TO len DO a^:=a^-b; a:=ADDRESS(a)+wpl END
  ELSE
  END
END _vline;

PROCEDURE half(v: INTEGER): INTEGER;
(* v/2 rounded towards zero, as the VM's C does -- the Kronos DIV would floor *)
BEGIN
  IF v<0 THEN RETURN -((-v) DIV 2) ELSE RETURN v DIV 2 END
END half;

PROCEDURE bisect(VAR x0,y0,x1,y1: INTEGER; w,h: INTEGER): BOOLEAN;
(* the microcode's clip of a line to 0..w-1 x 0..h-1 by bisection; FALSE = nothing left *)
  VAR x2,y2,xc,yc,xx,yy: INTEGER;
BEGIN
  x2:=x0;  y2:=y0;
  IF in_rect(x1,y1,w,h) THEN x2:=x1; y2:=y1 END;
  IF NOT in_rect(x2,y2,w,h) THEN
    LOOP
      x2:=half(x2+x1);  y2:=half(y2+y1);
      IF in_rect(x2,y2,w,h) THEN EXIT END;
      IF (x0=x2) & (y0=y2) OR (x1=x2) & (y1=y2) THEN RETURN FALSE END;
      IF ((x2<0)=(x0<0)) OR ((y2<0)=(y0<0)) THEN x0:=x2; y0:=y2 ELSE x1:=x2; y1:=y2 END
    END
  END;
  IF NOT in_rect(x0,y0,w,h) THEN
    xx:=x2;  yy:=y2;
    LOOP
      xc:=half(x0+xx);  yc:=half(y0+yy);
      IF (xc=x0) & (yc=y0) OR (xc=xx) & (yc=yy) THEN EXIT END;
      IF in_rect(xc,yc,w,h) THEN xx:=xc; yy:=yc ELSE x0:=xc; y0:=yc END
    END;
    x0:=xx;  y0:=yy
  END;
  IF NOT in_rect(x1,y1,w,h) THEN
    xx:=x2;  yy:=y2;
    LOOP
      xc:=half(x1+xx);  yc:=half(y1+yy);
      IF (xc=x1) & (yc=y1) OR (xc=xx) & (yc=yy) THEN EXIT END;
      IF in_rect(xc,yc,w,h) THEN xx:=xc; yy:=yc ELSE x1:=xc; y1:=yc END
    END;
    x1:=xx;  y1:=yy
  END;
  RETURN TRUE
END bisect;

PROCEDURE _line(mode: INTEGER;  bmd: BITMAP; x,y,x1,y1: INTEGER);
(* a line between two points of the layer bmd^.BASE, clipped to the bitmap;
   bit 0 of bmd^.PATTERN says whether a dot is drawn, then the pattern rotates *)
  VAR w,h,t: INTEGER;

  PROCEDURE pdot(x,y: INTEGER);
    VAR r: BITSET;
  BEGIN
    r:=bmd^.PATTERN;
    IF 0 IN r THEN _vline(mode,bmd,x,y,1); r:=shr(r,1)+{31} ELSE r:=shr(r,1) END;
    bmd^.PATTERN:=r
  END pdot;

  PROCEDURE drawline(x,y,x1,y1: INTEGER);
    VAR i,j,dx,dy,p,q,d,k: INTEGER;
  BEGIN
    IF x<=x1 THEN i:=1 ELSE i:=-1 END;
    IF y<=y1 THEN j:=1 ELSE j:=-1 END;
    dx:=ABS(x1-x);  dy:=ABS(y1-y);
    IF dx>dy THEN
      p:=2*dy;  q:=2*(dy-dx);  d:=dy-dx;  k:=dx;
      REPEAT
        pdot(x,y);
        IF d<=dy THEN INC(d,p) ELSE INC(d,q); INC(y,j) END;
        INC(x,i);  DEC(k)
      UNTIL k<0
    ELSIF dx<dy THEN
      p:=2*dx;  q:=2*(dx-dy);  d:=dx-dy;  k:=dy;
      REPEAT
        pdot(x,y);
        IF d<=dx THEN INC(d,p) ELSE INC(d,q); INC(x,i) END;
        INC(y,j);  DEC(k)
      UNTIL k<0
    ELSE
      k:=dx;
      REPEAT pdot(x,y); INC(y,j); INC(x,i); DEC(k) UNTIL k<0
    END
  END drawline;

BEGIN
  w:=bmd^.W;  h:=bmd^.H;  mode:=mode MOD 4;
  IF x=x1 THEN
    IF y>y1 THEN t:=y; y:=y1; y1:=t END;
    IF y<0 THEN y:=0 END;  IF y1>=h THEN y1:=h-1 END;
    IF y<=y1 THEN _vline(mode,bmd,x,y,y1-y+1) END;
    RETURN
  END;
  IF y=y1 THEN
    IF (y<0) OR (y>=h) THEN RETURN END;
    IF x>x1 THEN t:=x; x:=x1; x1:=t END;
    IF x<0 THEN x:=0 END;  IF x1>=w THEN x1:=w-1 END;
    IF x<=x1 THEN gbblt(mode,INTEGER(bmd^.BASE)+y*bmd^.WPL,x,INTEGER(lineFF),x,x1-x+1) END;
    RETURN
  END;
  IF x1<x THEN t:=x; x:=x1; x1:=t; t:=y; y:=y1; y1:=t END;
  IF in_rect(x,y,w,h) & in_rect(x1,y1,w,h) THEN drawline(x,y,x1,y1)
  ELSIF bisect(x,y,x1,y1,w,h) THEN drawline(x,y,x1,y1)
  END
END _line;

PROCEDURE _clip(VAR clip: CLIP; w,h:INTEGER): BOOLEAN;
(* the line in clip cut to 0..w-1 x 0..h-1, left end first so a line and its reverse agree *)
  VAR i: INTEGER;
BEGIN
  WITH clip DO
    IF x1<x0 THEN i:=x1; x1:=x0; x0:=i; i:=y1; y1:=y0; y0:=i END;
    RETURN bisect(x0,y0,x1,y1,w@CLIPDEC@,h@CLIPDEC@)
  END
END _clip;

PROCEDURE _circ(mode: INTEGER; bm: BITMAP; VAR context: CIRC; X,Y: INTEGER);
(* one step of a circle round (X,Y): its eight points, then the next (x,y) *)
  VAR i,px,py: INTEGER;
BEGIN
  FOR i:=0 TO 7 DO
    IF i>=4 THEN
      IF ODD(i) THEN py:=-context.x ELSE py:=context.x END;
      IF (i DIV 2) MOD 2 = 1 THEN px:=-context.y ELSE px:=context.y END
    ELSE
      IF ODD(i) THEN px:=-context.x ELSE px:=context.x END;
      IF (i DIV 2) MOD 2 = 1 THEN py:=-context.y ELSE py:=context.y END
    END;
    INC(px,X);  INC(py,Y);
    IF in_rect(px,py,bm^.W,bm^.H) THEN _vline(mode,bm,px,py,1) END
  END;
  INC(context.co,context.y);  INC(context.y);
  IF context.co>=context.x THEN DEC(context.co,context.x); DEC(context.x) END
END _circ;

PROCEDURE _circf(VAR crf_context: CIRCF);
BEGIN
  WITH crf_context DO
    INC(co,y);  INC(y);  do:=FALSE;
    IF co>=x THEN DEC(co,x); xn:=x; DEC(x); yn:=y-1; do:=TRUE END
  END
END _circf;

PROCEDURE _trif(VAR context: TRIF);
BEGIN
  WITH context DO
    IF case THEN
      IF Gx THEN
        REPEAT
          INC(co,Dy);  INC(x,dx);
          IF co>=Dx THEN DEC(co,Dx); INC(y,dy); xn:=x-dx; yn:=y-dy; RETURN END
        UNTIL x=xl;
        xn:=x;  yn:=y
      ELSE
        INC(co,Dx);  INC(y,dy);  xn:=x;  yn:=y-dy;
        IF co>=Dy THEN DEC(co,Dy); INC(x,dx); xn:=x-dx END
      END
    ELSE
      IF Gx THEN
        REPEAT
          INC(co,Dy);  INC(x,dx);
          IF co>=Dx THEN DEC(co,Dx); INC(y,dy); xn:=x; yn:=y; RETURN END
        UNTIL x=xl
      ELSE
        INC(co,Dx);  INC(y,dy);
        IF co>=Dy THEN DEC(co,Dy); INC(x,dx) END
      END;
      xn:=x;  yn:=y
    END
  END
END _trif;
'''

def generate(src, vmclip=False):
    s = src
    # 1. the wrappers: from gbblt to the end of _trif
    i = s.index('PROCEDURE gbblt(')
    j = s.index('END _trif;') + len('END _trif;')
    # the VM's clip() decrements the bounds a second time (BMG's wrapper already
    # passed w-1, h-1), so its clipped lines stop one pixel short of the right
    # and top edges; --vmclip copies that, for a plane-exact comparison with
    # the VM. The production library clips to the full rectangle.
    soft = SOFT.replace('@CLIPDEC@', '-1' if vmclip else '')
    s = s[:i] + soft.lstrip('\n') + s[j:]
    # 2. arc: no microcode arc -- drop inerarc and its fast path, every arc goes dot by dot
    i = s.index('  PROCEDURE inerarc;')
    j = s.index('  END inerarc;') + len('  END inerarc;\n')
    s = s[:i] + '  (* inerarc, the microcode arc, is gone: every arc is drawn dot by dot below *)\n' + s[j:]
    old = ('  IF (X0-R>=tool.clip.x) & (X0+R<=tool.clip.x+tool.clip.w)\n'
           '   & (Y0-R>=tool.clip.y) & (Y0+R<=tool.clip.y+tool.clip.h)\n'
           '  THEN\n'
           '    inerarc; RETURN\n'
           '  END;\n')
    assert s.count(old) == 1
    s = s.replace(old, '')
    # 3. the header
    old = 'IMPLEMENTATION MODULE BMG; (*$N+ Leo & Nick 05-Oct-90. (c) KRONOS *)'
    assert s.count(old) == 1
    s = s.replace(old, old + '\n(* SOFTWARE BMG for the FPGA Kronos, 2026-11-24: see the block "the Kronos 2.6\n'
                             '   graphics microcode, done in Modula-2" below; generated by mk_bmg.py *)')
    return s

def main():
    out = sys.argv[1]
    test = '--test' in sys.argv
    vmclip = '--vmclip' in sys.argv
    os.makedirs(out, exist_ok=True)
    src = open(SRC, encoding='latin-1').read()
    soft = generate(src)
    open(os.path.join(out, 'BMG.m'), 'w', encoding='latin-1').write(soft)
    print('wrote', os.path.join(out, 'BMG.m'), len(soft.splitlines()), 'lines')
    if test:
        d = open(DEF, encoding='latin-1').read()
        assert d.count('DEFINITION MODULE BMG;') == 1 and d.count('END BMG.') == 1
        d = d.replace('DEFINITION MODULE BMG;', 'DEFINITION MODULE BMGS;').replace('END BMG.', 'END BMGS.')
        open(os.path.join(out, 'BMGS.d'), 'w', encoding='latin-1').write(d)
        m = generate(src, vmclip) if vmclip else soft
        m = m.replace('IMPLEMENTATION MODULE BMG;', 'IMPLEMENTATION MODULE BMGS;').replace('END BMG.', 'END BMGS.')
        assert m.count('MODULE BMGS;') == 1 and m.count('END BMGS.') == 1
        open(os.path.join(out, 'BMGS.m'), 'w', encoding='latin-1').write(m)
        print('wrote BMGS.d and BMGS.m (the same library under another name, for the test)')

if __name__ == '__main__':
    main()
