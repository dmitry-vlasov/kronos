#!/usr/bin/env python3
"""Burst-buffer effectiveness on a REAL Excelsior boot trace -- the phase-2 gate.

Costs are MEASURED in tb_psram_ctrl against the real RTL and the phase-1
hardware protocol, not estimated:

    read hit    2 CPU cycles =  74 ns
    read miss  16 CPU cycles = 592 ns
    write      10 CPU cycles = 370 ns
    OneChipBook SDRAM, any access          ~596 ns

So a read miss is merely level with the SDRAM this port must beat, and the
burst buffer is the entire margin. doc/DESIGN.md section 2.4.

Input: psram_trace.txt from trace_boot.sh -- "<word-address> R|W" per completed
access, tapped at the arbitrated Wishbone during a real boot with the
direct-mapped cache, disk DMA included.

This models POLICY so configurations can be swept in seconds;
tb_psram_replay.vhdl re-runs one configuration through the actual controller to
confirm the two agree. Believe the RTL if they ever differ.
"""
import sys, collections

# MEASURED per burst size in tb_psram_ctrl. They are NOT the same for both, and
# the first version of this script assumed they were -- which is what made 64 B
# look like a straight 1.27x win. A 64 B burst is 16 beats, not 8, so both a
# miss and a flush cost more; the higher hit rate has to pay for that.
#                 hit    miss   flush
COST = {8:  (111.0, 629.0, 370.0),
        16: (111.0, 703.0, 481.0)}
OCB_NS = 596.0


def as_built(trace, entries, wpb):
    """Read-allocate, write-through (the pre-phase-2 policy)."""
    HIT_NS, MISS_NS, WRITE_NS = COST[wpb]
    tags, victim, ns, hits = [], 0, 0.0, 0
    for addr, op in trace:
        tag = addr // wpb
        if op == 'W':
            ns += WRITE_NS                      # every store is its own burst
            continue
        if tag in tags:
            hits += 1; ns += HIT_NS
        else:
            ns += MISS_NS
            if len(tags) < entries:
                tags.append(tag)
            else:
                tags[victim] = tag; victim = (victim + 1) % entries
    return ns, hits


def write_combine(trace, entries, wpb):
    """Also absorb WRITES into the buffer, with per-word dirty bits, and flush a
    dirty entry as ONE masked burst on eviction. No fill read is needed because
    the flush masks off the words that were never written -- which is exactly
    what the controller already does for a single-word store, just batched.

    CAVEAT THAT MATTERS: this leans HARD on per-beat data_mask, which phase 1
    did not verify -- the mask was only ever exercised with every beat carrying
    the same value. The as-built policy needs it too, but write-combining makes
    it load-bearing for every store in the machine. Verify it on hardware before
    adopting this policy (psram_controller.vhdl header)."""
    HIT_NS, MISS_NS, WRITE_NS = COST[wpb]
    tags, dirty, victim, ns, hits = [], [], 0, 0.0, 0
    for addr, op in trace:
        tag = addr // wpb
        if tag in tags:
            hits += 1; ns += HIT_NS
            if op == 'W':
                dirty[tags.index(tag)] = True
            continue
        # miss: evict, flushing the victim if it holds unwritten stores
        if len(tags) < entries:
            tags.append(tag); dirty.append(op == 'W')
        else:
            if dirty[victim]:
                ns += WRITE_NS
            tags[victim] = tag; dirty[victim] = (op == 'W')
            victim = (victim + 1) % entries
        # A read must fetch the burst. A write need not -- the flush masks off
        # words never written -- but the CPU still waits for an ack, so charge
        # it the same as a hit rather than nothing.
        ns += MISS_NS if op == 'R' else HIT_NS
    ns += sum(WRITE_NS for d in dirty if d)
    return ns, hits


def summarise(name, trace):
    reads = sum(1 for _, op in trace if op == 'R')
    print(f"\n=== {name}: {len(trace):,} accesses "
          f"({reads/len(trace):.0%} reads, {1-reads/len(trace):.0%} writes) ===")
    base = len(trace) * OCB_NS
    print(f"{'policy':>14} {'burst':>6} {'ent':>4} {'hit':>7} {'ns/acc':>8} {'vs OCB':>8}")
    print("-" * 52)
    for label, fn in (("as-built", as_built), ("write-combine", write_combine)):
        for wpb in (8, 16):
            for ent in (2, 4, 8):
                ns, hits = fn(trace, ent, wpb)
                per = ns / len(trace)
                tag = "  <- built" if (label == "as-built" and wpb == 8 and ent == 2) else ""
                print(f"{label:>14} {wpb*4:>5}B {ent:>4} {hits/len(trace):>6.1%} "
                      f"{per:>7.0f} {base/ns:>7.2f}x{tag}")
        print()


def main(path):
    trace = []
    with open(path) as f:
        for line in f:
            p = line.split()
            if len(p) == 2:
                trace.append((int(p[0]), p[1]))
    if not trace:
        sys.exit("empty trace -- did trace_boot.sh finish?")

    same = sum(1 for i in range(1, len(trace))
               if trace[i][0] // 8 == trace[i-1][0] // 8)
    reps = collections.Counter(a // 8 for a, _ in trace)
    print(f"consecutive accesses in the same 32 B burst: {same/(len(trace)-1):.1%}")
    print(f"distinct 32 B bursts: {len(reps):,}   "
          f"mean accesses per burst: {len(trace)/len(reps):.2f}")

    summarise("whole trace", trace)
    # The boot splits into a disk-DMA image load (write-heavy) and actual
    # execution (read-heavy). They stress the buffer completely differently and
    # a single average hides that, so report the tail separately.
    q = len(trace) // 4
    if q > 100:
        summarise("first quarter (image load)", trace[:q])
        summarise("last quarter (execution)", trace[-q:])


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "psram_trace.txt")
