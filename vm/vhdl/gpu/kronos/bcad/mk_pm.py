#!/usr/bin/env python3
"""mk_pm.py OUTDIR -- the world's window libraries with their Kronos 2.6 graphics-microcode
CODE procedures replaced by Modula-2 (2026-11-25), so bCAD (and anything else on pmWnd/pmPUP/
Fonts) runs on the FPGA Kronos, which traps on bmv 97h and bmg F9h:
  Fonts.m   bmv                          (font glyph extraction)
  pmWnd.m   bmv, in_rect (bmg 0)         (window bitmaps, clipping)
  pmPUP.m   dvl (bmg 1), bbltg (bmg 2), and _zoom's nested bitmove (bmv)
The routines are ../bmg/mk_bmg.py's (the same semantics, checked against the VM there),
renamed sw_* so they collide with nothing, drawing modes as numbers (0 rep 1 or 2 xor 3 bic)
and SYSTEM-qualified types. Sources: excelsior/src/sys/graph."""
import os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'bmg'))
import mk_bmg
G = os.path.abspath(os.path.join(HERE, '../../../../../excelsior/src/sys/graph'))

S = mk_bmg.SOFT
def piece(a, b):
    i = S.index(a); j = S.index(b, i) + len(b); return S[i:j] + '\n'
H = piece('TYPE BSP', 'END gbblt;') + piece('PROCEDURE bmv(', 'END bmv;')
for a, b in (('|rep:', '|0:'), ('|or :', '|1:'), ('|xor:', '|2:'), ('|bic:', '|3:'),
             ('maxW DIV 32', '4096 DIV 32'), ('<=maxW', '<=4096'), ('gbblt(rep,', 'gbblt(0,')):
    H = H.replace(a, b)
for n in ('BSP', 'lowm', 'lowmask', 'shl', 'shr', 'getbits', 'gbblt', 'bmv'):
    H = re.sub(r'\b%s\b' % n, 'sw_' + n, H)
H = re.sub(r'\bADDRESS\b', 'SYSTEM.ADDRESS', H)
H = re.sub(r'\bWORD\b', 'SYSTEM.WORD', H)
H = re.sub(r'(?<![.\w])ADR\(', 'SYSTEM.ADR(', H)
H = '(* --- the 2.6 graphics microcode in Modula-2 for the FPGA Kronos: see mk_pm.py --- *)\n' + H

def src(n): return open(os.path.join(G, n + '.m'), encoding='utf-8').read()
def sub(s, old, new):
    assert s.count(old) == 1, old; return s.replace(old, new)

def fonts():
    s = src('Fonts')
    s = sub(s, 'IMPORT  def: defFont;', 'IMPORT  SYSTEM;  IMPORT  def: defFont;')
    return sub(s, 'PROCEDURE bmv(t,tofs,f,fofs,bits: INTEGER); CODE cod.bmv END bmv;',
               H + 'PROCEDURE bmv(t,tofs,f,fofs,bits: INTEGER);\nBEGIN sw_bmv(t,tofs,f,fofs,bits) END bmv;')

def pmwnd():
    s = src('pmWnd')
    s = sub(s, 'PROCEDURE bmv(des,des_ofs,sou,sou_ofs,nobits: ADDRESS);\nCODE cod.bmv END bmv;',
            H + 'PROCEDURE bmv(des,des_ofs,sou,sou_ofs,nobits: ADDRESS);\n'
                'BEGIN sw_bmv(INTEGER(des),INTEGER(des_ofs),INTEGER(sou),INTEGER(sou_ofs),INTEGER(nobits)) END bmv;')
    i = s.index('PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;'); j = s.index('END in_rect;', i) + len('END in_rect;')
    return s[:i] + ('PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;   (* bmg inrect on w-1,h-1, as before *)\n'
                    'BEGIN RETURN NOT ((x<0) OR (y<0) OR (x>=w) OR (y>=h)) END in_rect;') + s[j:]

def pmpup():
    s = src('pmPUP')
    s = sub(s, 'PROCEDURE dvl(m: INTEGER; b: bmg.BITMAP; x,y,len: INTEGER);\nCODE cod.bmg cod.bmg_dvl END dvl;',
            H + '''PROCEDURE dvl(m: INTEGER; b: bmg.BITMAP; x,y,len: INTEGER);
(* len bits down column x from row y of the layer b^.BASE; rep sets, as the microcode did *)
  VAR a: sw_BSP;  s: BITSET;  i,wpl: INTEGER;
BEGIN
  IF (x<0) OR (x>=b^.W) THEN RETURN END;
  a:=SYSTEM.ADDRESS(b^.BASE)+y*b^.WPL+x DIV 32;  s:={x MOD 32};  wpl:=b^.WPL;
  CASE m MOD 4 OF
  |0,1: FOR i:=1 TO len DO a^:=a^+s; a:=SYSTEM.ADDRESS(a)+wpl END
  |2:   FOR i:=1 TO len DO a^:=a^/s; a:=SYSTEM.ADDRESS(a)+wpl END
  |3:   FOR i:=1 TO len DO a^:=a^-s; a:=SYSTEM.ADDRESS(a)+wpl END
  ELSE
  END
END dvl;''')
    s = sub(s, 'PROCEDURE bbltg(mode,des,des_ofs,sou,sou_ofs,nobits: INTEGER);\nCODE cod.bmg cod.bmg_bblt END bbltg;',
            'PROCEDURE bbltg(mode,des,des_ofs,sou,sou_ofs,nobits: INTEGER);\n'
            'BEGIN sw_gbblt(mode,des,des_ofs,sou,sou_ofs,nobits) END bbltg;')
    return sub(s, '    PROCEDURE bitmove(d,do,s,so,l: SYSTEM.ADDRESS); CODE cod.bmv END bitmove;',
               '    PROCEDURE bitmove(d,do,s,so,l: SYSTEM.ADDRESS);\n'
               '    BEGIN sw_bmv(INTEGER(d),INTEGER(do),INTEGER(s),INTEGER(so),INTEGER(l)) END bitmove;')

if __name__ == '__main__':
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    for n, f in (('Fonts', fonts), ('pmWnd', pmwnd), ('pmPUP', pmpup)):
        s = f()
        assert not re.search(r'cod\.bmv|cod\.bmg|cod\.bblt', s), n
        open(os.path.join(out, n + '.m'), 'w', encoding='utf-8').write(s)
    print('wrote Fonts.m pmWnd.m pmPUP.m')
