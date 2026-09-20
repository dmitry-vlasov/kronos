#!/usr/bin/env python3
"""aopt -- peephole optimizer for Kronos pcc .a output (Tier-3 round 1).

Usage:  pcc file.i | aopt.py > file.a      (or: aopt.py < in.a > out.a)
        AOPT_STATS=1 to print per-rule counts on stderr.

Rules (all confined to label/branch/store-free straight-line windows):
  R1  a PURE unit (net stack +1, never dips into pre-window stack) repeated
      immediately -> second copy becomes `copt`
  R2  `slw N` immediately followed by `llw N` -> `copt` + `slw N`
      (likewise `sw X` + `lw X`)
  R3  `jump Mx` whose next code line is the label `Mx:` -> jump deleted
  R4  comparison op + `not` -> the inverted comparison (mx-style inversion)
  R5  `not` + `not` -> both deleted
  R6  `add` + `lsw 0` -> `lxw`  (indexed load in one hardware op)
  R8  `li 0` + `equ` -> `not`   (mx comp0: x==0 is boolean-ize)
  R9  `li 0` + add/sub/or/xor -> both deleted (identity)
  R10 strcpy-of-LITERAL intrinsic: `lsta Mx; shl2; <pure dst>; cx strcpy;
      drop` -> alignment-guarded inline block move + statically-known tail
      bytes (the literal's length and bytes come from its own .dat line).
      Falls back to the real call for misaligned destinations at runtime,
      and to no rewrite at all for any site that doesn't match exactly.
  R11 (ONLY with AOPT_WHOLEPROG=1 -- single-program builds, NEVER
      libraries): whole-program void elision.  A function is "void in
      fact" when it has at least one in-file call site, EVERY in-file
      `cx F` is immediately followed by `drop`, every `rtn` inside F is
      immediately preceded by `li 0`, and F's address is never taken
      (no lpc).  Then those li 0s and drops are deleted together.
      The >=1-call-site rule excludes main (called from _main elsewhere).
  R7  `add` + <pure value window> + `ssw 0` -> <window> + `sxw`
      (indexed store; the window must be pure and net +1 so the two
      address words stay untouched beneath it)

The pass iterates to a fixpoint (R1 catches triples on the second sweep).
Anything it does not fully understand it passes through untouched.
"""
import os
import sys

INVCMP = {'lss': 'geq', 'geq': 'lss', 'leq': 'gtr', 'gtr': 'leq',
          'equ': 'neq', 'neq': 'equ'}

# pure ops: (pops, pushes). Only these may appear inside an R1 window.
PURE = {
    'li': (0, 1), 'lib': (0, 1), 'liw': (0, 1),
    'lw': (0, 1), 'lla': (0, 1), 'lga': (0, 1), 'lsta': (0, 1), 'la': (0, 1),
    'llw': (0, 1),
    'lsw': (1, 1), 'lsa': (1, 1), 'lxb': (2, 1), 'lxw': (2, 1),
    'shl2': (1, 1), 'shr2': (1, 1), 'not': (1, 1), 'neg': (1, 1),
    'add': (2, 1), 'sub': (2, 1), 'mul': (2, 1), 'div': (2, 1),
    'and': (2, 1), 'or': (2, 1), 'xor': (2, 1), 'shl': (2, 1), 'shr': (2, 1),
}
MAXK = 6            # longest unit length tried for R1

def toks(line):
    """normalized token tuple of a code line (comments stripped), or None."""
    s = line.split(';', 1)[0].strip()
    if not s:
        return None
    return tuple(s.split())

def is_label(t):
    return t is not None and len(t) == 1 and t[0].endswith(':')

def is_directive(t):
    return t is not None and (t[0].startswith('.') or
                              (len(t) > 1 and t[1].startswith('.')))

def unit_ok(tt):
    """R1 window check: all pure, never consumes pre-window stack, nets +1."""
    net = 0
    for t in tt:
        op = t[0].lower()
        if op not in PURE:
            return False
        pops, pushes = PURE[op]
        if net < pops:          # would touch a value from before the window
            return False
        net += pushes - pops
    return net == 1

def decode_dat(s):
    """decode an .a .dat string body (between quotes): \\ooo octal escapes.
    Returns bytes, or None if an escape we don't understand appears."""
    out = bytearray()
    i = 0
    while i < len(s):
        c = s[i]
        if c == '\\':
            j = i + 1
            digits = ''
            while j < len(s) and len(digits) < 3 and s[j] in '01234567':
                digits += s[j]; j += 1
            if not digits:
                return None                 # unknown escape: refuse the site
            out.append(int(digits, 8) & 0xFF)
            i = j
        else:
            out.append(ord(c) & 0xFF)
            i += 1
    return bytes(out)

def strcpy_intrinsic(lines, stats):
    """R10: rewrite strcpy(dst, "literal") call sites into guarded inline
    block moves.  Pattern (T2 calling convention, statement context):
        lsta Mx / shl2 / <pure +1 dst window, <=4 lines> / cx strcpy / drop
    """
    T = [toks(l) for l in lines]
    # 1. literal table: label -> decoded bytes
    dats = {}
    for t in T:
        if t and len(t) >= 2 and t[1] == '.dat':
            # raw line: LABEL \t .dat \t "....."
            pass
    for idx, l in enumerate(lines):
        if '.dat' in l and '"' in l:
            # a single quote on the line = a string continued with
            # backslash-newline onto the next line (e.g. asm1.c's _main
            # template) -- the body is NOT on this line alone; refuse it
            # or we'd inline an empty copy.  Two quotes required.
            if l.rfind('"') <= l.find('"'):
                continue
            lab = l.split()[0]
            body = l[l.find('"') + 1:l.rfind('"')]
            b = decode_dat(body)
            if b is not None:
                dats[lab] = b
    # 2. fresh labels above anything present
    maxlab = 0
    for t in T:
        if t:
            for w in t:
                w2 = w.rstrip(':')
                if w2.startswith('M') and w2[1:].isdigit():
                    maxlab = max(maxlab, int(w2[1:]))
    nextlab = [max(maxlab + 1, 30000)]
    def newlab():
        nextlab[0] += 1
        return 'M%d' % nextlab[0]
    out = []
    i = 0
    n = len(lines)
    while i < n:
        t = T[i]
        # ---- memory-convention (default-ABI) shape, anchored at entr:
        #   entr K / lsta Mx / shl2 / <pure dst <=4> / store / li N /
        #   decs / cx strcpy / drop
        okm = (t and len(t) == 2 and t[0].lower() == 'entr'
               and i + 3 < n and T[i+1] is not None and len(T[i+1]) == 2
               and T[i+1][0].lower() == 'lsta' and T[i+1][1] in dats
               and T[i+2] is not None and len(T[i+2]) == 1
               and T[i+2][0].lower() == 'shl2')
        if okm:
            j = i + 3
            w = []
            hit = False
            while j < n and len(w) <= 4:
                tj = T[j]
                if tj is None:
                    break
                if tj == ('store',):
                    hit = (len(w) >= 1 and unit_ok(w)
                           and j + 4 < n
                           and T[j+1] is not None and len(T[j+1]) == 2
                           and T[j+1][0].lower() == 'li'
                           and T[j+2] == ('decs',)
                           and T[j+3] == ('cx', 'strcpy')
                           and T[j+4] == ('drop',))
                    break
                w.append(tj)
                j += 1
            if hit:
                lit = dats[T[i+1][1]]
                total = len(lit) + 1
                W = total // 4
                tail = [(W * 4 + k, (lit + b'\0')[W * 4 + k])
                        for k in range(total - W * 4)]
                dst = lines[i+3:i+3+len(w)]
                fast, end = newlab(), newlab()
                stats['R10'] += 1
                out.extend(dst)                 # guard copy of dst
                out.append('\tli\t3\n')
                out.append('\tand\n')
                out.append('\tjcnd\t%s\n' % fast)
                out.extend(lines[i:j+5])        # slow: the whole original site
                out.append('\tjump\t%s\n' % end)
                out.append('%s:\n' % fast)
                # `move` ALONE consumes the two word addresses below.  A
                # literal under 4 bytes has W == 0 and no `move`, so emitting
                # them would leave two words on the expression stack, and the
                # next `store` (SaveAStack) flushes the WHOLE stack into the
                # callee's frame -- shifting every argument by two slots.
                if W > 0:
                    out.extend(dst)
                    out.append(' shr2\n')
                    out.append(lines[i+1])      # lsta = src word address
                    out.append('\tli\t%d\n' % W)
                    out.append('\tmove\n')
                for off, val in tail:
                    out.append('\tli\t0\n')
                    out.extend(dst)
                    out.append('\tlsa\t%d\n' % off)
                    out.append('\tli\t%d\n' % val)
                    out.append('\tsxb\n')
                out.append('%s:\n' % end)
                i = j + 5
                continue
        # ---- E-stack (-f) shape:
        ok = (t and len(t) == 2 and t[0].lower() == 'lsta' and t[1] in dats
              and i + 2 < n and T[i+1] is not None and len(T[i+1]) == 1
              and T[i+1][0].lower() == 'shl2')
        if ok:
            # find the pure dst window then `cx strcpy` + `drop`
            j = i + 2
            w = []
            hit = False
            while j < n and len(w) <= 4:
                tj = T[j]
                if tj is None:
                    break
                if tj == ('cx', 'strcpy'):
                    hit = (len(w) >= 1 and unit_ok(w)
                           and j + 1 < n and T[j+1] == ('drop',))
                    break
                w.append(tj)
                j += 1
            if hit:
                lit = dats[t[1]]
                total = len(lit) + 1            # bytes incl. NUL
                W = total // 4                  # whole words to move
                tail = [(W * 4 + k, (lit + b'\0')[W * 4 + k])
                        for k in range(total - W * 4)]
                dst = lines[i+2:i+2+len(w)]     # original dst-expr text
                fast, end = newlab(), newlab()
                stats['R10'] += 1
                out.extend(dst)                 # guard copy of dst
                out.append('\tli\t3\n')
                out.append('\tand\n')
                out.append('\tjcnd\t%s\n' % fast)   # ==0 (false) -> fast
                out.append(lines[i])            # slow: the original call
                out.append(lines[i+1])
                out.extend(dst)
                out.append(' cx strcpy\n')
                out.append(' drop\n')
                out.append('\tjump\t%s\n' % end)
                out.append('%s:\n' % fast)
                if W > 0:                       # see the note on the shape above
                    out.extend(dst)             # dst again
                    out.append(' shr2\n')       # as a word address
                    out.append(lines[i])        # lsta = src word address
                    out.append('\tli\t%d\n' % W)
                    out.append('\tmove\n')
                for off, val in tail:           # statically-known tail bytes
                    out.append('\tli\t0\n')
                    out.extend(dst)
                    out.append('\tlsa\t%d\n' % off)
                    out.append('\tli\t%d\n' % val)
                    out.append('\tsxb\n')
                out.append('%s:\n' % end)
                i = j + 2                       # past cx strcpy + drop
                continue
        out.append(lines[i])
        i += 1
    return out

def wholeprog_void(lines, stats):
    """R11: delete matched li 0/rtn + call-site drops for functions that
    are void-in-fact across the whole file.  Opt-in (AOPT_WHOLEPROG=1)."""
    T = [toks(l) for l in lines]
    # function extents
    funcs = {}
    cur = None
    for i, t in enumerate(T):
        if t and len(t) >= 2 and t[0] in ('.fun', '.vfn'):
            cur = t[1]; funcs[cur] = [i, i]
        elif t and len(t) >= 2 and t[0] == '.end' and cur:
            funcs[cur][1] = i; cur = None
    # address-taken functions are ineligible
    lpc = set()
    for t in T:
        if t and 'lpc' in [w.lower() for w in t]:
            lpc.update(t[1:])
    # call sites: name -> (count, all_dropped)
    calls = {}
    for i, t in enumerate(T):
        if t and len(t) == 2 and t[0].lower() == 'cx':
            j = i + 1
            dropped = j < len(T) and T[j] == ('drop',)
            c = calls.setdefault(t[1], [0, True])
            c[0] += 1
            c[1] = c[1] and dropped
    elig = set()
    for f, (a, b) in funcs.items():
        if f in lpc or f not in calls or calls[f][0] < 1 or not calls[f][1]:
            continue
        rtns = [i for i in range(a, b) if T[i] == ('rtn',)]
        if not rtns:
            continue
        if all(i > a and T[i-1] == ('li', '0') for i in rtns):
            elig.add(f)
    if not elig:
        return lines
    out = []
    i = 0
    n = len(lines)
    fname = None
    for i in range(n):
        t = T[i]
        if t and len(t) >= 2 and t[0] in ('.fun', '.vfn'):
            fname = t[1]
        # delete li 0 immediately before rtn inside an eligible function
        if (fname in elig and t == ('li', '0')
                and i + 1 < n and T[i+1] == ('rtn',)):
            stats['R11'] += 1
            continue
        # delete drop immediately after cx <eligible>
        if (t == ('drop',) and i > 0 and T[i-1] is not None
                and len(T[i-1]) == 2 and T[i-1][0].lower() == 'cx'
                and T[i-1][1] in elig):
            continue
        out.append(lines[i])
    return out

def optimize(lines, stats):
    out = []
    # pre-tokenize; keep raw lines for faithful output
    T = [toks(l) for l in lines]
    i = 0
    n = len(lines)
    while i < n:
        t = T[i]
        # R3: jump-to-next
        if t and len(t) == 2 and t[0].lower() == 'jump':
            j = i + 1
            while j < n and T[j] is None:
                j += 1
            if j < n and is_label(T[j]) and T[j][0] == t[1] + ':':
                stats['R3'] += 1
                i += 1              # drop the jump, keep the label line
                continue
        # R8/R9: li 0 followed by equ -> not; by identity op -> both gone
        if t and len(t) == 2 and t[0].lower() == 'li' and t[1] == '0':
            j = i + 1
            if j < n and T[j] is not None and len(T[j]) == 1:
                op2 = T[j][0].lower()
                if op2 == 'equ':
                    stats['R8'] += 1
                    out.append('\tnot\n')
                    i += 2
                    continue
                if op2 in ('add', 'sub', 'or', 'xor'):
                    stats['R9'] += 1
                    i += 2
                    continue
        # R4/R5: comparison+not -> inverted comparison; not+not -> nothing
        if t and len(t) == 1:
            op = t[0].lower()
            j = i + 1
            if j < n and T[j] is not None and len(T[j]) == 1 \
                    and T[j][0].lower() == 'not':
                if op in INVCMP:
                    stats['R4'] += 1
                    out.append('\t%s\n' % INVCMP[op])
                    i += 2
                    continue
                if op == 'not':
                    stats['R5'] += 1
                    i += 2
                    continue
        # R6: add + lsw 0 -> lxw
        if t and t[0].lower() == 'add' and len(t) == 1:
            j = i + 1
            if j < n and T[j] is not None and len(T[j]) == 2 \
                    and T[j][0].lower() == 'lsw' and T[j][1] == '0':
                stats['R6'] += 1
                out.append('\tlxw\n')
                i += 2
                continue
            # R7: add + pure(+1) window + ssw 0 -> window + sxw
            done7 = False
            for k in range(1, 9):
                if j + k >= n:
                    break
                w = [T[x] for x in range(j, j + k)]
                if None in w:
                    break
                end = T[j + k]
                if end is not None and len(end) == 2 \
                        and end[0].lower() == 'ssw' and end[1] == '0' \
                        and unit_ok(w):
                    stats['R7'] += 1
                    for x in range(j, j + k):
                        out.append(lines[x])
                    out.append('\tsxw\n')
                    i = j + k + 1
                    done7 = True
                    break
                if not (w[-1] is not None and w[-1][0].lower() in PURE):
                    break
            if done7:
                continue
        # R2: store-then-reload
        if t and len(t) == 2 and t[0].lower() in ('slw', 'sw'):
            j = i + 1
            if j < n and T[j] is not None and len(T[j]) == 2:
                ld = {'slw': 'llw', 'sw': 'lw'}[t[0].lower()]
                if T[j][0].lower() == ld and T[j][1] == t[1]:
                    stats['R2'] += 1
                    out.append('\tcopt\n')
                    out.append(lines[i])    # the store
                    T[i] = None             # consumed
                    i += 2                  # skip the reload
                    continue
        # R1: repeated pure unit
        matched = False
        if t and t[0].lower() in PURE:
            for k in range(MAXK, 0, -1):
                if i + 2 * k > n:
                    continue
                w1 = [T[x] for x in range(i, i + k)]
                w2 = [T[x] for x in range(i + k, i + 2 * k)]
                if None in w1 or None in w2 or w1 != w2:
                    continue
                if not unit_ok(w1):
                    continue
                for x in range(i, i + k):   # keep the first copy
                    out.append(lines[x])
                out.append('\tcopt\n')      # replace the second copy
                stats['R1'] += 1
                i += 2 * k
                matched = True
                break
        if matched:
            continue
        out.append(lines[i])
        i += 1
    return out

def main():
    stats = {'R1': 0, 'R2': 0, 'R3': 0, 'R4': 0, 'R5': 0, 'R6': 0, 'R7': 0,
             'R8': 0, 'R9': 0, 'R10': 0, 'R11': 0}
    lines = sys.stdin.readlines()
    lines = strcpy_intrinsic(lines, stats)      # once, before the peepholes
    if os.environ.get('AOPT_WHOLEPROG'):
        lines = wholeprog_void(lines, stats)    # single-program builds only
    while True:
        before = len(lines)
        snapshot = dict(stats)
        lines = optimize(lines, stats)
        if stats == snapshot and len(lines) == before:
            break
    sys.stdout.writelines(lines)
    if os.environ.get('AOPT_STATS'):
        sys.stderr.write('aopt: R1(dup)=%d R2(st-ld)=%d R3(jmp)=%d '
                         'R4(cmp-not)=%d R5(notnot)=%d R6(lxw)=%d R7(sxw)=%d '
                         'R8(eq0)=%d R9(id0)=%d R10(strcpy-lit)=%d '
                         'R11(void)=%d\n'
                         % (stats['R1'], stats['R2'], stats['R3'],
                            stats['R4'], stats['R5'], stats['R6'], stats['R7'],
                            stats['R8'], stats['R9'], stats['R10'],
                            stats['R11']))

if __name__ == '__main__':
    main()
