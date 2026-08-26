#!/usr/bin/env python3
"""Rewrite Metamath's pointer-punning idioms for the Kronos data model.

On Kronos `char*`/`void*` are byte addresses and every other `T*` is a word
address (byte/4); the compiler converts on every cast/assignment.  Metamath
stores nmbrString*/pntrString* values in pntrString (void*) arrays and
accesses the slots two ways: as values -- `(nmbrString *)(a[i])`, converted,
fine -- and as punned lvalues -- `*(nmbrString **)(&a[i])`, NOT converted,
so a stored byte address is read back as a word address (x4) or a punned
write is read back as a value (/4).  This script makes every punned access
go through a value conversion:

  nmbrLet((nmbrString **)(&E), V)      -> nmbrLetSlot(&(E), V)
  free_nmbrString(*(nmbrString **)(&E)) -> nmbrLetSlot(&(E), NULL_NMBRSTRING)
  *(nmbrString **)(&E)   (other uses)  -> ((nmbrString *)(E))
  (same for pntrString / pntrLet / free_pntrString)

nmbrLetSlot/pntrLetSlot (appended to mmdata.h/.c) copy the slot into a
properly typed temporary, call nmbrLet/pntrLet on that and store it back --
identical semantics on ordinary machines.  Sites it cannot rewrite (a punned
lvalue passed to some other function) are listed; usage:
  kronos_pun.py SRCDIR DSTDIR
"""
import os, re, sys, shutil

def balanced(s, i):
    """s[i] == '('; return index just past the matching ')'"""
    d = 0
    while i < len(s):
        if s[i] == '(': d += 1
        elif s[i] == ')':
            d -= 1
            if d == 0: return i + 1
        i += 1
    raise ValueError('unbalanced')

def rewrite(src, T, LET, FREE, SLOTFN, NULLV):
    pat = re.compile(r'\(' + T + r' \*\*\) *\(&')
    out = []; i = 0; left = []; nopun = []; suspicious = []
    while True:
        m = pat.search(src, i)
        if not m: out.append(src[i:]); break
        p_open = m.end() - 2            # the '(' before '&'
        p_close = balanced(src, p_open) # past ')'
        expr = src[m.end():p_close - 1] # E of (&E)
        chunk = src[i:m.start()]        # text since the previous pun
        out.append(chunk)
        # NOT a pun: (T **)(&(*name)) where name is declared `T **` (a pointer
        # to a word-pointer variable): the cast is a no-op, pass `name` itself
        dm = re.match(r'^\(\*(\w+)\)$', expr.strip())
        if dm and re.search(r'(?:nmbrString|pntrString)\s*\*\*\s*' + dm.group(1) + r'\b', src[:m.start()]):
            out.append(dm.group(1)); i = p_close; nopun.append(dm.group(1)); continue
        # every rewritten site must address a pntrString (void*) element
        base = re.split(r'[\[.\-)]', re.sub(r'^[(*\s]+', '', expr.strip()))[0].strip('(*& ')
        before_site = src[:m.start()]
        decl = None
        for dm2 in re.finditer(r'(pntrString_def|nmbrString_def)\(' + re.escape(base) + r'\)|((?:nmbrString|pntrString)\s*\*+)\s*' + re.escape(base) + r'\b', before_site):
            decl = dm2.group(0)
        if decl is None and base in ('g_ProofInProgress', 'proofStruct', 'outProofStruct', 'getStep', 'g_WrkProof'):
            decl = 'struct(pntrString * field)'
        if decl is None or 'nmbrString' in decl and 'def' in decl or (decl.startswith('nmbrString') and '**' not in decl):
            suspicious.append((base, decl, expr.replace('\n', ' ')[:40]))
        # form 1: LET( <pun> ,
        mm = re.search(LET + r'\(\s*$', chunk)
        if mm and src[p_close:p_close + 1] == ',':
            out[-1] = chunk[:mm.start()] + SLOTFN + '('
            out.append('&(' + expr + ')')
            i = p_close; continue
        # form 2: FREE(* <pun> )
        mm = re.search(FREE + r'\(\s*\*\s*$', chunk)
        if mm and src[p_close:p_close + 1] == ')':
            out[-1] = chunk[:mm.start()] + SLOTFN + '('
            out.append('&(' + expr + '), ' + NULLV)
            i = p_close; continue
        # form 3: * <pun>  used as a value
        mm = re.search(r'\*\s*$', chunk)
        if mm:
            out[-1] = chunk[:mm.start()]
            out.append('((' + T + ' *)(' + expr + '))')
            i = p_close; continue
        # form 4: FN(..., <pun>, ...) for FN in WRAP -- rename FN to FNSlot
        done = False
        for fn in WRAP:
            k = chunk.rfind(fn + '(')
            if k < 0: continue
            depth = chunk[k + len(fn) + 1:].count('(') - chunk[k + len(fn) + 1:].count(')')
            if depth == 0:  # the pun is a direct argument of this call
                out[-1] = chunk[:k] + fn + 'Slot' + chunk[k + len(fn):]
                out.append('&(' + expr + ')')
                i = p_close; done = True; break
        if done: continue
        left.append(src[max(0, m.start() - 60):p_close + 20].replace('\n', ' '))
        out.append(src[m.start():p_close]); i = p_close
    return ''.join(out), left, nopun, suspicious

# functions that take a punned `pntrString **` argument (mmpfas.c); a FNSlot
# wrapper is generated from the prototype in mmunif.h and appended to mmpfas.c
WRAP = ['unifyH', 'purgeStateVector']

def wrappers(hdr):
    import re as _re
    out = ''
    for fn in WRAP:
        m = _re.search(r'^([\w ]+?)\s*\b' + fn + r'\s*\(([^;]*?)\)\s*;', hdr, _re.M | _re.S)
        ret, args = m.group(1).strip(), ' '.join(m.group(2).split())
        names = [a.split()[-1].lstrip('*') for a in args.split(',')]
        argsS = args.replace('pntrString **', 'pntrString *SLOT_')
        call = ', '.join('&t' if 'pntrString **' in a else n for a, n in zip(args.split(','), names))
        slot = [n for a, n in zip(args.split(','), names) if 'pntrString **' in a][0]
        body = '  pntrString *t = (pntrString *)(*SLOT_%s);\n' % slot
        if ret == 'void':
            body += '  %s(%s);\n  *SLOT_%s = t;\n' % (fn, call, slot)
        else:
            body += '  %s r = %s(%s);\n  *SLOT_%s = t;\n  return r;\n' % (ret, fn, call, slot)
        out += '/* KRONOS port (kronos_pun.py): %s on a punned pntrString slot */\nstatic %s %sSlot(%s) {\n%s}\n' % (fn, ret, fn, argsS, body)
    return out

HELPERS_H = '''
/* KRONOS port (kronos_pun.py): punned slot access through a value cast */
void nmbrLetSlot(pntrString *slot, const nmbrString *source);
void pntrLetSlot(pntrString *slot, const pntrString *source);
'''
HELPERS_C = '''
/* KRONOS port (kronos_pun.py): see the script's comment */
void nmbrLetSlot(pntrString *slot, const nmbrString *source) {
  nmbrString *t = (nmbrString *)(*slot);
  nmbrLet(&t, source);
  *slot = t;
}
void pntrLetSlot(pntrString *slot, const pntrString *source) {
  pntrString *t = (pntrString *)(*slot);
  pntrLet(&t, source);
  *slot = t;
}
'''

def split_args(s):
    """top-level comma split of an argument list"""
    out, d, k = [], 0, 0
    for i, c in enumerate(s):
        if c in '([{': d += 1
        elif c in ')]}': d -= 1
        elif c == ',' and d == 0: out.append(s[k:i]); k = i + 1
    out.append(s[k:]); return out

def cast_variadic(src, FN, T):
    """nmbrCat(a, b, NULL) -> nmbrCat((T *)(a), (T *)(b), NULL): a variadic
    parameter carries no type, so a void* slot value passed through `...`
    reaches va_arg(ap, T *) UNCONVERTED on Kronos; the explicit cast converts
    and is a no-op wherever the argument already has type T *."""
    n = 0
    sites = [m.start() for m in re.finditer(r'\b' + FN + r'\(', src)]
    for st in reversed(sites):                      # inner calls first
        p_open = st + len(FN); p_close = balanced(src, p_open)
        args = split_args(src[p_open + 1:p_close - 1])
        if '...' in src[p_open:p_close] or 'const ' in src[p_open:p_close]: continue   # prototype / definition
        new = []
        for a in args:
            t = a.strip()
            if t in ('NULL', '0', '') or t.startswith('(' + T + ' *)'): new.append(a)
            else: new.append(a[:len(a) - len(a.lstrip())] + '(' + T + ' *)(' + t + ')'); n += 1
        src = src[:p_open + 1] + ','.join(new) + src[p_close - 1:]
    return src, n

def main():
    srcdir, dstdir = sys.argv[1], sys.argv[2]
    os.makedirs(dstdir, exist_ok=True)
    total = 0; leftovers = []
    for name in sorted(os.listdir(srcdir)):
        p = os.path.join(srcdir, name); q = os.path.join(dstdir, name)
        if not name.endswith(('.c', '.h')): shutil.copy(p, q); continue
        s = open(p).read(); orig = s
        s, l1, n1, s1 = rewrite(s, 'nmbrString', 'nmbrLet', 'free_nmbrString', 'nmbrLetSlot', 'NULL_NMBRSTRING')
        s, l2, n2, s2 = rewrite(s, 'pntrString', 'pntrLet', 'free_pntrString', 'pntrLetSlot', 'NULL_PNTRSTRING')
        for x in n1 + n2: print(f'  {name}: cast dropped (T ** variable, not a slot): {x}')
        for b, d, e in s1 + s2: print(f'  {name}: SUSPICIOUS site base={b} decl={d} expr={e}')
        s, c1 = cast_variadic(s, 'nmbrCat', 'nmbrString')
        s, c2 = cast_variadic(s, 'pntrCat', 'pntrString')
        if c1 + c2: print(f'  {name}: {c1 + c2} variadic arguments cast')
        n = orig.count('(nmbrString **)') + orig.count('(pntrString **)') - len(l1) - len(l2) - len(n1) - len(n2)
        total += n
        leftovers += [(name, x) for x in l1 + l2]
        if name == 'mmdata.h': s = s.rstrip('\n') + '\n' + HELPERS_H
        if name == 'mmdata.c': s = s.rstrip('\n') + '\n' + HELPERS_C
        if name == 'mmpfas.c':
            hdr = open(os.path.join(srcdir, 'mmunif.h')).read()
            k = s.rfind('#include'); k = s.index('\n', k) + 1
            s = s[:k] + '\n' + wrappers(hdr) + s[k:]
        open(q, 'w').write(s)
        if n: print(f'  {name}: {n} sites rewritten')
    print(f'{total} sites rewritten, {len(leftovers)} left for manual treatment')
    for name, x in leftovers: print(f'  LEFT {name}: ...{x}...')

if __name__ == '__main__': main()
