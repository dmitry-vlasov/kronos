#!/usr/bin/env python3
"""render.py WRITES OUT.wav -- the card's FM synthesizer (the spec model,
vm/vhdl/gpu/card/fm_model.py) fed fmtest's register writes line by line:
what the 20K would send to the host, as a 48,363 Hz stereo WAV."""
import os
import struct
import sys
import wave
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../vhdl/gpu/card'))
import fm_model

ev = []
for l in open(sys.argv[1]):
    p = l.split()
    ev.append((int(p[0]), 'C', int(p[2])) if p[1] == 'C' else (int(p[0]), int(p[1]), int(p[2])))
n = ev[-1][0] + 1 if ev else 0
n = int(sys.argv[3]) if len(sys.argv) > 3 else n
fm = fm_model.FM()
out = bytearray()
k = 0
peak = clip = 0
for t in range(n):
    while k < len(ev) and ev[k][0] <= t:
        _, r, v = ev[k]
        if r == 'C':
            fm.ctl(v)
        else:
            fm.write(r, v)
        k += 1
    l, r = fm.sample()
    peak = max(peak, abs(l), abs(r))
    clip += (abs(l) >= 32767) + (abs(r) >= 32767)
    out += struct.pack('<hh', l, r)
w = wave.open(sys.argv[2], 'wb')
w.setnchannels(2)
w.setsampwidth(2)
w.setframerate(48363)
w.writeframes(bytes(out))
w.close()
print('%d samples (%.1f s), %d writes, peak %d, clipped %d' % (n, n / 48363, len(ev), peak, clip))
