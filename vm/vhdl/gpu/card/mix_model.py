#!/usr/bin/env python3
"""The 8-voice mixer of gpu_aud (source 3), line by line, against tb_mix's
mix_out.txt: the same voices and memory pattern as tb_mix.vhdl, computed here
independently. The records before the first mix are the mixer's reset value
(0 0); from the first non-zero record on every line must match."""
import sys

def mbyte(a):
    return (a * 37 + (a // 256) * 11 + 5) % 256

# number, start, length, step, left, right, ctl (1 on, 3 loop) -- as tb_mix.vhdl
VOICES = [
    (0, 0x1000, 100, 0x3A5C, 90, 0, 1),
    (1, 0x2003, 200, 0x10000, 100, 200, 1),
    (2, 0x3001, 49, 0x18000, 128, 128, 3),
    (3, 0x4000, 1000, 0x8000, 100, 100, 1),
    (4, 0x5002, 333, 0x2B11, 60, 30, 1),
    (5, 0x6001, 91, 0xC000, 0, 255, 3),
    (6, 0x7000, 120, 0x3FFFF, 60, 10, 1),
    (7, 0x8000, 500, 0x50000, 77, 77, 1),
]
FIFO = []
for i in range(10):
    w = (i * 1000 + 500) % 65536 + 65536 * ((65536 - i * 700) % 65536)
    l, r = w & 0xFFFF, w >> 16
    FIFO.append((l - 65536 if l >= 32768 else l, r - 65536 if r >= 32768 else r))

def clamp(t):
    return max(-32768, min(32767, t))

def model(n):
    v = []
    for (_, start, ln, step, vl, vr, ctl) in VOICES:
        v.append(dict(start=start, end=start + ln, pos=start << 16, step=min(step, 0x3FFFF),
                      vl=vl, vr=vr, on=True, loop=ctl & 2 != 0))
    out = []
    held = (0, 0)
    for k in range(n):
        if k < len(FIFO):
            held = FIFO[k]
        al = ar = 0
        for x in v:
            if not x['on']:
                continue
            s = mbyte(x['pos'] >> 16) - 128
            al += s * x['vl']; ar += s * x['vr']
            nxt = x['pos'] + x['step']
            if (nxt >> 16) >= x['end']:
                if x['loop']:
                    nxt = (x['start'] << 16) | (nxt & 0xFFFF)
                else:
                    x['on'] = False
            x['pos'] = nxt
        out.append((clamp(al + held[0]), clamp(ar + held[1])))
    return out

recs = [l.split() for l in open(sys.argv[1] if len(sys.argv) > 1 else 'mix_out.txt')]
bad = sum(1 for r in recs if r == ['BAD'])
none = sum(1 for r in recs if r == ['NONE'])
recs = [tuple(map(int, r)) for r in recs if r not in (['BAD'], ['NONE'])]
i = 0
while i < len(recs) and recs[i] == (0, 0):
    i += 1
got = recs[i:]
exp = model(len(got))
miss = [(k, g, e) for k, (g, e) in enumerate(zip(got, exp)) if g != e]
clipped = sum(1 for e in exp if 32767 in e or -32768 in e)
print(f"records {len(recs)} (+{none} without audio, {bad} bad), leading zeros {i}, compared {len(got)}, clamped lines {clipped}")
if bad == 0 and not miss and len(got) >= 690:
    print("PASS: every line equals the model")
else:
    for m in miss[:10]:
        print("line %d: got %s, model %s" % m)
    print("FAIL: %d lines differ" % len(miss))
    sys.exit(1)
