#!/usr/bin/env python3
"""mk_ped.py OUTDIR -- the rest of ped's graphics-microcode CODE procedures in Modula-2
(2026-11-25), next to mk_vg.py's VG.m and Menu.m. The FPGA Kronos traps (TRAP 7) on
  EDh/ECh  BBP/BBU           Windows.m  (the mouse cursor: ped trapped at start-up as soon
                                         as the pointer moved)
  F9h 3    dch, EEh bblt, F9h 2 bbltg    SCRtty.m
  EEh bblt, F9h 2 bitmove, F9h 4 clp     pedVG.m
  F9h 0    in_rect                       pedChips.m
  F8h      CHKBX chk_box                 pedMacro.m, pedTopology.m, pedScreen.m (x2)
The routines are mk_vg.py's (same semantics as the VM's golden model), with the
drawing modes as numbers (0 rep, 1 or, 2 xor, 3 bic) so they need no module's constants.
CHKBX follows the 2.6 microcode (kr6main.mas :BOX_CHK): two segments {start,end}, each
word = x in bits 0-15, y in bits 16-31; TRUE iff the boxes overlap, both halves compared
unsigned (the VM's model shifts the wrong way and never compares y)."""
import os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mk_vg
P = mk_vg.P

H = mk_vg.HELPERS
def piece(start, end=None):
    i = H.index(start)
    j = H.index(end, i) if end else len(H)
    return H[i:j]
def nummodes(s):
    for a, b in (('|rep:', '|0:'), ('|or :', '|1:'), ('|xor:', '|2:'), ('|bic:', '|3:')):
        s = s.replace(a, b)
    return s

BASE = nummodes(piece('TYPE BSP', 'PROCEDURE bitmove('))            # lowm, lowmask, shl, shr, getbits
BITMOVE = nummodes(piece('PROCEDURE bitmove(', 'PROCEDURE in_rect('))
INRECT = piece('PROCEDURE in_rect(', 'PROCEDURE in_range0(')
BBPU = piece('PROCEDURE bbp(', 'PROCEDURE dch(')

def crlf(s):
    return s.replace('\r\n', '\n').replace('\n', '\r\n')

def src(name):
    return open(os.path.join(P, name + '.m'), encoding='latin-1').read()

def sub1(s, old_re, new, count=1):
    n = len(re.findall(old_re, s, flags=re.S))
    assert n == count, (old_re, n)
    return re.sub(old_re, lambda m: crlf(new), s, flags=re.S)

TAG = '(* SOFTWARE graphics for the FPGA Kronos: see mk_ped.py, 2026-11-25 *)\n'

CHKBOX = '''PROCEDURE chk_box(p1,p2: pSegment): BOOLEAN;   (* CHKBX F8h in Modula-2 *)
    PROCEDURE ge(a,b: INTEGER): BOOLEAN;           (* both 16-bit halves, unsigned *)
    BEGIN
      RETURN (INTEGER(BITSET(a)*{0..15}) >= INTEGER(BITSET(b)*{0..15})) &
             (INTEGER((BITSET(a)*{16..31})>>16) >= INTEGER((BITSET(b)*{16..31})>>16))
    END ge;
  BEGIN
    RETURN ge(p2^.end,p1^.start) & ge(p1^.end,p2^.start)
  END chk_box;'''

def windows():
    s = src('Windows')
    new = TAG + BASE + BBPU + '''PROCEDURE BBP(a: ADDRESS; x,s: INTEGER; v: BITSET);
BEGIN bbp(a,x,s,v) END BBP;
PROCEDURE BBU(a: ADDRESS; x,s: INTEGER): BITSET;
BEGIN RETURN bbu(a,x,s) END BBU;'''
    return sub1(s, r'PROCEDURE BBP\(a: ADDRESS; x,s: INTEGER; v: BITSET\); CODE 0EDh END BBP;\s*'
                   r'PROCEDURE BBU\(a: ADDRESS; x,s: INTEGER\): BITSET; CODE 0ECh END BBU;', new)

def scrtty():
    s = src('SCRtty')
    new = TAG + BASE + BITMOVE + '''PROCEDURE dch(mode: WORD; bmd: ADDRESS; x,y: INTEGER; font: ADDRESS; ch: WORD);
  VAR b: POINTER TO BMD; f: POINTER TO Font;
      m,w,h,i,x32: INTEGER;  wm,fl,fh,ml,mh,inv: BITSET;  L,F: ADDRESS;  p: BSP;
BEGIN
  b:=bmd; f:=font; m:=INTEGER(mode);
  w:=f^.w MOD 32;  h:=f^.h MOD 64;
  F:=f^.base+INTEGER(ch)*h;
  L:=b^.base+y*b^.wpl+x DIV 32;  x32:=x MOD 32;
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
    |0: p^:=(p^-ml)+fl
    |1: p^:=p^+fl
    |2: p^:=p^/fl
    |3: p^:=p^-fl
    ELSE
    END;
    IF x32#0 THEN
      p:=L+1;
      CASE m OF
      |0: p^:=(p^-mh)+fh
      |1: p^:=p^+fh
      |2: p^:=p^/fh
      |3: p^:=p^-fh
      ELSE
      END
    END;
    L:=L+b^.wpl;  F:=F+1
  END
END dch;

PROCEDURE bblt(to: ADDRESS;   to_ofs: INTEGER;
             from: ADDRESS; from_ofs: INTEGER; nobits: INTEGER);
BEGIN bitmove(0,to,to_ofs,from,from_ofs,nobits) END bblt;

PROCEDURE bbltg(mode: INTEGER;
                to: ADDRESS;   to_ofs: INTEGER;
              from: ADDRESS; from_ofs: INTEGER; nobits: INTEGER);
BEGIN bitmove(mode,to,to_ofs,from,from_ofs,nobits) END bbltg;'''
    return sub1(s, r'PROCEDURE dch\(mode: WORD;.*?CODE 0F9h 02h END bbltg;', new)

def pedvg():
    s = src('pedVG')
    new = TAG + BASE + BITMOVE + '''PROCEDURE bblt(t: ADDRESS; ot: INTEGER;
               f: ADDRESS; of,s: INTEGER);
BEGIN bitmove(0,t,ot,f,of,s) END bblt;'''
    s = sub1(s, r'PROCEDURE bblt\(t: ADDRESS; ot: INTEGER;.*?CODE 0F9h 02h END bitmove;', new)
    s3 = mk_vg.STEPPERS3
    clp = s3[s3.index('PROCEDURE half('):s3.index('PROCEDURE dln(')]
    clp = INRECT + clp
    clp = '\n'.join('  ' + l if l else l for l in clp.split('\n'))
    return sub1(s, r'PROCEDURE clp\(VAR clp_parm: CLP_PARM; w,h:INTEGER\): BOOLEAN;\s*CODE 0F9h 004h END clp;',
                '(* software clp, see mk_ped.py *)\n' + clp.strip())

def pedchips():
    s = src('pedChips')
    return sub1(s, r'PROCEDURE in_rect\(x,y,w,h: INTEGER\): BOOLEAN;\s*CODE 0F9h 00h END in_rect;',
                TAG + INRECT.strip())

def chk(name, count):
    s = src(name)
    return sub1(s, r'PROCEDURE chk_box\(p1,p2: pSegment\): BOOLEAN; CODE 0F8h END chk_box;', CHKBOX, count)

GEN = {'Windows': windows, 'SCRtty': scrtty, 'pedVG': pedvg, 'pedChips': pedchips,
       'pedMacro': lambda: chk('pedMacro', 1), 'pedTopology': lambda: chk('pedTopology', 1),
       'pedScreen': lambda: chk('pedScreen', 2)}

if __name__ == '__main__':
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    for n, f in GEN.items():
        s = f()
        assert not re.search(r'CODE\s+0(F8|F9|EC|ED|EE)h|CODE\s+(mcd|defCodes)\.bblt', s), n
        open(os.path.join(out, n + '.m'), 'w', encoding='latin-1', newline='').write(s)
    print('wrote', ' '.join(GEN))
