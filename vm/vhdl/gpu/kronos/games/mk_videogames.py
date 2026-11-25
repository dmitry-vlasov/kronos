#!/usr/bin/env python3
"""mk_videogames.py OUTDIR -- the games' videoGames.m (Leo 1988, the sprite and drawing layer
of xonix, lr and chess) with its graphics-microcode CODE procedures replaced by Modula-2:
bitmove, in_rect (also the nested one in `line`), in_range0, bbp, bbu, dch, ddt, dvl -- the
same replacements as ped's VG (../ped/mk_vg.py, whose HELPERS this reuses). videoGames'
BMD (w,h,wpl,base,pat) and FONT (w,h,base) have the fields those helpers use."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '../ped'))
import mk_vg
SRC = os.path.abspath(os.path.join(HERE, '../../../../../excelsior/src/users/misc/games/videoGames.m'))

def generate():
    s = open(SRC, encoding='latin-1').read()
    helpers = mk_vg.HELPERS.replace('f: VF.Font', 'f: FONT')
    i = s.index('PROCEDURE bitmove(')
    j = s.index('END dvl;') + len('END dvl;')
    s = s[:i] + helpers.lstrip('\n') + mk_vg.STEPPERS1 + s[j:]
    old = '  PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;\n  CODE 0F9h 00 END in_rect;'
    assert s.count(old) == 1, 'nested in_rect'
    s = s.replace(old, '  PROCEDURE in_rect(x,y,w,h: INTEGER): BOOLEAN;   (* the microcode\'s: inclusive *)\n'
                       '  BEGIN RETURN (x>=0) & (y>=0) & (x<=w) & (y<=h) END in_rect;')
    old = 'IMPLEMENTATION MODULE videoGames;'
    assert s.count(old) == 1
    s = s.replace(old, old + ' (* SOFTWARE videoGames for the FPGA Kronos: see mk_videogames.py *)')
    return s

if __name__ == '__main__':
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    s = generate()
    open(os.path.join(out, 'videoGames.m'), 'w', encoding='latin-1').write(s)
    left = [l for l in s.splitlines() if 'CODE' in l and ('0F9h' in l or 'bbp' in l or 'bbu' in l)]
    print('wrote', out + '/videoGames.m;', 'microcode left:', left)
