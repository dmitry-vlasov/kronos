#!/usr/bin/env python3
"""perfsum2.py LOG [MHz] -- summarize DOOM's -perf output with BOTH banks
(direction 8 phase 0). The patched i_video.c prints, every N frames:

    P <frame> cycles rd wr busy rowmiss idle access     (bank 0, memory path)
    Q <frame> instr dstall istall mispred draw stall draws   (bank 1, CPU path)

Prints per-frame averages over the steady windows (the first window is
dropped: it holds the wipe and the view spawn) and the frame's split:
drawer cycles, instruction execute cycles, stall cycles by cause.
Counters are 32-bit and each window is cleared, so nothing wraps as long
as a window is under ~84 s at 51 MHz.
"""
import sys

mhz = float(sys.argv[2]) if len(sys.argv) > 2 else 51.0
P, Q = [], []
for ln in open(sys.argv[1], errors='replace'):
    w = ln.split()
    if len(w) == 9 and w[0] == 'P' and w[1].isdigit():
        P.append((int(w[1]), [int(x) for x in w[2:]]))
    if len(w) == 9 and w[0] == 'Q' and w[1].isdigit():
        Q.append((int(w[1]), [int(x) for x in w[2:]]))
if len(P) < 2 or len(Q) < 2:
    sys.exit('need at least two P and two Q windows (run with -perf N)')

def avg(rows, drop=1):
    rows = rows[drop:] if len(rows) > drop else rows
    nf = 0; tot = [0] * 7
    # frames per window = the frame-number step (every window is N frames)
    steps = [rows[i + 1][0] - rows[i][0] for i in range(len(rows) - 1)]
    n = steps[0] if steps else rows[0][0]
    for f, c in rows:
        nf += n
        for k in range(7):
            tot[k] += c[k]
    return [t / nf for t in tot], nf

p, nf = avg(P)
q, _ = avg(Q)
cyc, rd, wr, busy, rowm, idle, acc = p
instr, dst, ist, misp, draw, stall, draws = q
print('%d frames averaged; %.2f M cycles/frame = %.2f fps at %.1f MHz'
      % (nf, cyc / 1e6, mhz * 1e6 / cyc, mhz))
print('bank0: rd %.0f  wr %.0f  busy %.0f (%.1f%%)  rowmiss %.0f  idle %.0f  access %.0f'
      % (rd, wr, busy, 100 * busy / cyc, rowm, idle, acc))
print('bank1: instr %.0f  mispred %.0f' % (instr, misp))
print('  the frame: %.0f%% drawers (%.2f M, of it %.0f%% stalled)'
      % (100 * draw / cyc, draw / 1e6, 100 * draws / max(draw, 1)))
ocyc = cyc - draw          # outside the drawers
ostall = stall - draws
print('  outside:   %.2f M cycles, %.0f K instr -> %.2f cycles/instr'
      % (ocyc / 1e6, instr / 1e3, ocyc / max(instr, 1)))
print('  stalls:    D %.0f%%  I %.0f%%  other %.0f%%  (of the frame: %.1f%%)'
      % (100 * dst / max(stall, 1), 100 * ist / max(stall, 1),
         100 * (stall - dst - ist) / max(stall, 1), 100 * stall / cyc))
print('  execute:   %.2f M unstalled cycles -> %.2f per instr (drawers in)'
      % ((cyc - stall) / 1e6, (cyc - stall) / max(instr, 1)))
