#!/usr/bin/env python3
"""mk_vg.py OUTDIR -- ped's VG.m and Menu.m with their graphics-microcode CODE
procedures replaced by Modula-2 (the FPGA Kronos has no bmg/bbp/bbu opcodes):
VG's bitmove (bmg 2), in_rect (bmg 0, the raw inclusive test), in_range0 (rchkz),
bbp/bbu (EDh/ECh), dch (bmg 3), ddt/dvl (bmg 1), crc (6), ARC (7), crf (9), trf (8),
clp (4), dln (5); Menu's BBP. The arc stepper is BMG.m's own dot-by-dot arc loop
as one step (the VM never had bmg 7). Same technique and helpers as
../bmg/mk_bmg.py; the rest of both modules is the 1989 original."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
P = os.path.abspath(os.path.join(HERE, '../../../../../excelsior/src/users/eugene/ped'))

HELPERS = r'''
(* --- the graphics microcode VG used, done in Modula-2 (2026-11-25; see ../bmg) --- *)
TYPE BSP = POINTER TO BITSET;
CONST                                                       (* lowm[n] = {0..n-1} *)
  lowm = ARRAY OF BITSET {
      {},
      {0..00}, {0..01}, {0..02}, {0..03}, {0..04}, {0..05}, {0..06}, {0..07},
      {0..08}, {0..09}, {0..10}, {0..11}, {0..12}, {0..13}, {0..14}, {0..15},
      {0..16}, {0..17}, {0..18}, {0..19}, {0..20}, {0..21}, {0..22}, {0..23},
      {0..24}, {0..25}, {0..26}, {0..27}, {0..28}, {0..29}, {0..30}, {0..31} };
(* a BITSET's << and >> ROTATE on the Kronos: these are the shifts *)
PROCEDURE lowmask(n: INTEGER): BITSET;
BEGIN
  IF n<=0 THEN RETURN {} END;  IF n>=32 THEN RETURN {0..31} END;  RETURN lowm[n]
END lowmask;
PROCEDURE shl(x: BITSET; n: INTEGER): BITSET;
BEGIN
  IF n<=0 THEN RETURN x END;  IF n>=32 THEN RETURN {} END;  RETURN (x<<n)-lowm[n]
END shl;
PROCEDURE shr(x: BITSET; n: INTEGER): BITSET;
BEGIN
  IF n<=0 THEN RETURN x END;  IF n>=32 THEN RETURN {} END;  RETURN (x>>n)*lowm[32-n]
END shr;
PROCEDURE getbits(a: ADDRESS; ofs,n: INTEGER): BITSET;
  VAR p: BSP; s: BITSET;
BEGIN
  p:=a;  s:=shr(p^,ofs);
  IF (ofs>0) & (ofs+n>32) THEN p:=a+1; s:=s+shl(p^,32-ofs) END;
  RETURN s*lowmask(n)
END getbits;
PROCEDURE bitmove(mode: INTEGER;
                    to: ADDRESS;   to_ofs: INTEGER;
                  from: ADDRESS; from_ofs: INTEGER; nobits: INTEGER);
  VAR d: BSP; n,db,sb: INTEGER; s,m: BITSET; da,sa: ADDRESS;
BEGIN
  IF nobits<=0 THEN RETURN END;
  da:=to+to_ofs DIV 32;  db:=to_ofs MOD 32;
  sa:=from+from_ofs DIV 32;  sb:=from_ofs MOD 32;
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
END bitmove;
PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;      (* the microcode's: inclusive bounds *)
BEGIN RETURN (x>=0) & (y>=0) & (x<=w) & (y<=h) END in_rect;
PROCEDURE in_range0(i,hi: INTEGER): BOOLEAN;
BEGIN RETURN (i>=0) & (i<=hi) END in_range0;
PROCEDURE check(i,lo,hi: INTEGER);
CODE 0C6h 0B1h END check;
PROCEDURE check0(i,hi: INTEGER);
CODE 0C7h 0B1h END check0;
PROCEDURE bbp(to: ADDRESS; ofs: INTEGER; size: INTEGER; val: WORD);
  VAR p: BSP; a: ADDRESS; o: INTEGER; m,v: BITSET;
BEGIN
  IF size<=0 THEN RETURN END;
  a:=to+ofs DIV 32;  o:=ofs MOD 32;
  m:=lowmask(size);  v:=BITSET(val)*m;
  p:=a;  p^:=(p^-shl(m,o))+shl(v,o);
  IF o+size>32 THEN p:=a+1; p^:=(p^-shr(m,32-o))+shr(v,32-o) END
END bbp;
PROCEDURE bbu(to: ADDRESS; ofs: INTEGER; size: INTEGER): BITSET;
BEGIN
  IF size<=0 THEN RETURN {} END;
  RETURN getbits(to+ofs DIV 32,ofs MOD 32,size)
END bbu;
PROCEDURE dch(m: INTEGER; VAR bmd: BMD; x,y: INTEGER; f: VF.Font; ch: CHAR);
  VAR w,h,i,x32: INTEGER;  wm,fl,fh,ml,mh,inv: BITSET;  L,F: ADDRESS;  p: BSP;
BEGIN
  w:=f^.w MOD 32;  h:=f^.h MOD 64;
  F:=f^.base+ORD(ch)*h;
  L:=bmd.base+y*bmd.wpl+x DIV 32;  x32:=x MOD 32;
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
    L:=L+bmd.wpl;  F:=F+1
  END
END dch;
'''

STEPPERS1 = r'''
PROCEDURE dvl(m: INTEGER; VAR bmd: BMD; x,y,len: INTEGER);
(* len bits down column x from row y; rep SETS the bit, as the microcode did *)
  VAR a: BSP;  b: BITSET;  i,wpl: INTEGER;
BEGIN
  IF (x<0) OR (x>=bmd.w) THEN RETURN END;
  a:=bmd.base+y*bmd.wpl+x DIV 32;  b:={x MOD 32};  wpl:=bmd.wpl;
  CASE m MOD 4 OF
  |rep,or: FOR i:=1 TO len DO a^:=a^+b; a:=ADDRESS(a)+wpl END
  |xor:    FOR i:=1 TO len DO a^:=a^/b; a:=ADDRESS(a)+wpl END
  |bic:    FOR i:=1 TO len DO a^:=a^-b; a:=ADDRESS(a)+wpl END
  ELSE
  END
END dvl;
PROCEDURE ddt(m: INTEGER; VAR bmd: BMD; x,y: INTEGER);
BEGIN dvl(m,bmd,x,y,1) END ddt;
'''
STEPPERS2 = r'''
PROCEDURE inside(VAR bmd: BMD; x,y: INTEGER): BOOLEAN;
BEGIN RETURN (x>=0) & (y>=0) & (x<bmd.w) & (y<bmd.h) END inside;
PROCEDURE crc(mode: INTEGER; VAR bmd: BMD; VAR context: CRC_CONTEXT;
              X,Y: INTEGER);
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
    IF inside(bmd,px,py) THEN dvl(mode,bmd,px,py,1) END
  END;
  INC(context.co,context.y);  INC(context.y);
  IF context.co>=context.x THEN DEC(context.co,context.x); DEC(context.x) END
END crc;
PROCEDURE ARC(mode:INTEGER; VAR bmd: BMD; VAR arc_parm: ARC_PARM);
(* one step of the arc: BMG.m's dot-by-dot arc loop body (the VM never had this one) *)
  PROCEDURE pt(px,py: INTEGER);
  BEGIN IF inside(bmd,px,py) THEN dvl(mode,bmd,px,py,1) END END pt;
BEGIN
  WITH arc_parm DO
    IF case THEN
      IF (+yx0<=+xy0) OR (+yx1>=+xy1) THEN pt(X+x,Y+y) END;
      IF (-xx0>=+yy0) OR (-xx1<=+yy1) THEN pt(X-y,Y+x) END;
      IF (+yx0>=+xy0) OR (+yx1<=+xy1) THEN pt(X-x,Y-y) END;
      IF (-xx0<=+yy0) OR (-xx1>=+yy1) THEN pt(X+y,Y-x) END;
      IF (y#x)&(y#0) THEN
        IF (+xx0<=+yy0) OR (+xx1>=+yy1) THEN pt(X+y,Y+x) END;
        IF (-yx0>=+xy0) OR (-yx1<=+xy1) THEN pt(X-x,Y+y) END;
        IF (+xx0>=+yy0) OR (+xx1<=+yy1) THEN pt(X-y,Y-x) END;
        IF (-yx0<=+xy0) OR (-yx1>=+xy1) THEN pt(X+x,Y-y) END
      END
    ELSE
      IF (+yx0<=+xy0) & (+yx1>=+xy1) THEN pt(X+x,Y+y) END;
      IF (-xx0>=+yy0) & (-xx1<=+yy1) THEN pt(X-y,Y+x) END;
      IF (+yx0>=+xy0) & (+yx1<=+xy1) THEN pt(X-x,Y-y) END;
      IF (-xx0<=+yy0) & (-xx1>=+yy1) THEN pt(X+y,Y-x) END;
      IF (y#x) & (y#0) THEN
        IF (+xx0<=+yy0) & (+xx1>=+yy1) THEN pt(X+y,Y+x) END;
        IF (-yx0>=+xy0) & (-yx1<=+xy1) THEN pt(X-x,Y+y) END;
        IF (+xx0>=+yy0) & (+xx1<=+yy1) THEN pt(X-y,Y-x) END;
        IF (-yx0<=+xy0) & (-yx1>=+xy1) THEN pt(X+x,Y-y) END
      END
    END;
    INC(co,y);   INC(y);
    INC(yx0,x0); INC(yy0,y0);
    INC(yx1,x1); INC(yy1,y1);
    IF co>=x THEN
      DEC(co,x);   DEC(x);
      DEC(xy0,y0); DEC(xx0,x0);
      DEC(xy1,y1); DEC(xx1,x1)
    END
  END
END ARC;
PROCEDURE crf(VAR crf_context: CRF_CONTEXT);
BEGIN
  WITH crf_context DO
    INC(co,y);  INC(y);  do:=FALSE;
    IF co>=x THEN DEC(co,x); xn:=x; DEC(x); yn:=y-1; do:=TRUE END
  END
END crf;
PROCEDURE trf(VAR context: TRF_CONTEXT);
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
END trf;
'''
STEPPERS3 = r'''
PROCEDURE half(v: INTEGER): INTEGER;          (* v/2 towards zero, as the reference's C does *)
BEGIN
  IF v<0 THEN RETURN -((-v) DIV 2) ELSE RETURN v DIV 2 END
END half;
PROCEDURE bisect(VAR x0,y0,x1,y1: INTEGER; w,h: INTEGER): BOOLEAN;
(* the microcode's clip of a line to 0..w x 0..h (inclusive) by bisection; FALSE = nothing left *)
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
PROCEDURE clp(VAR clp_parm: CLP_PARM; w,h:INTEGER): BOOLEAN;
(* the line (xa,ya)-(xb,yb) cut to the bitmap, left end first; the microcode took w,h and
   clipped to 0..w-1 x 0..h-1 *)
  VAR i: INTEGER;
BEGIN
  WITH clp_parm DO
    IF xb<xa THEN i:=xb; xb:=xa; xa:=i; i:=yb; yb:=ya; ya:=i END;
    RETURN bisect(xa,ya,xb,yb,w-1,h-1)
  END
END clp;
PROCEDURE dln(mode: INTEGER; VAR bmd: BMD; x,y,x1,y1: INTEGER);
(* a line in ROW coordinates, clipped to the bitmap; bit 0 of bmd.patt gates each dot and
   the pattern rotates (patt_line) *)
  VAR w,h,t: INTEGER;
  PROCEDURE pdot(x,y: INTEGER);
    VAR r: BITSET;
  BEGIN
    r:=bmd.patt;
    IF 0 IN r THEN dvl(mode,bmd,x,y,1); r:=shr(r,1)+{31} ELSE r:=shr(r,1) END;
    bmd.patt:=r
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
  w:=bmd.w;  h:=bmd.h;  mode:=mode MOD 4;
  IF x=x1 THEN
    IF y>y1 THEN t:=y; y:=y1; y1:=t END;
    IF y<0 THEN y:=0 END;  IF y1>=h THEN y1:=h-1 END;
    IF y<=y1 THEN dvl(mode,bmd,x,y,y1-y+1) END;
    RETURN
  END;
  IF y=y1 THEN
    IF (y<0) OR (y>=h) THEN RETURN END;
    IF x>x1 THEN t:=x; x:=x1; x1:=t END;
    IF x<0 THEN x:=0 END;  IF x1>=w THEN x1:=w-1 END;
    IF x<=x1 THEN bitmove(mode,bmd.base+y*bmd.wpl,x,SYSTEM.ADR(lnFF),x,x1-x+1) END;
    RETURN
  END;
  IF x1<x THEN t:=x; x:=x1; x1:=t; t:=y; y:=y1; y1:=t END;
  IF in_rect(x,y,w-1,h-1) & in_rect(x1,y1,w-1,h-1) THEN drawline(x,y,x1,y1)
  ELSIF bisect(x,y,x1,y1,w-1,h-1) THEN drawline(x,y,x1,y1)
  END
END dln;
'''

def gen_vg():
    s = open(P + '/VG.m', encoding='latin-1').read()
    i = s.index('PROCEDURE bitmove(')
    j = s.index('END dch;') + len('END dch;')
    s = s[:i] + HELPERS.lstrip('\n') + s[j:]
    def cut(start, endmark, repl):
        nonlocal s
        a = s.index(start); b = s.index(endmark, a) + len(endmark)
        s = s[:a] + repl.lstrip('\n').rstrip('\n') + s[b:]
    cut('PROCEDURE ddt(', 'END dvl;', STEPPERS1)
    cut('PROCEDURE crc(', 'END trf;', STEPPERS2)
    cut('PROCEDURE clp(', 'END dln;', STEPPERS3)
    old = 'IMPLEMENTATION MODULE VG;'
    assert s.count(old) == 1
    s = s.replace(old, old + ' (* SOFTWARE VG for the FPGA Kronos: see mk_vg.py *)')
    return s

def gen_menu():
    s = open(P + '/Menu.m', encoding='latin-1').read()
    old = 'PROCEDURE BBP(a: ADDRESS; x,s: INTEGER; v: BITSET); CODE 0EDh END BBP;'
    assert s.count(old) == 1
    new = '''PROCEDURE BBP(a: ADDRESS; x,s: INTEGER; v: BITSET);   (* bbp in Modula-2: no such opcode on the FPGA, 2026-11-25 *)
  VAR i: INTEGER; p: POINTER TO BITSET;
BEGIN
  FOR i:=0 TO s-1 DO
    p:=a+(x+i) DIV 32;
    IF i IN v THEN p^:=p^+{(x+i) MOD 32} ELSE p^:=p^-{(x+i) MOD 32} END
  END
END BBP;'''
    return s.replace(old, new)

if __name__ == '__main__':          # importable: ../games/mk_videogames.py reuses HELPERS, STEPPERS1
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    open(os.path.join(out, 'VG.m'), 'w', encoding='latin-1').write(gen_vg())
    open(os.path.join(out, 'Menu.m'), 'w', encoding='latin-1').write(gen_menu())
    print('wrote', out + '/VG.m', out + '/Menu.m')
