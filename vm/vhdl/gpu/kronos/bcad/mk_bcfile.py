#!/usr/bin/env python3
"""mk_bcfile.py OUTDIR -- bCAD's bcFile.m with its drawing reader cleaning the REALs it loads
(2026-11-25). The 1991 sample drawing tt.bdf stores every vertex as x, y and a JUNK third word
(the integer 702, FFFFFFFFh = a NaN): it was written by a 2D bCAD that kept no z. The VM's IEEE
arithmetic carries the NaN along silently; the FPGA microcode traps (42h real overflow) in
bcBase.extr at `z-0.01`. A word that is not a valid REAL -- exponent 255 (NaN, infinity) or
exponent 0 with a mantissa (an integer, a denormal) -- becomes 0.0 as it is read: vertices,
radii, sizes and the picture vectors. Source: excelsior/src/users/bCad/bcFile.m (unchanged)."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.abspath(os.path.join(HERE, '../../../../../excelsior/src/users/bCad/bcFile.m'))

HELP = '''PROCEDURE okr(VAR r: REAL);
(* 2026-11-25, mk_bcfile.py: a word that is not a valid REAL becomes 0.0 *)
  VAR b: BITSET;
BEGIN
  b:=BITSET(r);
  IF (b*{23..30}={23..30}) OR ((b*{23..30}={}) & (b*{0..22}#{})) THEN r:=0.0 END
END okr;

PROCEDURE okv(VAR v: def.VERTEX);
BEGIN okr(v[0]); okr(v[1]); okr(v[2]) END okv;

PROCEDURE okvpic(VAR p: def.VPICTURE);
  VAR i: INTEGER;
BEGIN FOR i:=0 TO HIGH(p) DO okv(p[i][0]); okv(p[i][1]) END END okvpic;

PROCEDURE okpic(VAR p: def.PICTURE);
  VAR i,j: INTEGER;
BEGIN FOR i:=0 TO HIGH(p) DO FOR j:=0 TO HIGH(p[i]) DO okv(p[i][j]) END END END okpic;

'''

EDITS = [
    ('PROCEDURE read_line(VAR new: def.Line);', HELP + 'PROCEDURE read_line(VAR new: def.Line);'),
    ('''    rd(ltyp);
    rd(color)
  END
END read_line;''', '''    rd(ltyp);
    rd(color);
    okv(xyz); okv(XYZ); okvpic(pict)
  END
END read_line;'''),
    ('''    read_pict(pict);
    rd(ltyp);
    rd(color)
  END
END read_circle;''', '''    read_pict(pict);
    rd(ltyp);
    rd(color);
    okv(centr); okr(r); okpic(pict)
  END
END read_circle;'''),
    ('''    read_pict(pict);
    rd(ltyp);
    rd(color)
  END
END read_arc;''', '''    read_pict(pict);
    rd(ltyp);
    rd(color);
    okv(xyz1); okv(xyz2); okv(xyz3); okpic(pict)
  END
END read_arc;'''),
    ('''    read_pict(pict);
    rd(ltyp);
    rd(color)
  END
END read_ellp;''', '''    read_pict(pict);
    rd(ltyp);
    rd(color);
    okv(centr); okr(a); okr(b); okr(angle); okpic(pict)
  END
END read_ellp;'''),
    ('''    rd(type);
    rd(ltyp);
    rd(color)
  END
END read_pline;''', '''    rd(type);
    rd(ltyp);
    rd(color);
    FOR h:=0 TO HIGH(body) DO okv(body[h]) END; okpic(pict)
  END
END read_pline;'''),
    ('''    rd(i);
    rd(color)
  END
END read_txt;''', '''    rd(i);
    rd(color);
    okvpic(pict); okv(xyz); okr(w); okr(h); okr(a); okr(i)
  END
END read_txt;'''),
]

if __name__ == '__main__':
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    s = open(SRC, encoding='utf-8').read()
    for old, new in EDITS:
        assert s.count(old) == 1, old[:60]
        s = s.replace(old, new)
    open(os.path.join(out, 'bcFile.m'), 'w', encoding='utf-8').write(s)
    print('wrote', os.path.join(out, 'bcFile.m'))
