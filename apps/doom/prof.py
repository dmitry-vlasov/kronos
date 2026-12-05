#!/usr/bin/env python3
"""prof.py DUMP [-s N] [-f FRAMES] [-n TOP] [DIR ...]

Reads a KRONOS_PROF dump of the Kronos VM (vm/int, VM.cpp: every executed
instruction counted by (F, PC)) and prints the instructions per procedure.

  F   = a module's code base; the dump carries the code bytes from F on, and
        the module is found by matching them against the .cod files in DIR
        (default: build/ and the C runtime in ../../toolchain/pcc/crts/build3);
  PC  = byte offset in that code; the first words of the code are the
        procedure table (entry offsets), procedure 0 = the module body, 1..n
        = the functions in the order of the module's .a (.fun/.vfn/.sfn).

-s N picks a section (default: all summed; SIGUSR1 starts a new one),
-f FRAMES prints instructions per frame too; -p MODULE.PROC lists the count at every PC
of one procedure (the entry's count = its calls).
"""
import sys, os, glob, struct, re, collections, argparse

ap = argparse.ArgumentParser()
ap.add_argument('dump')
ap.add_argument('dirs', nargs='*')
ap.add_argument('-s', type=int, default=None)
ap.add_argument('-f', type=int, default=0)
ap.add_argument('-n', type=int, default=40)
ap.add_argument('-p', default=None, help='MODULE.PROC: the count at every PC of that procedure')
a = ap.parse_args()
here = os.path.dirname(os.path.abspath(__file__))
dirs = a.dirs or [os.path.join(here, 'build'),
                  os.path.join(here, '..', '..', 'toolchain', 'pcc', 'crts', 'build3')]

# ---- the dump: S n / F f bytes / hex lines / "pc count" lines / E
secs = []
cur = None
with open(a.dump) as fh:
    lines = fh.read().split('\n')
i = 0
while i < len(lines):
    l = lines[i]; i += 1
    if l.startswith('S '):
        cur = {}; secs.append(cur)
    elif l.startswith('F '):
        _, f, nb = l.split(); f = int(f); nb = int(nb)
        hx = ''
        while len(hx) < 2 * nb:
            hx += lines[i].strip(); i += 1
        code = bytes.fromhex(hx[:2 * nb])
        cnt = {}
        while i < len(lines) and lines[i] and lines[i][0].isdigit():
            pc, c = lines[i].split(); cnt[int(pc)] = int(c); i += 1
        ent = cur.setdefault(f, {'code': code, 'cnt': collections.Counter()})
        ent['cnt'].update(cnt)
use = secs if a.s is None else [secs[a.s]]
mods = {}
for s in use:
    for f, e in s.items():
        m = mods.setdefault(f, {'code': e['code'], 'cnt': collections.Counter()})
        m['cnt'].update(e['cnt'])

# ---- the .cod files and their procedure names
cods = {}
for d in dirs:
    for p in glob.glob(os.path.join(d, '*.cod')):
        n = os.path.basename(p)[:-4]
        if n not in cods:
            cods[n] = (open(p, 'rb').read(), os.path.join(d, n + '.a'))

def names_of(apath):
    if not os.path.exists(apath):
        return None
    out = []
    for l in open(apath, errors='replace'):
        m = re.match(r'\s*\.(fun|vfn|sfn)\s+(\S+)', l)
        if m:
            out.append(m.group(2))
    return out

def identify(code):
    key = code[:64]
    best = None
    for n, (b, ap_) in cods.items():
        k = b.find(key)
        if k >= 0:
            # confirm on as much as both have
            m = 0
            while m < len(code) and k + m < len(b) and b[k + m] == code[m]:
                m += 1
            if best is None or m > best[2]:
                best = (n, ap_, m)
    return best

total = sum(sum(m['cnt'].values()) for m in mods.values())
rows = []           # (count, module, proc)
bymod = collections.Counter()
for f, m in mods.items():
    code, cnt = m['code'], m['cnt']
    idn = identify(code)
    mname = idn[0] if idn else 'F%d' % f
    names = names_of(idn[1]) if idn else None
    nproc = len(names) + 1 if names else 0
    if nproc:
        ent = list(struct.unpack('<%di' % nproc, code[:4 * nproc]))
        order = sorted(range(nproc), key=lambda j: ent[j])
        def proc_at(pc):
            best = None
            for j in order:
                if ent[j] <= pc:
                    best = j
            return best
        per = collections.Counter()
        for pc, c in cnt.items():
            j = proc_at(pc)
            per['(body)' if j == 0 else (names[j - 1] if j is not None else '?')] += c
        if a.p and a.p.split('.')[0] == mname and a.p.split('.')[1] in names:
            j0 = names.index(a.p.split('.')[1]) + 1
            print('-- %s: entry at PC %d' % (a.p, ent[j0]))
            for pc in sorted(pc for pc in cnt if proc_at(pc) == j0):
                print('  PC %5d (+%4d) %12d%s  %s' % (pc, pc - ent[j0], cnt[pc],
                      (' %9.0f/frame' % (cnt[pc] / a.f)) if a.f else '', code[pc:pc + 4].hex()))
    else:
        per = collections.Counter({'(all)': sum(cnt.values())})
    for p, c in per.items():
        rows.append((c, mname, p))
        bymod[mname] += c

fr = a.f
def fmt(c):
    s = '%14d %6.2f%%' % (c, 100.0 * c / total)
    if fr:
        s += ' %10.0f/frame' % (c / fr)
    return s

print('total %d instructions%s' % (total, (', %.0f per frame' % (total / fr)) if fr else ''))
print('\n-- by module')
for n, c in bymod.most_common(25):
    print(fmt(c), n)
print('\n-- by procedure (top %d)' % a.n)
for c, m, p in sorted(rows, reverse=True)[:a.n]:
    print(fmt(c), '%s.%s' % (m, p))
