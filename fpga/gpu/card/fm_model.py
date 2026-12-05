#!/usr/bin/env python3
"""The FM synthesizer of gpu_fm.vhdl (GPU.md 8, music), as the spec it is
built to: an OPL-style engine of 18 two-operator channels (two OPL2 register
banks, OPL3's left/right bits), one sample a line (48,363 Hz).

  fm_model.py gen STIM [N SEED]   write a random stimulus for tb_fm (N samples)
  fm_model.py check STIM OUT      run the stimulus here and compare tb_fm's
                                  fm_out.txt sample by sample
  fm_model.py qgen STIM [SEED]    a stimulus for tb_fmq (the timed queue)
  fm_model.py qcheck STIM OUT CNT tb_fmq's writes (and counts) against the queue's
                                  rule: a write is made d lines after the one before
                                  it was made, or after it arrived in an empty queue

The stimulus: 'W addr data' (an FMW write: addr 9 bits, bank = bit 8),
'C val' (an FMCTL write: bits 7..0 volume, bit 8 clear), 'S n' (the
writes that follow happen before sample n), 'D addr gap' (a write to a
register the engine never reads, made WHILE it runs, gap clocks after the last: tests the CPU's
priority on the RAM's write port)."""
import math
import random
import sys

ATT, DEC, SUS, REL = 0, 1, 2, 3
MT = [1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30]
KSLROM = [0, 32, 40, 45, 48, 51, 53, 55, 56, 58, 59, 60, 61, 62, 63, 64]
OFFS = [0, 1, 2, 8, 9, 10, 16, 17, 18]
LOWPAT = [{1, 3, 5, 7}, {1, 3, 4, 5, 7}, {1, 2, 3, 5, 6, 7}, {1, 2, 3, 4, 5, 6, 7}]
HIPAT = [set(), {3, 7}, {1, 3, 5, 7}, {1, 2, 3, 5, 6, 7}]


def rnd(x):                       # = VHDL math_real round for positive x
    return int(math.floor(x + 0.5))


LOGSIN = [rnd(-math.log2(math.sin((i + 0.5) * math.pi / 512)) * 256) for i in range(256)]
EXP = [rnd((2 ** (i / 256) - 1) * 1024) for i in range(256)]


def eginc(rate, egc):
    if rate < 4:
        return 0
    rs, q = rate >> 2, rate & 3
    if rs < 12:
        sh = 11 - rs
        if egc & ((1 << sh) - 1):
            return 0
        return 1 if ((egc >> sh) & 7) in LOWPAT[q] else 0
    if rs == 15:
        return 8
    base = 1 << (rs - 12)
    return base * 2 if (egc & 7) in HIPAT[q] else base


def wave(ws, p, etot):
    idx = 255 - (p & 255) if p & 256 else p & 255
    if (ws == 1 and p & 512) or (ws == 3 and p & 256):
        return 0
    t = LOGSIN[idx] + (etot << 2)
    sh = t >> 8
    mag = 0 if sh >= 13 else (((EXP[255 - (t & 255)] | 1024) << 2) >> sh)
    return -mag if (ws == 0 and p & 512) else mag


def clamp(x, b):
    return max(-(1 << (b - 1)), min((1 << (b - 1)) - 1, x))


class FM:
    def __init__(s):
        s.reg = [0] * 512
        s.kon = [0] * 18
        s.trig = [0] * 18
        s.ph = [0] * 36
        s.att = [1023] * 36
        s.st = [REL] * 36
        s.fb = [[0, 0] for _ in range(18)]
        s.tmr = 0
        s.am_pos = 0
        s.vol = 64
        s.clr = True
        s.am_deep = s.vib_deep = s.nts = 0

    def write(s, a, d):
        lo = a & 255
        if a == 0x0BD:
            s.am_deep, s.vib_deep = (d >> 7) & 1, (d >> 6) & 1
        if a == 0x008:
            s.nts = (d >> 6) & 1
        if 0xB0 <= lo <= 0xB8:
            c = (a >> 8) * 9 + lo - 0xB0
            k = (d >> 5) & 1
            if k and not s.kon[c]:
                s.trig[c] = 1
            s.kon[c] = k
        if lo >= 0x20 and (lo >> 4) != 0xD:
            s.reg[a] = d

    def ctl(s, v):
        s.vol = v & 255
        if v & 256:
            s.clr = True

    def sample(s):
        trem = (s.am_pos if s.am_pos < 105 else 210 - s.am_pos) >> (2 if s.am_deep else 4)
        vibpos = (s.tmr >> 10) & 7
        egc = s.tmr
        accl = accr = 0
        for c in range(18):
            b, cc = c // 9, c % 9
            base = b * 256
            if s.clr:
                for k in (0, 1):
                    s.ph[2 * c + k], s.att[2 * c + k], s.st[2 * c + k] = 0, 1023, REL
                s.fb[c] = [0, 0]
                s.trig[c] = 0
                continue
            a0, b0, c0 = s.reg[base + 0xA0 + cc], s.reg[base + 0xB0 + cc], s.reg[base + 0xC0 + cc]
            trg, kon = s.trig[c], s.kon[c]
            s.trig[c] = 0
            fnum = a0 | ((b0 & 3) << 8)
            block = (b0 >> 2) & 7
            fbk, cnt, pl, pr = (c0 >> 1) & 7, c0 & 1, (c0 >> 4) & 1, (c0 >> 5) & 1
            mout = 0
            for k in (0, 1):
                o = base + OFFS[cc] + 3 * k
                opi = 2 * c + k
                r20, r40, r60, r80, re0 = (s.reg[o + x] for x in (0x20, 0x40, 0x60, 0x80, 0xE0))
                mult, ksr, egt, vib, am = r20 & 15, (r20 >> 4) & 1, (r20 >> 5) & 1, (r20 >> 6) & 1, r20 >> 7
                tl, kslv = r40 & 63, r40 >> 6
                ar, dr, sl, rr, ws = r60 >> 4, r60 & 15, r80 >> 4, r80 & 15, re0 & 3
                fn = fnum
                if vib:
                    r = (fnum >> 7) & 7
                    if vibpos & 3 == 0:
                        r = 0
                    elif vibpos & 1:
                        r >>= 1
                    if not s.vib_deep:
                        r >>= 1
                    if vibpos & 4:
                        r = -r
                    fn = fnum + r
                pinc = (((fn << block) >> 1) * MT[mult]) >> 1
                ksv = (block << 1) | ((fnum >> (8 if s.nts else 9)) & 1)
                rof = ksv if ksr else ksv >> 2

                def erate(R):
                    return 0 if R == 0 else min(63, 4 * R + rof)
                ph = 0 if trg else s.ph[opi]
                a, st = s.att[opi], s.st[opi]
                if trg:
                    st = ATT
                    if erate(ar) >= 62:
                        a = 0
                if not kon and st != REL:
                    st = REL
                if st == ATT and a == 0:
                    st = DEC
                sl10 = 0x3E0 if sl == 15 else sl << 5
                if st == DEC and a >= sl10:
                    st = SUS
                rate = erate({ATT: ar, DEC: dr, SUS: 0 if egt else rr, REL: rr}[st])
                inc = eginc(rate, egc)
                if st == ATT:
                    if rate < 62:
                        a -= ((a + 1) * inc + 15) >> 4
                else:
                    a = min(1023, a + inc)
                kslr = max(0, (KSLROM[fnum >> 6] << 2) - ((8 - block) << 5))
                ksl9 = 0 if kslv == 0 else kslr >> {1: 1, 2: 2, 3: 0}[kslv]
                tot9 = (tl << 2) + ksl9 + (trem if am else 0)
                etot = min(1023, a + (tot9 << 1))
                if k == 0:
                    f0, f1 = s.fb[c]
                    mod = 0 if fbk == 0 else (f0 + f1) >> (10 - fbk)
                else:
                    mod = 0 if cnt else mout >> 1
                out = wave(ws, ((ph >> 9) + mod) & 1023, etot)
                s.ph[opi], s.att[opi], s.st[opi] = (ph + pinc) & 0x7FFFF, a, st
                if k == 0:
                    mout = out
                    s.fb[c] = [out, s.fb[c][0]]
            ch = mout + out if cnt else out
            if pl:
                accl += ch
            if pr:
                accr += ch
        s.clr = False
        if s.tmr & 63 == 63:
            s.am_pos = (s.am_pos + 1) % 210
        s.tmr = (s.tmr + 1) & 0xFFFF
        return (clamp((clamp(accl, 18) * s.vol) >> 6, 16), clamp((clamp(accr, 18) * s.vol) >> 6, 16))


def gen(path, n, seed):
    rng = random.Random(seed)
    ev = {}                       # sample -> list of lines

    def at(t, line):
        ev.setdefault(t, []).append(line)
    # everything once, as a driver's init would
    for b in (0, 1):
        for r in list(range(0x20, 0x36)) + list(range(0x40, 0x56)) + list(range(0x60, 0x76)) + \
                list(range(0x80, 0x96)) + list(range(0xA0, 0xA9)) + list(range(0xB0, 0xB9)) + \
                list(range(0xC0, 0xC9)) + list(range(0xE0, 0xF6)):
            at(0, 'W %d %d' % (b * 256 + r, 0))
    at(0, 'W %d %d' % (0x001, 0x20))
    at(0, 'C 64')
    on = [False] * 18
    t = 1
    while t < n - 200:
        c = rng.randrange(18)
        b, cc = c // 9, c % 9
        base = b * 256
        r = rng.random()
        if r < 0.55 and not on[c]:
            for k in (0, 1):
                o = base + OFFS[cc] + 3 * k
                at(t, 'W %d %d' % (o + 0x20, rng.randrange(256)))
                tl = rng.randrange(64) if rng.random() < 0.3 else rng.randrange(16)
                at(t, 'W %d %d' % (o + 0x40, (rng.randrange(4) << 6) | tl))
                ar = rng.choice([15, 15, 14, 13, 12, 10, 8, 5, 2, 0])
                at(t, 'W %d %d' % (o + 0x60, (ar << 4) | rng.randrange(16)))
                at(t, 'W %d %d' % (o + 0x80, rng.randrange(256)))
                at(t, 'W %d %d' % (o + 0xE0, rng.randrange(256)))
            at(t, 'W %d %d' % (base + 0xC0 + cc, rng.randrange(256) | (0x30 if rng.random() < 0.7 else 0)))
            at(t, 'W %d %d' % (base + 0xA0 + cc, rng.randrange(256)))
            at(t, 'W %d %d' % (base + 0xB0 + cc, 0x20 | rng.randrange(32)))
            on[c] = True
        elif r < 0.8 and on[c]:
            fb = rng.randrange(32)                       # key off (pitch may change too)
            at(t, 'W %d %d' % (base + 0xB0 + cc, fb))
            on[c] = False
        elif r < 0.86:
            # retrigger inside one sample: off and on again
            at(t, 'W %d %d' % (base + 0xB0 + cc, 0))
            at(t, 'W %d %d' % (base + 0xB0 + cc, 0x20 | rng.randrange(32)))
            on[c] = True
        elif r < 0.9:
            at(t, 'W %d %d' % (base + 0xA0 + cc, rng.randrange(256)))      # a pitch bend
        elif r < 0.93:
            at(t, 'W %d %d' % (0x0BD, rng.randrange(4) << 6))
            at(t, 'W %d %d' % (0x008, rng.randrange(2) << 6))
        elif r < 0.96:
            # registers the engine keeps its state in: must not reach the RAM
            # (the feedback pair of a sounding channel, often)
            for _ in range(rng.randrange(1, 4)):
                lo = rng.choice(list(range(0x00, 0x20)) + list(range(0xD0, 0xE0)) + [0xD0 + cc] * 16)
                if not (b == 0 and lo in (0x01, 0x08)):
                    at(t, 'W %d %d' % (base + lo, rng.randrange(256)))
        else:
            at(t, 'C %d' % rng.choice([64, 100, 255, 30, 0, 64]))
        t += rng.choice([0, 1, 1, 2, 5, 20, 60, 200])
    for t in range(n):              # the CPU's writes while the engine runs, a third of the samples
        if rng.random() < 0.33:
            for _ in range(rng.randrange(4, 13)):
                at(t, 'D %d %d' % (rng.randrange(2) * 256 + rng.randrange(0xF6, 0x100), rng.randrange(1, 46)))
    at(n // 2, 'C %d' % (256 | 64))           # the clear, once
    with open(path, 'w') as f:
        for k in sorted(ev):
            f.write('S %d\n' % k)
            for line in ev[k]:
                f.write(line + '\n')
        f.write('S %d\n' % n)


def check(stim, out):
    fm = FM()
    want = []
    ev = {}
    k = n = 0
    for line in open(stim):
        p = line.split()
        if p[0] == 'S':
            k = n = int(p[1])
        else:
            ev.setdefault(k, []).append(p)
    for t in range(n):
        for p in ev.get(t, []):
            if p[0] == 'W':
                fm.write(int(p[1]), int(p[2]))
            elif p[0] == 'C':
                fm.ctl(int(p[1]))
        want.append(fm.sample())
    got = [tuple(map(int, l.split())) for l in open(out) if l.strip()]
    nz = sum(1 for w in want if w != (0, 0))
    peak = max(max(abs(a), abs(b)) for a, b in want)
    print('samples %d (tb %d), non-zero %d, peak %d' % (len(want), len(got), nz, peak))
    if len(got) < len(want):
        print('FAIL: the tb stopped early')
        return 1
    for i, (w, g) in enumerate(zip(want, got)):
        if w != g:
            print('FAIL: sample %d model %s tb %s' % (i, w, g))
            return 1
    print('PASS: every sample equals the model')
    return 0


def qgen(path, seed):
    rng = random.Random(seed)
    out = []
    t = 2
    for burst in range(60):
        out.append('G %d' % t)
        n = rng.choice([1, 3, 10, 25, 40])
        for i in range(n):
            d = rng.choice([0, 0, 0, 1, 2, 7, 30]) if i else rng.choice([0, 1, 3, 50])
            out.append('P %d %d %d' % (d, rng.randrange(512), rng.randrange(256)))
        out.append('Q')
        if rng.random() < 0.15:          # a flush in the middle of a burst's wait
            out.append('G %d' % (t + 2))
            out.append('F')
            out.append('Q')
            t += 3
        t += rng.choice([5, 40, 200, 600])
    out.append('G %d' % (t + 1200))
    out.append('Q')
    with open(path, 'w') as f:
        f.write('\n'.join(out) + '\n')


def qcheck(stim, out, cnt):
    # the model: entries in order; the head waits d lines from when it became
    # the head; it becomes the head when the one before it was made (or when it
    # arrived, in an empty queue); a flush drops everything not yet made
    q = []                      # [d, write, arrived(line)]
    made = []
    counts = []
    head_since = None
    line = 0
    for l in open(stim):
        p = l.split()
        if p[0] == 'G':
            target = int(p[1])
            while line < target:
                line += 1                       # a go: the head counts it
                while q and head_since is not None and line - head_since >= q[0][0]:
                    made.append((head_since + q[0][0], q[0][1]))
                    q.pop(0)
                    head_since = made[-1][0] if q else None
        elif p[0] == 'P':
            q.append([int(p[1]), int(p[2]) * 256 + int(p[3])])
            if head_since is None:
                head_since = line
                while q and line - head_since >= q[0][0]:      # d = 0: made at once
                    made.append((line, q[0][1]))
                    q.pop(0)
                    head_since = line if q else None
        elif p[0] == 'F':
            q = []
            head_since = None
        elif p[0] == 'Q':
            counts.append((line, len(q)))
    got = [tuple(map(int, l.split()[1:])) for l in open(out) if l.startswith('A')]
    gotc = [tuple(map(int, l.split())) for l in open(cnt)]
    print('queued writes made: model %d, tb %d; counts %d' % (len(made), len(got), len(gotc)))
    for i, (w, g) in enumerate(zip(made, got)):
        if w != g:
            print('FAIL: write %d model (line %d, %03X:%02X) tb (line %d, %03X:%02X)' %
                  (i, w[0], w[1] >> 8, w[1] & 255, g[0], g[1] >> 8, g[1] & 255))
            return 1
    if len(made) != len(got):
        print('FAIL: the counts of writes differ')
        return 1
    if counts != gotc:
        for w, g in zip(counts, gotc):
            if w != g:
                print('FAIL: count model %s tb %s' % (w, g))
                return 1
    print('PASS: every queued write made on its line')
    return 0


if __name__ == '__main__':
    if sys.argv[1] == 'qgen':
        qgen(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    elif sys.argv[1] == 'qcheck':
        sys.exit(qcheck(sys.argv[2], sys.argv[3], sys.argv[4]))
    elif sys.argv[1] == 'gen':
        gen(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 30000,
            int(sys.argv[4]) if len(sys.argv) > 4 else 1)
    else:
        sys.exit(check(sys.argv[2], sys.argv[3]))
