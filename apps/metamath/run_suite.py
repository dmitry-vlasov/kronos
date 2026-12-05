#!/usr/bin/env python3
"""Run metamath-exe's own test suite (tests/*.in vs tests/*.expected) in the
Kronos VM, one VM boot per test, the way tests/run_test.sh does it on a host:
  echo 'set scroll continuous' | cat - TEST.in | metamath TEST.mm
becomes  `metamath TEST.mm < TEST.cmd`  on the Excelsior shell.  The output
between the command echo and the next shell prompt is normalized exactly like
run_test.sh (drop the banner line and the final 'MM> EXIT', redact timings)
and compared with TEST.expected.  Needs a built apps/metamath/build (or $OUT).
  run_suite.py [TEST ...]         # default: every *.in
Env: MMSRC (metamath-exe/src), OUT (build dir with the 16 .cod), CLIBDIR.
"""
import os, re, sys, glob, subprocess, difflib
PH = os.path.abspath(os.path.join(os.path.dirname(__file__), '../../toolchain/pcc'))
MMSRC = os.environ.get('MMSRC', '/home/dmitry/dev/metamath-exe/src')
TESTS = os.path.abspath(os.path.join(MMSRC, '../tests'))
OUT = os.environ.get('OUT', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'build'))
CLIBDIR = os.environ.get('CLIBDIR', os.path.join(PH, 'crts/build3'))
VMD = os.path.join(PH, '../../vm/int/tools/vmdrive.py')
run = os.path.join(OUT, 'suite'); os.makedirs(run, exist_ok=True)
for f in glob.glob(run + '/*'): os.remove(f)
names = [os.path.basename(t)[:-3] for t in sorted(glob.glob(TESTS + '/*.in'))]
if len(sys.argv) > 1: names = [os.path.basename(a).replace('.in', '') for a in sys.argv[1:]]
dsk = os.path.join(OUT, 'suite.dsk')
def stage(t):
    """one volume per test: the OS cannot resolve names past ~64 directory entries"""
    for f in glob.glob(run + '/*'): os.remove(f)
    mms = {t + '.mm'}
    for f in list(mms):   # $[ included.mm $] references
        if os.path.exists(os.path.join(TESTS, f)):
            mms |= set(re.findall(r'\$\[\s*(\S+)\s*\$\]', open(os.path.join(TESTS, f), errors='replace').read()))
    mms |= set(re.findall(r'\b([\w-]+\.mm)\b', open(os.path.join(TESTS, t + '.in')).read()))
    for f in glob.glob(OUT + '/*.cod') + [os.path.join(TESTS, m) for m in mms if os.path.exists(os.path.join(TESTS, m))]:
        open(os.path.join(run, os.path.basename(f)), 'wb').write(open(f, 'rb').read())
    open(os.path.join(run, t + '.cmd'), 'w').write('set scroll continuous\n' + open(os.path.join(TESTS, t + '.in')).read())
    subprocess.run(['python3', os.path.join(PH, 'tests/ansi/mkvol.py'), '--clib', CLIBDIR, '--extra', run,
                    '--out', dsk, '--size-mb', '12'], check=True, stdout=subprocess.DEVNULL)
ESC = re.compile(r'\x1b\[[0-9;]*[A-Za-z]|\x1b[@]|\x0f')
def norm(lines): return [re.sub(r' +[0-9]+\.[0-9]+ s', ' x.xx s', l.rstrip()) for l in lines]
ok = fail = 0; failed = []
for t in names:
    src = open(os.path.join(TESTS, t + '.in')).read()
    ignore = '! run_test' in src
    mm = t + '.mm' if os.path.exists(os.path.join(TESTS, t + '.mm')) else ''
    cmd = 'metamath %s < %s.cmd' % (mm, t)
    log = os.path.join(OUT, 'suite_' + t + '.log')
    stage(t)
    subprocess.run(['python3', VMD], env=dict(os.environ, XD2=dsk, CMDS='cd /usr1/t;' + cmd, WAIT='240', LOG=log),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    raw = open(log, 'rb').read().decode('latin1')
    i = raw.find(cmd); j = re.search(r'\d\d:\d\d t>', raw[i + len(cmd):])
    seg = raw[i + len(cmd): i + len(cmd) + (j.start() if j else len(raw))]
    lines = ESC.sub('', seg).replace('\r', '').split('\n')
    lines = [l for l in lines]
    while lines and lines[0].strip() == '': lines.pop(0)   # pty echo newline(s)
    while lines and lines[-1].strip() == '': lines.pop()   # $(...) strips trailing newlines
    lines = lines[1:-1]                                    # head -n -1 | tail -n +2
    produced = norm(lines)
    open(os.path.join(OUT, 'suite_' + t + '.produced'), 'w').write('\n'.join(produced) + '\n')
    if ignore:
        print('%-26s ok (run_test, output ignored)' % t); ok += 1; continue
    exp = norm(open(os.path.join(TESTS, t + '.expected')).read().split('\n'))
    if exp and exp[-1] == '': exp.pop()   # only the final newline; a trailing blank line is significant
    if produced == exp: print('%-26s ok' % t); ok += 1
    else:
        fail += 1; failed.append(t)
        d = list(difflib.unified_diff(exp, produced, 'expected', 'kronos', lineterm='', n=1))
        print('%-26s FAIL (%d/%d lines differ)' % (t, sum(1 for l in d if l[:1] in '+-' and l[:3] not in ('+++', '---')), len(exp)))
        print('\n'.join('    ' + l for l in d[2:22]))
print('%d ok, %d failed%s' % (ok, fail, (': ' + ' '.join(failed)) if failed else ''))
