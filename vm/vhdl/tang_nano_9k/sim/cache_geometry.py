#!/usr/bin/env python3
"""What would a LONGER CACHE LINE actually buy on this board?

Feeds the REAL CPU-side access trace from a boot (cpu_stream_bypass.txt, made
by ab_cpu_stream.sh) through a model of the data cache AND the PSRAM burst
buffer behind it, and reports memory stall time per geometry. The point is to
decide whether a 4-word line is worth reopening DataCacheFM -- the file where
two vendors' worth of block-RAM hazards were finally beaten -- BEFORE writing
any RTL.

WHY THE ANSWER IS NOT OBVIOUS. On a conventional machine a 1-word line is
absurd and lengthening it is a clear win. Here the burst buffer already sits
between the cache and the PSRAM and already delivers 8 words per transaction,
measured at 87.46% hit rate on this very trace. So a longer cache line does not
introduce spatial locality -- it is already there -- it only moves the win one
level up: a burst-buffer hit (111 ns) becomes a cache hit (free), and 4 tag
lookups become 1.

Against that, a longer line costs:
  * a whole-line refill on every miss (4 words fetched where 1 was needed), and
  * fewer sets for the same RAM -- 128 sets instead of 512 -- which on a
    DIRECT-MAPPED cache means more conflict misses, the exact failure mode that
    `perf-variance-is-cache-conflicts` records as dominating this design.

Both effects are in the model, so the trace decides rather than intuition.

COSTS ARE MEASURED, not estimated (doc/DESIGN.md 2.4, tb_psram_ctrl):
    burst-buffer hit    111 ns      miss    629 ns      flush   370 ns
A cache hit costs no memory time at all, which is the whole point of it.

    ./cache_geometry.py [trace]
"""
import sys
from collections import namedtuple

HIT_NS, MISS_NS, FLUSH_NS = 111.0, 629.0, 370.0
BURST_WORDS = 8          # 32 B burst, the configuration on the board
BUF_ENTRIES = 2

Cfg = namedtuple('Cfg', 'name sets ways line sectored')


class BurstBuffer:
    """2-entry fully-associative burst buffer with write-combining, in front of
    the PSRAM -- the policy psram_controller implements."""

    def __init__(self):
        self.tags = []          # most-recently-used last
        self.dirty = set()
        self.ns = 0.0
        self.hits = self.misses = 0

    def _touch(self, tag, is_write):
        if tag in self.tags:
            self.tags.remove(tag)
            self.tags.append(tag)
            self.hits += 1
            self.ns += HIT_NS
        else:
            self.misses += 1
            self.ns += MISS_NS
            if len(self.tags) >= BUF_ENTRIES:
                victim = self.tags.pop(0)
                if victim in self.dirty:
                    self.dirty.discard(victim)
                    self.ns += FLUSH_NS
            self.tags.append(tag)
        if is_write:
            self.dirty.add(tag)

    def access(self, word_addr, is_write):
        self._touch(word_addr // BURST_WORDS, is_write)


class Cache:
    """Direct-mapped or set-associative, write-back, write-allocate, one shared
    cache for data and instruction refill -- the structure on the board."""

    def __init__(self, cfg):
        self.cfg = cfg
        # sets[index] = list of [tag, dirty] entries, most-recently-used last
        self.sets = [[] for _ in range(cfg.sets)]
        self.hits = self.misses = self.writebacks = 0

    def access(self, word_addr, is_write, buf):
        line = word_addr // self.cfg.line
        word = word_addr % self.cfg.line
        idx = line % self.cfg.sets
        tag = line // self.cfg.sets
        way = self.sets[idx]

        # Find the index first: removing from `way` while iterating over it
        # skips entries, which is invisible at 1 way and wrong at 2 -- it made
        # the 2-way rows insensitive to the trace, which is what exposed it.
        for i, e in enumerate(way):
            if e[0] == tag:
                if e[2] & (1 << word):      # this WORD is present
                    self.hits += 1
                    way.append(way.pop(i))
                    if is_write:
                        e[1] |= 1 << word
                    return                  # a hit costs no memory time
                # Tag matches but the word is absent -- only possible in a
                # sectored line. Fetch just this word (or absorb a store into
                # it); no eviction, the line is already ours.
                self.misses += 1
                if not is_write:
                    buf.access(word_addr, False)
                else:
                    e[1] |= 1 << word
                e[2] |= 1 << word
                way.append(way.pop(i))
                return
        self.misses += 1

        if len(way) >= self.cfg.ways:
            victim = way.pop(0)
            if victim[1]:                   # write back only the DIRTY words
                self.writebacks += 1
                base = (victim[0] * self.cfg.sets + idx) * self.cfg.line
                for w in range(self.cfg.line):
                    if victim[1] & (1 << w):
                        buf.access(base + w, True)

        # REFILL. A store miss on a ONE-WORD line needs no fetch at all: the
        # store covers the entire line, so there is nothing stale left in it.
        # That is what the hardware does today, and with this trace running 82%
        # writes it is a real advantage of the short line -- a longer line must
        # fetch the other words before it may call them valid (read for
        # ownership). Charging the 1-word case a fetch it never performs would
        # have made every longer line look better than it is.
        # SECTORED: per-word valid bits, so a store miss allocates only the
        # word it wrote and still needs no fetch, whatever the line length --
        # the property that makes the 1-word line so strong on this
        # write-heavy machine. A read miss still pulls the whole line, which
        # is where the spatial win would come from.
        if self.cfg.sectored:
            if is_write:
                way.append([tag, 1 << word, 1 << word])
            else:
                base = line * self.cfg.line
                for w in range(self.cfg.line):
                    buf.access(base + w, False)
                way.append([tag, 0, (1 << self.cfg.line) - 1])
            return

        if not (is_write and self.cfg.line == 1):
            base = line * self.cfg.line
            for w in range(self.cfg.line):
                buf.access(base + w, False)
        full = (1 << self.cfg.line) - 1
        way.append([tag, full if is_write else 0, full])


def run(cfg, trace):
    cache, buf = Cache(cfg), BurstBuffer()
    for addr, is_write in trace:
        cache.access(addr, is_write, buf)
    return cache, buf


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    path = args[0] if args else 'cpu_stream_bypass.txt'
    # --slice a:b keeps that fraction of the trace. It matters: the boot's
    # second half is memory_top() filling RAM and runs 92% WRITES, which is not
    # what ordinary code does. The first third, at ~50/50, is the booter
    # actually executing, and is the better proxy. Neither is dhrystone.
    lo, hi = 0.0, 1.0
    for a in sys.argv[1:]:
        if a.startswith('--slice'):
            lo, hi = (float(x) for x in a.split('=')[1].split(':'))
    trace = []
    for ln in open(path, errors='replace'):
        if ln[:2] == 'R ':
            trace.append((int(ln[2:10], 16), False))
        elif ln[:2] == 'W ':
            trace.append((int(ln[2:10], 16), True))
    trace = trace[int(lo * len(trace)):int(hi * len(trace))]
    print('trace: %s [%.2f:%.2f] -- %d accesses (%.0f%% reads)\n'
          % (path, lo, hi, len(trace),
             100.0 * sum(1 for _, w in trace if not w) / len(trace)))

    # 512 words of data either way, which is what the BSRAM already holds:
    # the geometry moves words between sets and line length, it does not ask
    # for more memory. 2-way is included only as a reference point -- it does
    # not fit on Gowin (9,414 logic units against 636).
    # All hold the same 512 words of data -- the geometry moves words between
    # sets and line length, it does not ask for more BSRAM.
    #
    # Set-associative rows are deliberately ABSENT: the 2-way cache does not
    # fit on Gowin anyway (9,414 logic units against 636), and this model's
    # eviction accounting for ways > 1 has not been validated, so publishing
    # those numbers would be worse than omitting them.
    cfgs = [Cfg('AS BUILT      512 sets x 1 word', 512, 1, 1, False),
            Cfg('              256 sets x 2 words', 256, 1, 2, False),
            Cfg('PROPOSED      128 sets x 4 words', 128, 1, 4, False),
            Cfg('               64 sets x 8 words', 64, 1, 8, False),
            Cfg('SECTORED      256 sets x 2 words', 256, 1, 2, True),
            Cfg('SECTORED      128 sets x 4 words', 128, 1, 4, True),
            Cfg('SECTORED       64 sets x 8 words', 64, 1, 8, True)]

    base = None
    print('%-38s %9s %8s %9s %9s' % ('geometry', 'miss%', 'buf hit%', 'mem ms', 'vs built'))
    for cfg in cfgs:
        c, b = run(cfg, trace)
        acc = c.hits + c.misses
        bacc = b.hits + b.misses
        ms = b.ns / 1e6
        if base is None:
            base = ms
        print('%-38s %8.2f%% %7.1f%% %9.1f %8.2fx'
              % (cfg.name, 100.0 * c.misses / acc,
                 100.0 * b.hits / bacc if bacc else 0.0, ms, base / ms))


if __name__ == '__main__':
    main()
