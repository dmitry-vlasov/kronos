# Kronos on the Tang Nano 9K, reconsidered: 8 MB PSRAM as system memory

*Design study, 2026-07-27. Supersedes the "RAM wall" verdict in
`os-boot-and-platforms` for this board.*

## IT RUNS (2026-07-27)

    0d 0a 37 39 33 36 4b 42 20 6d 65 6d 6f 72 79 0d 0a
             "7936KB memory"

The real Excelsior booter, executing on a Tang Nano 9K out of the in-package
PSRAM, over the on-board USB-C serial console. **7936 KB is exact**:
`RAM_TOP = 0x1F0000` = 2,031,616 words x 4 B = 8,126,464 B = 7936 KB.

That one line validates most of this document at once:

* the CPU is executing real OS code;
* `memory_top()` wrote and read back the **whole 7.75 MB** through the burst
  buffer and write-combining -- a full-array integrity test, passed, by the OS
  itself rather than by a test bitstream;
* the out-of-range logic stopped the probe at exactly the right address, so the
  21-bit map and RAM_TOP (section 3) are right;
* the DL11 console works at the right baud.

**Caveat: this is with the CACHE TRULY BYPASSED** (`src/DataCacheFM_bypass.vhdl`
forces both `cache_en0/1` and `cache_hit0/1` low). With the cache in the path
the CPU never wrote a single byte, on hardware or in simulation. So the memory
system is sound and the cache is the remaining blocker -- which is a much
better position than it sounds, because everything underneath it is now proven
on silicon.

Progress stopped after this line, with `cpu_halted` set. **Superseded the next
day**: with the cache bug fixed the machine boots all the way to a shell — see
the section immediately below.

## 🎉 THE CACHED MACHINE BOOTS THE OS AND IS INTERACTIVE (2026-07-28)

On hardware, with `src/DataCacheFM_dm_fixed.vhdl` in the path:

```
7936KB memory
Loaded OK
"/dev/xd2" [ctool] mounted at "/usr1"
username: guest
00:04 /> ls
usr1/  usr/  tmp/  sys/  sym/  ref/  mnt3/  mnt2/  mnt1/  mnt/  lib/
ipr/   fnt/  etc/  doc/  dev/  def/  bin/   arch/  apps/  profile.@
```

The whole machine -- CPU, data cache, 8 MB PSRAM, SD disk, DL11 console --
running the real Excelsior OS on a GW1NR-9C, keyboard and all. The bypass build
never got past the first line.

**A footnote that cost two sessions: the "garbage console" was never the board.**
ModemManager re-probes the FT2232 whenever programming re-enumerates it, and it
reconfigures the port in the window between `stty` exiting and `cat` opening it.
The captures that resulted were sampled at exactly twice the board's rate --
recognisable because every byte has b0 = 0 with its bits in pairs (b1=b2, b3=b4,
b5=b6), which is what 2x oversampling produces and nothing else does. Use
`console.py`, which sets the line in the same process that reads it; it also
detects that signature and says so.

## PERFORMANCE: 8 KB CACHE CONFIRMED ON HARDWARE -- 19,867 dhrystones (2026-07-28)

Nine runs on the board, logged in as `sys`:

    19762  19762  19841  19841  19920  19920  19920  19920  19920
    mean 19,867   spread 0.8%

against **16,891** for the same board with the 2 KB cache -- **+17.6%**, and
**736 dhrystones/MHz** where the OneChipBook's best was 584. On a
direct-mapped cache, against its 2-way.

The 0.8% spread is worth as much as the mean. `perf-variance-is-cache-conflicts`
records the OneChipBook's direct-mapped cache swinging 29% run to run; this one
is flat, because the burst buffer absorbs the conflict misses that caused it.

**Benchmark under the SAME ACCOUNT.** `dry` gives 19,867 as `sys` and 14,925 as
`guest` on the identical bitstream -- a 25% difference from the environment, not
the hardware. Both baseline and result above are `sys`.

## 22,803 DHRYSTONES -- 30.857 MHz, THE CLOCK CEILING (2026-07-28)

| build | dhrystones | note |
|---|---:|---|
| 2 KB unified cache (the cache fix) | 16,891 | where the day started |
| 8 KB unified cache | 19,867 | +17.6%, all of it from cache size |
| 8 KB + 8 KB split I/D | 20,009 | +0.7% noise -- but it bought TIMING |
| split at 30.0 MHz | 22,255 | +11.2% |
| **split at 30.857 MHz** | **22,803** | **1.35x over the start** |

**739 dhrystones/MHz, 13.0 DMIPS.** n=10, spread 4.6%.

**30.857 MHz is the ceiling with this critical path.** 31.5 MHz was built and
MISSED -- 29.95 achieved against 31.50 required, the achieved figure actually
falling as the constraint rose, which is the placement sensitivity this design
shows at >90% CLS. And the reachable set has no rungs in between: the PLL phase
detector needs `FCLKIN/(IDIV+1) >= 3 MHz`, so from 27 MHz the steps are
**30.000, 30.375, 30.857, 31.5**.

So the clock lever is spent. Going further means shortening the path itself --
15 logic levels from the cache data RAM through `z_bus` into the address/ALU
chain -- which is CPU surgery, not a parameter.

Note the spread widened from 0.4% at 30.0 MHz to 4.6% here (22,026 low against
23,041 high). Worth watching: it may just be the OS's background work, or it
may be the first sign of running near the edge.

## 22,255 DHRYSTONES -- 30 MHz CPU CLOCK (2026-07-28)

The whole day's progression, every figure measured on the board as `sys`:

| build | dhrystones | note |
|---|---:|---|
| 2 KB unified cache (the cache fix) | 16,891 | where the day started |
| 8 KB unified cache | 19,867 | +17.6%, all of it from cache size |
| 8 KB + 8 KB split I/D | 20,009 | +0.7%, noise -- but it bought TIMING |
| **split at 30 MHz** | **22,255** | **+11.2%, and 1.32x over the start** |

**742 dhrystones/MHz**, against the OneChipBook's 584 -- and 12.7 DMIPS, on a
direct-mapped cache against its 2-way.

### How the clock became possible

The CPU used to run straight off the 27 MHz crystal. Raising it needed two
things: a critical path short enough, and a PLL output.

The split cache supplied the first, and this is its real payoff -- it closes at
29.32 MHz where the unified cache closed at 27.14, because single-ported arrays
take the collision and forwarding logic off the path. The dhrystone gain from
splitting was noise; the timing gain was the point.

The second PLL supplies the clock. **The reachable set is coarse and it is
worth writing down**: the phase detector needs `FCLKIN/(IDIV+1) >= 3 MHz`, so
with a 27 MHz input only `IDIV+1 <= 9` is legal, and the frequencies just above
27 are **30.000, 30.375, 30.857, 31.5, 32.4, 33.0, 33.75**. There is nothing in
between. 29.25 was tried first and rejected outright (`PA2078`, PFD 2.25 MHz).

30.0 MHz = 27 x 10/9, PFD 3.0 MHz, VCO 480 MHz. It closes at **30.56 MHz
achieved**, 16 logic levels.

`CLK_HZ` is a generic that `BAUD_DIV` and `TICK_DIV` both derive from, so the
console stayed at 57600 and the OS tick at 50 Hz with no other edit -- which is
exactly why that invariant was written into the top level in the first place.

### What is left

The next PLL step is 30.375 MHz (+1.25%), then 30.857 (+2.9%). The build has
0.56 MHz of margin at 30.0, so 30.375 is plausible and 30.857 probably is not
without shortening the path again. Beyond that the path itself has to change:
it is 16 logic levels from the cache data RAM through `z_bus` into the
address/ALU chain.

### SPLIT I/D CACHE: WORKS, and its value is TIMING not hit rate

Coherence needed BOTH directions, and the second one is what the first attempt
missed:

* **store into a line the instruction cache holds** -> write the store through
  to memory instead of absorbing it, invalidate the data line, and invalidate
  the instruction line only on the memory write's ACK;
* **fetch a line the data cache holds DIRTY** -> the instruction refill reads
  the data cache's tags and takes the word from `data_d` instead of memory. The
  ports were already free. This is the case the OS actually exercises: the
  booter stores the whole OS image long before any of it is fetched, so nothing
  snoops those stores -- there is nothing in the instruction cache yet to snoop
  against -- and without this the first fetch of new code reads stale memory.
  On hardware that was `Loaded OK` and then silence.

`sim/tb_datacache_dm.vhdl` now covers both orders, 13 checks, all passing. On
hardware it boots, mounts `/usr1`, and runs.

| | dhrystones | fit | clk_27mhz | logic levels |
|---|---:|---|---:|---:|
| unified 2048 | 19,867 (n=9) | 86% / 93% CLS | 27.14 | 16 |
| **split 2048 + 2048** | **20,009 (n=9)** | 87% / 91% CLS | **29.32** | **13** |

**+0.7% on dhrystone -- inside the noise.** The third memory-side change in a
row to measure as nothing, which settles the question: after the 8 KB cache,
memory stall is no longer a meaningful share of runtime. Modelled memory-stall
reductions stopped converting into speed some time ago.

**But it buys 8% of clock headroom**, by taking the collision and forwarding
logic off the critical path -- three logic levels. That is now the only lever
left with evidence behind it: the CPU domain closes at 29.32 MHz against a
27 MHz requirement, and CLK_HZ is a generic from which BAUD_DIV and TICK_DIV
both derive, so raising it is a contained change plus a PLL output.

### SPLIT I/D CACHE: first attempts (invalidate-only, then one-directional)

Second attempt, with coherence by **write-through on a snoop hit**: a store that
hits a line the instruction cache holds goes to memory instead of being
absorbed, its data line is invalidated, and the instruction line is invalidated
**on the memory write's ack** (invalidating earlier lets the fetch port refill
from memory that is not updated yet, reinstating the stale word).

Everything short of the real machine said yes:

| | result |
|---|---|
| `tb_datacache_dm`, 12 checks incl. coherence | **all pass** |
| boot simulation, CPU stream vs bypass | **no divergence**, prints `512KB memory` |
| fit | **84% logic, 89% CLS** (unified: 86% / 93%) |
| timing | **28.27 MHz, 12 logic levels** (unified: 27.14 MHz, 16) |

The split is *cheaper and faster to close* than the unified cache, because
single-ported arrays take the collision and forwarding logic off the critical
path -- four logic levels of it.

**On hardware it prints `7936KB memory`, `Loaded OK`, and stops.** Exactly when
the OS begins executing the code it has just loaded.

**The hole, and it is in the design not the code:** write-through-on-snoop-hit
only covers a store to a line the instruction cache ALREADY HOLDS. The booter
loads the OS image into memory long before any of it is fetched, so those
stores are absorbed into the write-back data cache and never snooped -- there is
nothing in the instruction cache to snoop against yet. When the CPU finally
jumps there, the instruction side misses, reads MEMORY, and gets the stale word
while the real one sits dirty in the data cache.

Note the simulation did not catch this: the testbench shrinks RAM to 512 KB, so
it never gets far enough into OS startup to execute freshly loaded code.

**Write-through data was measured and is not the answer**: 0.12x, eight times
WORSE than today, because 29% of accesses are stores and every one would go to
memory.

**What remains is an instruction refill that snoops the data cache.** The ports
for it are already free: in the split, `keys_d` port 1 and `data_d` port 1 are
both idle. On an instruction miss, check the data tags at that index and, if
the line is there and dirty, take the word from `data_d` instead of memory (or
force it out first). That is the next attempt.

### SPLIT I/D CACHE: first attempt, blocked by write-back coherence

The split itself is easy and it works. Everything in `DataCacheFM` is already
per-port -- `rd0_state`/`rd1_state`, the hit logic, the write enables -- only
the two RAM arrays were shared. Splitting is four arrays instead of two, plus a
snoop that clears an instruction line when the data side writes it. It compiles,
and every data-path test still passes.

**The modelled prize is large.** On the dhrystone trace a unified 2048-word
cache misses 3.36%; split 1024 + 1024 misses **0.05% on instructions and 0.04%
on data**, because today code and data evict each other. Same total BSRAM.

**Two design facts fell out of the measurement:**

* the snoop MUST compare tags. Invalidating by index alone, which needs no
  comparator, takes instruction misses from 0.05% to **3.12%** and throws the
  benefit away;
* it can afford to be slow -- only **13 invalidations fire in 16.7M accesses**.

**And then the coherence check failed, for a reason invalidation cannot fix.**
`sim/tb_datacache_dm.vhdl` now fetches a word, stores to that address, and
fetches again. On a split cache the second fetch returns the OLD value even
with the snoop working, because the data cache is **write-back**:

    data cache : CODE -> CAFEF00D, dirty
    memory     : CODE -> 11112222   (stale)
    instr cache: CODE -> (invalidated)

Invalidating only sends the next fetch to memory, which still holds the old
word. This matters because **this OS loads code as data** -- io2 hands words to
the CPU, which stores them and then executes them.

Closing it needs one of:

* **write through on a snoop hit** -- push that line to memory as well as
  invalidating, so the refill finds the new value. Cheapest, and the snoop is
  already rare enough that the cost is irrelevant;
* an instruction refill that snoops the data cache and takes dirty data from
  it -- correct but a second lookup port on the data tags;
* a coarse flush of both caches at a known code-loading point (a TLB or `base`
  write) -- cheap, but it rests on the OS always signalling, which has not been
  established.

The split is NOT in the build: the default generated cache is the verified
unified one. What survives is the coherence test, which passes on the unified
cache and will fail the moment a split one gets this wrong.

### The memory side is now exhausted -- 64 B bursts and 4 buffer entries buy NOTHING

Built, flashed, benchmarked, reverted:

| configuration | dhrystones | fit |
|---|---:|---|
| 32 B burst, 2 buffer entries | **19,867** (n=9) | 86% logic, 93% CLS |
| 64 B burst, 4 buffer entries | 19,920 (n=8) | 92% logic, 96% CLS |

+0.3%, inside the 0.8% spread of either set. The model predicted **2.12x** less
memory stall for that change; given that the cache change's modelled 1.60x
produced a measured +17.6%, it should have shown around +18%.

**Why the model was wrong**, as far as can be established: it gives the burst
buffer LRU replacement, and `psram_controller` implements ROUND ROBIN
(`victim <= cur_e + 1`). With 2 entries those coincide; with 4 they do not.
Re-running with round-robin drops the prediction to 1.73x -- which closes part
of the gap and not the rest, so something else in the controller is unmodelled
too.

**The standing lesson: trust the model for the CACHE, measure the BUFFER.** A
direct-mapped cache has no replacement policy to get wrong, which is exactly the
part hardware confirmed (+17.6%).

Reverted because the two perform identically and the simpler build costs 6% less
logic and 3% fewer CLS -- and CLS at 96% is what blocks a Gowin-friendly 2-way
cache and any attempt at a higher CPU clock. The 64 B IP stays in
`src/psram_ip2`; switching is three lines.

### Where the bottleneck now is

The cache result implies memory was ~40% of runtime before it and is ~29% after.
Two independent memory-side changes have now failed to move the needle, so the
remaining time is the CPU: 27 MHz, closing with 0.5% margin, on a critical path
that runs from the cache data RAM output through `z_bus` into the address/ALU
chain at 16 logic levels. Going faster means shortening that path, not feeding
it better.

## PERFORMANCE: WHAT THE BENCHMARK ACTUALLY WANTS (2026-07-28)

`dry` on hardware: **16,891 dhrystones/s at 27 MHz = 626/MHz**, against the
OneChipBook's best of 15,060 at 25.77 MHz = 584/MHz. Faster in absolute terms
and ~7% better per clock, on a DIRECT-MAPPED cache against its 2-way.

### First, the trace we had was the wrong trace

Every cache decision here was being made against a BOOT trace, and a boot
streams once through 512 KB: 131,083 distinct words, touched and never reused.
Its misses are capacity misses, so modelling an 8x larger cache on it moved the
miss rate by **0.00%**. It could not answer the question at all.

`vm/int/trace_dry.py` fixes that: the VM now records memory accesses into a
ring buffer (`KRONOS_MEMTRACE`) and dumps the last N when stopped, so a run
that boots, logs in, runs `dry` and quits leaves the BENCHMARK in the ring.
16.7M accesses of dhrystone look nothing like the boot:

| | boot | dhrystone |
|---|---|---|
| distinct words | 131,083 (512 KB) | **3,306 (12.9 KB)** |
| reuse | streamed once | heavy |
| mix | 82% writes | 41% read / 29% write / 30% fetch |

### And then the answer changes completely

Modelled against the dhrystone trace, with the MEASURED burst-buffer costs:

| configuration | miss % | memory stall | vs built |
|---|---:|---:|---:|
| **as built** 512 words (2 KB) | 14.78% | 1272 ms | 1.00x |
| 2048 words (8 KB) | 9.96% | 794 ms | **1.60x** |
| 4096 words (16 KB) | 9.94% | 791 ms | 1.61x |
| 512 words, 4-word line | 6.87% | 1412 ms | 0.90x |
| 2048 words + 64 B bursts + 4 buffer entries | 9.96% | 375 ms | **3.40x** |

**Cache size is the lever, not line length.** 2048 words is the sweet spot;
4096 adds 0.3% and is unusable anyway, because the index must stay strictly
inside the 12-bit page offset or `va_df` becomes a null range and the
virtually-indexed/physically-tagged scheme loses its no-aliasing property.

**Longer lines lose on BOTH workloads** -- the boot trace and dhrystone, which
are opposites. On this machine the burst buffer already supplies spatial
locality (90.6% hit), so a longer line only promotes a 111 ns buffer hit to a
free cache hit, while costing a whole-line refill on every miss.

### Done, and awaiting hardware

* cache **512 -> 2048 words** (`cache_hash_bits` 9 -> 11, generated). The cache
  RAMs had NO generic map and so took BlockRam's default depth of 2**9 --
  widening the index without widening them would have aliased silently.
* burst buffer **2 -> 4 entries**. `BRAM_AW` and `slot()` had the old depth
  hardcoded; both now derive from `BUF_ENTRIES`.
* fit: 88% logic, 94% CLS, 66% BSRAM. The slow build closes comfortably
  (27 MHz domain 29.04, `ps_clk` 73.63 against 60.0); the **fast build now
  misses `ps_clk` by 0.6%** (82.45 against 82.93), so flash
  `kronos9k_fixed_slow.fs` for this experiment.

### Not done: 64-byte bursts

Worth ~1.2x on its own and part of the 3.4x above, but `burst_num` is baked
into the ENCRYPTED IP at generation time -- the wrapper does not even reference
`psram_param.v`. It needs the Gowin IDE's IP Core Generator with
`BURST_MODE=64` in `psram_memory_interface_hs_2ch.ipc`, then `WORDS_BURST => 16`
in the top level.

## THE CACHE BUG, FOUND (2026-07-28)

**The cache corrupted memory, the mechanism is understood, and the fix is
`src/DataCacheFM_dm_fixed.vhdl` — now CONFIRMED ON HARDWARE (see above).**
Everything in this section is how it was found, in simulation.

### What was actually wrong with the observation

Two things had to be corrected before any of this was visible.

* **"Silent in simulation" was never evidence.** The booter prints its first
  line only after `memory_top()` has written and read back all of RAM, and at
  27 MHz sizing 7.75 MB takes about **2.4 simulated seconds** — days of GHDL.
  Every run so far stopped at 400–1200 ms, so *silence is what a healthy run
  looks like too*, in both configurations. `RAM_TOP_BLK` is now a generic and
  the testbench sizes 512 KB, which reaches the first console line in 63 ms —
  and the bypassed machine duly prints `512KB memory` there.
* **The simulation was spending its time printing.** `5.0/cpu/KronosTypes.vhdl`
  ships `trace := true`, which arms the `print_trace` processes; they produced
  17 MB of formatted hex in three minutes, and every run threw it away through
  a `grep` having already paid for it. The A/B script now compiles a copy with
  the constant flipped.

### The measurement that found it

`sim/ab_cpu_stream.sh` runs the cached and the truly-bypassed machine
concurrently and taps **port 0 of the cache** — one line per pipeline advance,
`R addr` / `D value` / `W addr value`. That stream is architecturally
determined: it depends on the program and on the values the CPU sees, not on
how long an access takes. So the two must be identical until the cache returns
something wrong, and the first differing line *is* the failure — no capture
window, no LEDs, no UART decode in the loop.

They agree for **196,655 events**, and then:

```
    196655  bypass: R 000001BB      cached: R 000001BB
    196656  bypass: D 000000A0      cached: D 00000000     <-- wrong value
```

The surrounding traffic is a block copy: read `0x1B8`, write `0x101B8`, read
`0x1B9`, write `0x101B9`… Source and destination differ by `0x10000`, and the
index is the low 9 bits, so **every** source word collides with its destination
word in the same set. The copy evicts on every single word, which is why this
pattern finds the bug so reliably.

### The mechanism

The 5.0 cache writes a store's data into `cache_data` in the cycle the CPU
presents it:

```vhdl
we0dat <= we0 or (a0_write and not stall);
```

That is one cycle **before** the tag comparison, which happens in state `CACHE`.
So the resident line's data is destroyed before the FSM knows whether the store
hit it. If the victim was dirty, the write-back that follows reads a line whose
data is already the new store's, and sends the **wrong data to the right
address** — corrupting a word the program never wrote. In the boot trace that
word is the *source* of the copy, which is why it later reads back as 0.

`sim/tb_datacache_dm.vhdl` isolates it in 940 ns:

```
store SRC = 5555AAAA        (hit, absorbed, line now dirty)
store DST = 12345678        (same set, different tag -> evicts SRC)
-> write-back: adr = 000001BB  dat = 12345678     <-- SRC clobbered
```

This is the same defect class the OneChipBook hit and fixed by rewriting its
cache around a `MARK` state (§4b explains why the 9K cannot inherit that file:
9,414 logic units on Gowin against 636).

### The fix

Absorb the store only once the outcome is known — hit, or clean victim, or
after the dirty victim has been flushed — and take the data from `d0_in1`, the
latched copy, since the CPU has been stalled for cycles by then. Generated by
`src/mk_datacache_dm.py` so the fork cannot drift from its 5.0 parent.

Two traps on the way, each of which cost a build and each of which diverged
from the reference at architectural event **37**:

* **`'U'` for the whole of early boot.** Writing the absorb enable as an `and`
  chain over `tlb_hit0` and the TLB's cacheable bit made it undefined until the
  OS sets up translation — the 5.0 cache never resets `base`. The stock code
  was immune by accident, because it drove `we0dat` from `a0_write`, a clean
  CPU strobe. The conditions are now explicit `= '1'` comparisons.
* **Absorbing into the wrong line.** `cache_hash0` switches to the *next*
  access the moment `d0_ready_i` rises, and in the 5.0 design a store that hit
  an already-dirty line was "ready" in that very cycle. The fix therefore also
  needs **`cache_ready0 <= cache_hit0 and not a0_write1`** — a store is never
  ready in `CACHE` — which is precisely what the OneChipBook cache does. Its
  flush branch then needs `cache_hit0 = '0'` added, since store hits used to be
  caught by the ready branch before ever reaching that test.

### Second bug, found by the same run: nothing was non-cacheable

With the store bug fixed the machine got far enough to talk, and said:

```
    1024KB memory                 <- the bypassed machine says 512KB
    illegal SYSTEM.BOOT file
```

`memory_top()` sizes RAM by storing *past* the top of it and reading back,
expecting a mismatch — the top level answers out-of-range reads with zero and
drops the writes. Under write-back the cache absorbed that store and answered
the read from the line it had just written, so the probe matched and sizing ran
straight past the end of memory. The machine was then told it has twice the RAM
it has, and the boot failed downstream.

The 5.0 cache has no notion of a non-cacheable region at all. The OneChipBook's
copy grew one (`mem_cacheable0`) for exactly this reason and calls it mandatory
under write-back; the fork now has it too, with the boundary as a constant that
**must track the top level's `RAM_TOP_BLK`** — `mk_datacache_dm.py` takes it as
an argument so the simulation build (which sizes 512 KB) and the hardware build
(7.75 MB) each get a matching cache.

### Status

| | result |
|---|---|
| `tb_datacache_dm` against the stock cache | **fails** — write-back carries the colliding store's data |
| `tb_datacache_dm` against the fix | **passes**, all 10 checks |
| full boot, cached vs bypass | **`512KB memory`, correct, at 53.7 ms against the bypass's 63.2 ms** |

The cached machine reaches the same console line in **18% less simulated
time** — the first performance number this cache has ever produced, and the
first time it has said anything at all.

### Still open: one diverging word

The CPU-side streams now agree for 391,754 events — past the store-absorb bug
at 196,656 — and then differ once:

```
    391754  R 0000FFC4
    391755  bypass: D 00010000     cached: D 1AA12426
```

**The cached value is the one the CPU last wrote**: the only port-0 write to
`0000FFC4` in either stream is `W 0000FFC4 1AA12426` at event 195,138. So the
cache is returning what was stored, and it is the *bypassed* machine whose
memory changed underneath it between those two events, with no CPU store in
between. Runtime DMA is ruled out — `sd_disk_controller` DMAs to memory only
while `booting`, and io2 hands runtime words to the CPU through the DATA
register — so this points outside the cache's tag/data logic, at the memory
path (`psram_controller`'s write-combining being the obvious suspect), and it
wants its own measurement rather than another cache change.

Note also that a 512 KB machine is not expected to complete a boot: the
OneChipBook reproduced a boot failure at 512 KB that vanished at 1 MB. The
cached leg's `illegal SYSTEM.BOOT file` after correct sizing is consistent with
that, and a fair end-to-end comparison needs a larger `RAM_TOP_BLK` and the
sizing time that comes with it.
| Gowin fit with the fix | **86% logic, 91% CLS** (bypass build: 83% / 88%) |
| On hardware | **not yet flashed** |

### Which bitstream to flash

Both fixed builds close timing:

| build | `clk_27mhz` (need 27) | `ps_clk` | logic / CLS |
|---|---|---|---|
| `kronos9k_nocache` (bypass, runs on hardware) | 32.39 | 84.30 / 82.93 ✅ | 83% / 88% |
| `kronos9k` (stock cache) | 28.12 | 84.73 / 82.93 ✅ | 86% / 92% |
| **`kronos9k_fixed`** | 28.19 | 83.83 / 82.93 ✅ | 87% / 92% |
| **`kronos9k_fixed_slow`** | 28.87 | 61.63 / 60.00 ✅ | 87% / 92% |

Flash `kronos9k_fixed.fs` first — it is the full-speed configuration. Keep
`kronos9k_fixed_slow.fs` as the fallback: it runs the memory at 120 MHz instead
of 166, where the binding path has 2.7% margin instead of 1.1%, and the 120 MHz
point is already known to *calibrate* on this board (LED0 lit).

**Do not read too much into 1.1% of margin.** The binding path in every build
here is inside `psram_controller` — `init_calib` → `rd_data_valid` → the burst
buffer's write enable and address — and at ~92% CLS its result moves with
placement: an intermediate version of this same cache fix, using *fewer*
resources than the stock cached build, landed that path at **73.1 MHz**, and a
rebuild reproduced it exactly. Gowin's fit is deterministic, so that was not
noise — but it does mean an unrelated edit can swing this path by 10 MHz.
Giving it a pipeline stage would end the whole business and is the right next
piece of work on the controller; it is not a rider on a cache fix.

`src/TangNano9K_slow.vhdl` is now GENERATED from the main top level by
`src/mk_slow_top.py`. The hand-copied version had already drifted: it predated
`BOOT_DELAY_S`, so the slow bitstream lacked the CPU hold that makes a serial
capture impossible to miss — the very trap that made the fast build look
intermittent.

## Verdict

**The RAM wall is gone, and it is gone by a wide margin.** The GW1NR-9C carries
64 Mbit = **8 MB** of in-package PSRAM. The old port died at ~58 KB of BSRAM
against a ≥64 KB floor; the new figure is 130x the floor and 4.5x the 1792 KB
that the OneChipBook actually boots the interactive OS in. It is also just
enough for the native C bootstrap, which needed 7.5 MB in the VM for `clink`
over 10 modules.

The wall that replaces it is **logic, not memory**: the full OneChipBook M3b
feature set is 10,329 Cyclone LCs and the 9K has 8,640 logic units. A
serial-console configuration fits; VGA/HDMI text on top of it probably does not
without shrinking something first.

And there is an unexpected upside. The Kronos data cache has a **one-word cache
line**, so the OneChipBook pays a full ~596 ns SDRAM round trip for every single
missed word. PSRAM is burst-oriented — you cannot read fewer than 16 bytes — so
a controller that simply *keeps* the burst it was forced to fetch gives the
design its first taste of spatial locality for free. On paper the 9K's memory
system is faster than the OneChipBook's, not slower.

---

## 1. What is actually on the chip

Verified against the installed Gowin IDE (`V1.9.9.03 Education`) and this repo's
own build reports — not from memory.

**FPGA** — GW1NR-LV9QN88PC6/I5, from `impl/pnr/tang_nano_kronos.rpt.txt`:

| Resource | Total |
|---|---|
| Logic (LUT4 + ALU + ROM16 + SSRAM) | 8,640 |
| Register (FF) | 6,480 |
| CLS | 4,320 |
| BSRAM | 26 blocks x 18,432 b = 468 Kbit |
| DSP (MULT18X18) | ample; the old build used 5 |
| PLL | 2 |

**PSRAM** — from `IDE/ipcore/PSRAM_HS/doc/psramhs.html`:

> The IP supports W955D8MKY-6I, PSRAM is included in the following FPGA:
> … **GW1NR-LV9QN88P**, GW1NR-UV9QN88P … **(capacity: 64Mb)** …

So: a Winbond HyperRAM-class x8 device, `-6I` = 6 ns = **166 MHz max memory
clock**, 64 Mbit total, physically **two 4 MB x8 dies**. Two IP variants ship:
`PSRAM_HS` (one user port) and `PSRAM_HS_2CH` (two independent user ports, one
per die). **We use 2CH** — resolved 2026-07-27 against the dialog and
`PSRAM_HS_2CH/data/PSRAM_TOP.v`; derivation in `PSRAM_IP_SETUP.md` §3, design
consequences in §2.3 below.

Confirmed settings: `DQ_WIDTH = 8` per channel (fixed by the device),
`PSRAM_WIDTH = 8`, hence `CS_WIDTH = 1` and `MASK_WIDTH = 4`;
`ADDR_WIDTH = 21` per channel, counting **16-bit words** over 4 MB.

User-side contract per channel (`PSRAM_TOP.v`), which is all we need to design
against — the 2CH core exposes two of these, suffixed `0` and `1`:

```
clk, memory_clk, pll_lock, rst_n          -- clocks in (shared)
addr[20:0], cmd, cmd_en                   -- one command per burst
wr_data[31:0]                             -- 4*DQ_WIDTH = 32 bits/beat
rd_data[31:0], rd_data_valid
data_mask[3:0]                            -- byte enables: no read-modify-write
init_calib                                -- calibration done (one per channel)
clk_out
```

Three properties matter enormously and all are good news:

* **The beat is exactly one Kronos word.** `4 * DQ_WIDTH = 32` bits, and
  `data_mask[3:0]` is exactly that word's four byte enables.
* **`data_mask` exists**, so a partial word write is masked in hardware. No
  read-modify-write path, no partial-write hazard.
* **No refresh FSM.** HyperRAM refreshes itself; the controller absorbs it as
  occasional extra latency (that is what "fixed latency" mode is for). The
  entire `T_REFI` machinery in `sdram_controller.vhdl` disappears.

The IP body (`psram_code.v`) is **encrypted**. Consequences in §6.

---

## 2. The memory architecture — where the real design work is

### 2.1 The observation that drives everything

`src/DataCacheFM.vhdl` instantiates its data array as:

```vhdl
cache_data : entity work.BlockRam
    generic map (ADDR_W => cache_hash_bits, DATA_W => 32)   -- 8, 32
```

Two ways x 256 sets x **32 bits**. The cache line *is one word*. There is no
refill burst anywhere in the design — `sdram_controller.vhdl` turns each miss
into one ACTIVE + one BL=2 16-bit burst, measured at 12.8 cycles/access, which
at 21.477 MHz is **~596 ns to move four bytes**.

PSRAM cannot do that even if you ask it to. The minimum transaction is a
16- or 32-byte burst. So the wrapper is *handed* 4-8 words on every miss whether
it wants them or not.

**Therefore: keep the burst.** A small fully-associative burst buffer in the
PSRAM wrapper turns the mandatory over-fetch into a spatial-locality cache that
`DataCacheFM` never had. Instruction fetch and stack traffic are the most
sequential streams in the machine, and today every consecutive word of them is a
separate 596 ns round trip.

This is the highest-value idea in the port, and it costs no change to
`DataCacheFM` at all — which matters, because that file is where two vendors'
worth of block-RAM hazards were finally beaten and it should not be reopened
casually.

### 2.0 PHASE 1 RESULT — the 8 MB is real and sound (2026-07-27)

Every phase-1 gate met, on hardware, repeatably:

| test | measured | meaning |
|---|---|---|
| `ER0` / `ER1` | **`00000000`** both patterns, both channels | **8 MB verified clean** |
| `AL4` / `AL8` | `00050004` / `00090008` | a burst starts at `addr` — **critical-word-first, free** |
| `IND` | `0018` / `0018` | both-channel time == one-channel time — **channels independent** |
| `LAT` | 17 cycles = **205 ns** | read latency, fixed |
| min command period | 18 cycles = **217 ns** | see §2.1a |
| `TFL` / `TVR` | ~4.2M / ~3.9M cycles | ~80 MB/s per channel at a conservative 24-cycle period |

The integrity sweep is a rotating signature over every beat of both channels
across all 2^21 addresses, run with address-in-address and then its complement.
It ends at zero, which also closes the capacity question on its own: if the
upper half aliased onto the lower, a read-back would carry the wrong base
address and the signature could not come out zero.

**Two results change decisions rather than just confirming them:**

* **Critical-word-first is free.** A burst begins at the commanded address, not
  at a 32-byte boundary, so burst size costs nothing in latency to the word the
  CPU is actually waiting for. The objection to 64-byte bursts was never about
  latency — it is purely channel occupancy and buffer flip-flops
  (`PSRAM_IP_SETUP.md` §4a), which makes 64 B a live option for phase 2 rather
  than a dead one.
* **The two channels are genuinely independent.** Commanding both in the same
  cycle costs exactly what commanding one costs, so the phase-4 burst
  interleave (§2.3) rests on a measured fact rather than an assumption. At the
  18-cycle minimum period that is ~147 MB/s per channel and ~295 MB/s
  aggregate, against the OneChipBook's ~6.7 MB/s.

### 2.0a PHASE 2 GATE — MEASURED on a real boot trace (2026-07-27)

852,180 memory accesses tapped at the arbitrated Wishbone during a real
Excelsior boot in GHDL, with the **direct-mapped** cache §4b forces on this
board, disk DMA included. Costs measured from the RTL, not estimated: read hit
74 ns, read miss 592 ns, write 370 ns, OneChipBook ~596 ns.

| policy | burst | entries | hit | ns/access | vs OneChipBook |
|---|---|---:|---:|---:|---:|
| **as built** | 32 B | 2 | 40.4% | 263 | **2.26x** |
| write-combine | 32 B | 2 | 87.3% | 129 | 4.60x |
| write-combine | 64 B | 2 | 93.6% | 102 | **5.84x** |

**The gate is met: the burst buffer works and the port is worth building.**
Even as built the 9K is 2.26x the OneChipBook despite the direct-mapped cache
and despite a miss being merely level with SDRAM — the buffer is carrying the
whole margin, exactly as §2.4 predicted it would have to.

**Three findings that change the design rather than confirm it:**

* ~~**Write-combining is worth another ~2.5x**~~ — **IMPLEMENTED 2026-07-27.**
  Each buffer entry now carries per-word valid and dirty bits: a write hit is
  absorbed with no bus traffic, a write miss allocates without a fill read
  (the flush masks off words nobody wrote), and a dirty entry flushes as ONE
  masked burst. **Confirmed against the RTL, not just modelled:**
  `tb_psram_replay` runs 40,000 real trace accesses through the actual
  controller and reports 34,984 hits — 87.46%, matching the policy model to the
  access.
* **`BUF_ENTRIES = 2` is exactly right, and not arbitrary.** Under
  write-combining 1 entry gives 6.8% hit / 487 ns, 2 gives 87.3% / 129 ns, and
  3 or more add nothing. The read and write streams interleave, so each needs
  an entry — one is catastrophic, three is waste.
* **64-byte bursts are worth ~1.27x over 32 B** (129 -> 102 ns). Combined with
  phase 1's finding that bursts are critical-word-first — so burst size costs
  nothing in latency — this settles the question left open in
  `PSRAM_IP_SETUP.md` §4a in favour of regenerating the IP at 64 B.

**Per-beat `data_mask` is measured, not assumed** (soak test T6, 2026-07-27):
writing pattern A over a burst then rewriting it with the mask open on beat 3
only read back `AAAA0002 / BBBB0003 / AAAA0004`. Exactly one beat changed. The
whole flush design rests on this, and it was the last unverified assumption in
the controller.

**Caveat on the trace, stated plainly:** the run reached its 500 ms limit
without printing `Loaded OK`, so this is the boot loader, the SD image load and
early execution — not a fully booted OS running user programs. The read
fraction rises from 35% to 50% across the trace and the hit rate with it, so a
longer trace would if anything favour the buffer further; but the steady state
of a running OS has not been sampled, and these numbers should be re-taken once
phase 3 boots.

### 2.1a The IP's user protocol — MEASURED 2026-07-27

None of this is documented: the core is encrypted, Gowin's own reference driver
that uses it is encrypted too, and the reference designs are online-only links.
It was determined on hardware by sweeping candidates in a single bitstream
(`src/psram_soak.vhdl`), which is the only way it could be.

**Write burst.** Assert `cmd_en` for one cycle with `cmd = 1` and `addr`, and
present the FIRST `wr_data` beat on that same cycle. The remaining 7 beats
follow on consecutive cycles. Presenting the data one cycle late shifts the
entire burst by one beat — the read-back becomes `00000000` followed by beats
0..6 — so the alignment is exact, not approximate.

**Read burst.** Assert `cmd_en` for one cycle with `cmd = 0` and `addr`.
`rd_data_valid` then pulses for 8 consecutive beats, in order, starting at the
commanded address with no rotation.

**`data_mask` is active LOW** — `"0000"` writes all four bytes. This is the
HyperRAM RWDS convention. (Polarity turned out to be unobservable until the
spacing below was right: with commands colliding, `"0000"` and `"1111"` gave
byte-identical results because no write was landing either way.)

**COMMAND SPACING IS THE USER'S RESPONSIBILITY.** The IP exposes **no `ready`
and no `busy` output** — check the port list. Nothing stops you issuing a
command while the PHY still has CA + latency + 8 beats to go on the wire, and
if you do, the transaction is silently corrupted rather than delayed.

**Measured minimum command period: 20 user-clock cycles (~241 ns at
82.93 MHz).** Bisected on hardware with an on-chip pass/fail check: a read
issued 16 cycles after the write `cmd_en` FAILS, 20 cycles PASSES, and
everything from 20 to 48 passes. That matches the physics — CA (3 memory
clocks) + fixed latency (12) + 32 bytes at 2 B per memory clock (16) = 31
memory clocks ~ 15.5 user clocks, plus controller overhead — so the burst is
simply not off the wire before ~16 cycles.

**`psram_controller` must enforce this by construction.** It is a design
requirement, not a tuning parameter, and it is the controller's real
throughput limit.

### 2.2 `psram_controller.vhdl` — a drop-in for `sdram_controller.vhdl`

The cache's memory port is a plain single-word Wishbone master
(`adr_o / dat_i / dat_o / we_o / cyc_o / stb_o / ack_i / err_i`), and
`sdram_controller` is only 249 LCs of that interface. The new module presents
**the identical slave port**, so `OneChipBook.vhdl`'s arbitration, the disk DMA
path, and the out-of-range logic are untouched.

```
        Wishbone (CPU clock domain)          |        PSRAM IP (memory domain)
  ------------------------------------------ | ---------------------------------
  wb_adr/dat/we/stb/cyc/ack                  |  addr, cmd, cmd_en, wr_data,
        |                                    |  rd_data, rd_data_valid, data_mask
        v                                    |
  +-------------------+   async handshake    |   +---------------------+
  | burst buffers     |<-------------------->|   | Gowin PSRAM_HS_2CH  |
  | N x (tag + 32 B)  |   (2-deep FIFO or    |   | (encrypted)         |
  +-------------------+    req/ack pair)     |   +---------------------+
        |                                    |
   hit -> ack in 1 cycle, no transaction     |
```

Behaviour:

* `ready` stays low until `init_calib`; the reset sequencer holds the CPU and
  the SD boot loader off until then. (`sdram_controller` already has a `ready`
  output for exactly this, so the top level does not change.)
* **Read miss** — issue the burst, latch all of it into a buffer entry with its
  tag, return the addressed word, `ack`.
* **Read hit in a buffer** — `ack` in one cycle, no PSRAM transaction.
* **Write** — masked write to PSRAM via `data_mask`, *and* update any buffer
  entry holding that address (or invalidate it; updating is only a few gates
  more and keeps the buffer warm through the write-back flushes that the
  write-back cache generates in bursts).
* Buffer count: start at **2**, so the instruction stream and the data stream do
  not evict each other — the cache presents both ports on one Wishbone master,
  so they interleave. Each entry is 32 B = 256 FF; two entries ≈ 512 FF of 6,480
  (8%). Four entries would be better and cost 16%; make it a generic and measure.

### 2.3 Two channels, and what to do with them

The `PSRAM_HS_2CH` core resolves to **two independent memory controllers**, each
owning one 4 MB x8 die, each with its own `cmd/addr/wr_data/rd_data/init_calib`.
This is a better fit than it first looks:

* Each channel's beat is `4 x DQ_WIDTH = 32 bits` — **exactly one Kronos word**,
  with a 4-bit `data_mask` that is exactly that word's byte enables. The
  alternative (one channel at Dq Width 16, both dies in lockstep) gives 64-bit
  beats and puts a mux in the hot path forever. See `PSRAM_IP_SETUP.md` §3.
* `ready` becomes `init_calib0 and init_calib1`.

Channel selection, in two stages:

1. **Bring-up — linear split.** The top word-address bit picks the channel; each
   channel gets its own burst buffer. Flat 8 MB, trivial decode, nothing clever
   to debug while the OS is still not booting.
2. **Phase 4 — burst interleave.** Make the channel selector a *low* address bit
   above the burst offset, so consecutive bursts alternate dies. A sequential
   stream then keeps two refills in flight and sequential bandwidth roughly
   doubles. This is a change to one address slice, which is exactly why it
   belongs in the measured-experiment phase and not in bring-up.

The linear split also leaves an obvious third option if arbitration turns out to
hurt: today `OneChipBook.vhdl` arbitrates the CPU against the SD disk DMA onto a
single memory controller, and they stall each other. With interleaving both can
be in flight at once. Worth measuring before building.

### 2.4 Memory performance — MEASURED 2026-07-27

**This section's original predictions were wrong and are corrected below. The
prediction is kept underneath, marked, because the size and direction of the
error is itself the lesson.**

| | measured | predicted |
|---|---|---|
| read `cmd_en` -> first data (`LAT`) | **17 cycles = 205 ns** | 66–102 ns |
| minimum command period | **~18 cycles = ~217 ns** | — |
| 32 bytes delivered | within that period | 150–186 ns |

`LAT` is constant across every configuration tested, including ones whose data
came back corrupted, so it is a fixed property of the PHY rather than something
that varies with traffic. The gap between prediction and measurement is the
Gowin controller's own pipeline — which the prediction explicitly flagged as
unknown because the core is encrypted. It turns out to be ~100–140 ns, i.e.
*larger than the raw HyperRAM timing it wraps*.

**Two headline claims are withdrawn:**

* "~25–30x the bandwidth" -> **~20x** (7.5 ns/byte vs the OneChipBook's ~149).
* "latency to first word 6–9x better" -> **2.9x** (205 ns vs ~596 ns). This is
  the one that matters, and it is less than half what I claimed.

**That changes a conclusion, not just a number.** An isolated miss is only
~2.9x cheaper than on the OneChipBook — and §4b forces this board onto the
DIRECT-MAPPED cache, which takes *more* misses than the OneChipBook's 2-way.
Those two facts together would make the 9K **slower**, not faster.

What saves it is the burst: 8 words arrive inside one ~217 ns command period,
so sequential access costs ~30 ns/word against ~596 — about **20x**. The burst
buffer of §2.2 is therefore **load-bearing, not a free extra**. If its hit rate
is poor this port is not worth having; if it is good the machine is comfortably
faster than the OneChipBook. That makes the phase-2 gate — burst-buffer hit
rate on a replayed access trace — the single most important measurement left.

<details><summary>Original prediction, superseded</summary>


**Why the memory clock is 166 MHz.** The IP dialog accepts 50–250 MHz, but that
range belongs to the *IP* — one core serves every device in its support list.
The binding number is the part: `W955D8MKY-**6I**`, where `-6` is the 6 ns speed
grade = **166 MHz**. Above that is overclocking the PSRAM die, which is a poor
trade for a machine that has to boot an OS at temperature.

Nor do we want to go *lower*, which is the less obvious half. The CA phase and
the initial latency are counted in **memory clocks**, so halving the clock
doubles miss latency in nanoseconds — and this design is latency-bound, not
bandwidth-bound: a one-word cache line (§2.1) means the CPU stalls on the *first*
word of every miss, not on the burst. 166 MHz is the rated maximum and the
latency-optimal choice at the same time.

Per-channel arithmetic at 166 MHz (6.02 ns). One x8 channel moves **2 bytes per
memory clock** (DDR), and the user beat is 32 bits per `clk_x1` where
`clk_x1 = memory_clk / 2` = 83 MHz → 12 ns per 4-byte beat:

| | |
|---|---|
| CA phase | 3 clk = 18 ns |
| initial latency | 6 clk (variable) / 12 clk (fixed) = 36–72 ns |
| first 32-bit word | +1 beat = 12 ns |
| **latency to first word** | **~66–102 ns** |
| rest of a 32-byte burst | 7 more beats = 84 ns |
| **total, 32 bytes, one channel** | **~150–186 ns** |

against the OneChipBook's **~596 ns for 4 bytes**. So:

* **latency to the first word: ~6–9x better** — this is the number that matters,
  because it is what the stalled CPU actually waits for;
* **bandwidth: ~25–30x better** per channel (~5–6 ns/byte against ~150), and
  interleaving the two channels (§2.3) roughly doubles the sequential figure.

All before the Gowin controller's own pipeline overhead, which is unknown
because the IP is encrypted.

</details>

> **Correction (2026-07-27):** an earlier revision of this table claimed
> ~100–140 ns for 32 bytes and 30–45x bandwidth. That mistakenly counted 4
> bytes/clock — the figure for *both* channels — against a burst that in the
> bring-up configuration is served by **one**. Corrected above. The
> latency-to-first-word conclusion is unchanged, and it is the one the design
> rests on.

This does **not** translate into a 40x dhrystone number — the 2-way cache
already absorbs most accesses, and `perf-variance-is-cache-conflicts` is
emphatic that miss *count* dominates and that no perf claim survives fewer than
8 runs. The realistic claim is narrower and still worth having:

* miss *cost* falls by roughly 5–8x;
* miss *count* falls too, by whatever the burst buffer catches — and against a
  one-word line, on sequential code, that should be a lot.

**Treat all of this as a hypothesis to be measured, not a result.** §7 phase 1
measures it directly before any of it is believed.

---

## 3. Address space

8 MB = 2 Mi words → **`address_size = 21`** (down from 23). `ram-32mb-extension`
established that this is one generic plus a few hard-coded widths, and that the
I/O page rides the top of the space automatically:

| | 23-bit (OneChipBook) | 21-bit (Tang Nano 9K) |
|---|---|---|
| I/O page (`rg_io` truncated) | `0x7FF000` | `0x1FF000` |
| `RAM_TOP` | `0x7F0000` (31.75 MB) | `0x1FE000` |
| usable RAM | 31.75 MB | **7.97 MB** |
| `sel_iopage` test | `adr(22 downto 12)` | `adr(20 downto 12)` |

`RAM_TOP = 0x1FE000` rather than `0x1FF000` deliberately: `memory_top()` sizes
RAM by writing a block top and reading it back, so there must be at least one
page above `RAM_TOP` that is neither RAM nor the I/O page, or the probe never
terminates. This is the same failure mode that printed `0080h` forever on the
first OneChipBook VGA build.

Note `RAM_TOP` must be a multiple of 64 Ki words — `memory_top()` fills a 64 K
block before probing its top. `0x1FE000` is not; **use `0x1F0000`** (7.75 MB) and
accept the 240 KB gap, exactly as the OneChipBook does. Then `sel_oor` covers
`0x1F0000`–`0x1FEFFF` and the probe terminates cleanly.

---

## 4. Resource budget — the honest part

M3b on the EP1C12, from `output_files/kronos_onechip_m3b.fit.rpt`:

| Block | LCs | Memory bits | Keep on the 9K? |
|---|---:|---:|---|
| `Kronos:cpu` | 5,179 | 117,248 | yes |
| — of which 3x `lpm_mult` | (947) | 0 | → Gowin **DSP**, frees ~950 |
| — of which `DataStorage:cache` | (2,980) | (43,520) | yes |
| — of which `Microcode:rom` | (79) | (73,728) | yes |
| `sd_disk_controller` (incl. `sd_reader` 534) | 2,144 | 0 | yes — **biggest lever** |
| `vga_console` (incl. `font_rom`) | 800 | 90,368 | **drop** |
| `ps2_keyboard` | 409 | 0 | **drop** |
| `sdram_controller` | 249 | 0 | → `psram_controller` |
| `perf_report` | 149 | 0 | keep (it is how you measure §2.4) |
| `dl11_console` | 127 | 0 | yes |
| `suspend_ctrl` | 73 | 0 | drop for now |
| top-level glue | 1,198 | — | yes |
| **total** | **10,329 / 12,060 (86%)** | **207,616 / 239,616 (87%)** | |

Budget for a serial-console 9K build:

```
  CPU core, less the multipliers        ~4,230   (5,179 - 947 -> DSP)
  sd_disk_controller                     2,144
  dl11_console                             127
  perf_report                              149
  Gowin PSRAM IP            MEASURED     1,124   (1,062 LUT + 62 ALU)
  psram_controller wrapper                ~250
  top-level glue                          ~800
  ------------------------------------------------
                                        ~8,824  of 8,640   (102%)
```

**The IP cost is now measured, not estimated, and it landed at the top of the
estimated 800–1,200 band.** From the generated core's own synthesis report
(`src/psram_ip/.../psram_memory_interface_hs_2ch_syn_resource.html`):
**1,062 LUT + 62 ALU + 684 REG + 2 BSRAM.**

Registers and BSRAM are comfortable — 684 FF against 6,480, with the CPU's
~1,900 and `sd_disk_controller`'s 1,252 still leaving headroom, and 2 BSRAM of
26. **Logic is the problem**, and the estimate has moved from ~95% to ~102%.

That is **too close to call from arithmetic**, and now it is over the line rather
than under it. Two cross-checks:

* The old Tang build — CPU + both caches + serial + LCD, no SDRAM controller, no
  SD, no VGA — came to **5,050 / 8,640 (59%)** with 1,108 FF and 19/26 BSRAM.
  That is consistent with ~4,230 + glue, so the CPU estimate is sound.
* Cyclone LC and Gowin logic-unit counts are not the same currency. Gowin's ALU
  cells carry arithmetic more densely than Cyclone LEs, which should help.

**The relief valve is `sd_disk_controller` at 2,144 LCs and 1,252 registers with
zero memory bits.** It deliberately has no 512-byte sector buffer ("SPI is
host-clocked"), so that register count is partition tables and DMA state living
in flip-flops. On a chip with 468 Kbit of BSRAM going spare, moving that state
into block RAM is the obvious win and could plausibly return 1,000+ logic units
— which is the difference between "fits" and "does not".

**With the IP measured, this is no longer a contingency — it is the plan.** The
budget above overshoots by ~185 units; slimming `sd_disk_controller` is the only
identified source of that magnitude that does not cost a feature. Phase 0 says
how much is actually needed.

BSRAM is comfortable either way: the CPU needs 117,248 bits ≈ 7–10 Gowin blocks
of 26 (Gowin packs odd widths less efficiently than M4Ks), and dropping the VGA
console removes 90,368 bits and 26 M4Ks' worth of pressure.

**Conclusion: serial-console + SD + PSRAM fits, tightly. HDMI text on top does
not, until `sd_disk_controller` is slimmed.** Which is why phase 0 below is a
synthesis experiment, not code.

> **Scope decision (2026-07-27):** build the serial-console machine first. No
> HDMI, no on-board LCD, no PS/2 — console in and out over the USB-C bridge on
> pins 17/18. This is not a downgrade of the goal: the entire native C bootstrap
> on the OneChipBook was driven over a serial console, so a serial-only Kronos
> is a fully usable one. Display is revisited after phase 4 with real numbers in
> hand.

---

## 4b. PHASE 0 RESULT — measured 2026-07-27

**It fits — with the 5.0 direct-mapped cache, not the OneChipBook 2-way one.**

Full place-and-route of `src/phase0_fit.vhdl` (CPU + 2-way-less cache + SD disk
controller + DL11 + perf_report + the generated PSRAM IP), via
`phase0_fit_dm.tcl`:

| Resource | Used | Limit | |
|---|---:|---:|---|
| **Logic** | **6,851** | 8,640 | **80%** |
| — LUT / ALU / SSRAM | 5,522 / 525 / 134 | | |
| Register | 2,866 | 6,771 | 43% |
| **CLS** | **3,789** | 4,320 | **88%** ← the binding one |
| BSRAM (2 SDPX9B + 5 DPB + 5 pROM) | 12 | 26 | 47% |
| DSP (MULT18X18) | 3 | | 15% |
| PLL | 0 | 2 | both still free |

Not included: `psram_controller` (~250 logic + ~512 FF for two 32-byte buffer
entries). Headroom is ~1,790 logic units but only ~531 CLS, so **CLS is the real
budget from here on**, not the logic count.

### The finding that matters: the 2-way cache does not survive Gowin

Same entity, same wrapper, same toolchain, `address_size = 21`:

| DataCache | Logic | FF | BSRAM |
|---|---:|---:|---:|
| `5.0/cpu/DataCacheFM.vhdl` (direct-mapped) | **636** | 361 | 5 |
| `onechipbook_kronos/src/DataCacheFM.vhdl` (2-way) | **9,414** | 4,244 | 7 |

A **14.8x** blow-up. On Altera the same rewrite was free — its own comment says
*"Costs nothing: 2 x 256x16 tags = 2 M4Ks and 2 x 256x32 data = 4 M4Ks, the same
6 the direct-mapped 512x32 pair used"* — and the Altera fit report agrees at
873 LC. With the 2-way cache the whole design is **15,412 logic (178%)**; with
the direct-mapped one it is 6,851 (80%). Nothing else moves the needle remotely
as much.

The cause is *not* RAM inference — that was checked and ruled out. `BlockRam`
infers into BSRAM at every width the cache uses (256x26, 256x32, 512x41, 512x64
all map cleanly), and all of the 2-way build's arrays did infer. The 9,414 is
fabric logic and 4,244 flip-flops in DataCacheFM's own RTL. Root-causing which
construct GowinSynthesis mishandles is deferred; the immediate answer is to
build on the direct-mapped cache.

**This has a real performance consequence and it should not be glossed over.**
`perf-variance-is-cache-conflicts` records that 2-way associativity is exactly
what tamed the OneChipBook: it lifted the floor 8,741 -> 11,135 dhrystones and
cut the spread from 29% to 10%, and only then did the 25.77 MHz clock bump
become a win instead of a net loss. A direct-mapped 9K inherits the conflict-miss
behaviour that caused all of that. The counterweight is that this board has
something the OneChipBook never had — the burst buffer (§2.2), which gives the
one-word line spatial locality for free. Whether that compensates is a phase-4
measurement, not an assumption. ~1,790 logic units of headroom leaves room to
revisit a Gowin-friendly 2-way later.

### Timing at 82.93 MHz is genuinely tight — a phase-1 lesson for the controller

Getting the phase-1 test FSM to close at `ps_clk` took eight iterations, and the
bottleneck moved every time rather than going away:

| attempt | worst path | slack |
|---|---|---|
| compare during capture | mux + compare + counter enable | −3.1 ns |
| split compare out | 8:1 32-bit mux -> comparator | −3.1 ns |
| register the mux output | comparator -> counter enable | −1.6 ns |
| three-phase compare | FSM state decode | +0.003 ns |
| register the burst-limit compare | `init_calib` -> counter reset mux | −0.3 ns |
| MISR signature instead of compare | sticky mismatch flag enable | −0.6 ns |
| drop the sticky flag | `t_fill` -> `val` (a subtraction in the emit mux) | −0.6 ns |
| snapshot raw, subtract on the host | FSM state decode | **+0.032 ns** |

Two things are worth carrying into `psram_controller`:

* **The unsynchronised CDC was worth 6 MHz on its own.** `freq_ready` crossing
  from 27 MHz into `ps_clk` cost −10.197 ns until it got a two-flop
  synchroniser and the clocks were declared asynchronous in the `.sdc`. A
  comment in the first version waved it away as "a level that stays high
  forever"; the multi-bit `mfreq`/`pfreq` crossing beside it was a real
  correctness bug, not just a timing one.
* **82.93 MHz leaves no room for wide combinational work.** Anything touching a
  32-bit compare, an 8:1 32-bit mux and a counter enable in one cycle will not
  close. This is exactly why §5 says to keep the fast domain thin and put the
  burst buffer's tag comparators on the 27 MHz side — phase 1 has now paid for
  that advice empirically rather than taking it on faith.

The final margin is **+0.032 ns (0.4%)**, which is inside the placer's
run-to-run noise — rebuilds of the same source swung `ps_clk` between 65 and 83
MHz. It closes, but it should not be treated as comfortable.

### Gowin-specific defects found and fixed along the way

Each of these silently breaks the build; all are fixed in `src/`:

1. **`ALU` is a Gowin fabric primitive.** Gowin's ALU cell takes a generic
   `ALU_MODE`, and the encrypted PSRAM IP instantiates it. A VHDL entity named
   `ALU` in `work` shadows it, and the IP degrades to a black box with
   `ERROR (EX4639) : Unit 'alu' does not have a generic named 'ALU_MODE'`.
   Fixed by `src/KronosALU.vhdl` + `src/Kronos.vhdl` (rename-only forks).
2. **Gowin DPB has no read-first mode.** True dual-port BSRAM implements only
   `WRITE_MODE` 2'b00 (output held) and 2'b01 (write-through). The natural
   read-first VHDL template infers 2'b10 and PnR rejects it outright. See
   `src/BlockRam.vhdl` — and note this makes sim, Cyclone and Gowin **three
   different** same-port RDW behaviours.
3. **`Decode`'s 3-entry microcode return stack gets RAM-extracted**, read-first,
   and hits the same wall. A `syn_ramstyle => "registers"` attribute did *not*
   stop it; explicit case statements did. See `src/Decode.vhdl`.
4. **`gw_sh` will not start on a modern Linux** — Gowin's bundled libfreetype
   lacks `FT_Done_MM_Var`, which the system libfontconfig needs. Run it with
   `LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6`.

### Estimates that were wrong, and why

The §4 paper budget said ~102% and was wrong in both directions at once:

* **The CPU is *cheaper* on Gowin than the Cyclone-LC arithmetic predicted.**
  The ALU is 732 logic against 1,800 Cyclone LCs, and the three multipliers map
  to real `MULT18X18` DSP blocks. Microcode infers cleanly to 5 pROM blocks at
  **0** LUTs.
* **But the 2-way cache costs 14.8x**, which swamped all of it.

The lesson is the one this project keeps relearning: Cyclone LCs and Gowin logic
units are not the same currency, and no amount of arithmetic substitutes for
running the tool. Everything above came from measurement, and three of my
intermediate hypotheses (Microcode not inferring, 26-bit RAMs not mapping, wide
RAMs not mapping) were measured and **disproved** before the real cause showed up.

## 4a. The console — will UART work?

Short answer: the risky half is already solved, and on this board the *easy* half
is easier than it was on the OneChipBook.

What the old Tang port actually had: `SerialPort.vhdl` as a **TX-only mirror** of
the console write at `0x7F000`, with the real console going straight into the
LCD text buffer. `STATUS.md` on that branch records that both UART-decoding
approaches were *abandoned*. So **transmit was exercised, receive was never
brought up on this board.** That is the honest starting position.

What we bring instead: `onechipbook_kronos/src/dl11_console.vhdl`, 127 LCs of
vendor-neutral VHDL, a complete bidirectional DL11 — RCSR/RBUF/XCSR/XBUF, rx
interrupt, `BAUD_DIV` generic. This is the console the entire native C bootstrap
was driven through, so its receive path is proven at length, just not on Gowin.

Two specifics carry over usefully:

* It already contains the **8-sample glitch filter** on rx. That filter exists
  because on the OneChipBook the console *fed itself* through TX→RX crosstalk on
  adjacent DB9 pins and emitted endless prompts (`onechipbook-uart-pinout`). The
  Tang Nano 9K has none of that physical layer — pins 17/18 go to the on-board
  USB bridge, no DB9, no level shifting, no ground hunting — so the failure mode
  should not recur, and the filter is there regardless.
* `BAUD_DIV` is just `CLK_HZ / baud`: **469** for 57600 at 27 MHz, **234** for
  115200. The old Tang docs quote 115200 for the USB bridge; the OneChipBook OS
  side has been running 57600. Start at 57600 to match the known-good host
  tooling in `vm/uart/`, raise it once the console is up.

Remaining risk is small and specific: Gowin's IO timing on pins 17/18, and
whether the BL616 bridge enumerates cleanly under load. Both surface immediately
in phase 1, because the PSRAM soak test reports over this same UART — which is
deliberate. **The console gets proven by the memory test before the CPU depends
on it.**

## 5. Clocking

The 2CH core's clock chain is visible in the unencrypted `PSRAM_TOP.v` and
settles this without guessing:

```verilog
DHCEN  u_dhcen_clk_x2p (.CLKIN(memory_clk), .CE(stop), .CLKOUT(clk_x2));
CLKDIV clkdiv (.HCLKIN(clk_x2), ..., .CLKOUT(clk_x1));  defparam clkdiv.DIV_MODE="2";
assign clk_out = clk_x1;
```

So `clk_x2 = memory_clk`, `clk_x1 = memory_clk / 2`, and **the user-side clock
`clk_out` is `memory_clk / 2` = 83 MHz** at our 166 MHz. That is consistent with
the data path: x8 DDR moves 16 bits per memory clock, and `4 * DQ_WIDTH = 32`
bits per user beat = two memory clocks. The board oscillator is 27 MHz, which is
not a divisor of 83.

> **MEASURED ON HARDWARE 2026-07-27 and confirmed.** The soak test counts each
> clock against exactly 27,000,000 board cycles and reports Hz/2048:
> `FRQM=00013C59` = 80,985 -> **165.857 MHz**, exactly the PLL target, and
> `FRQP=00009E2D` = 40,493 -> **82.93 MHz**, exactly `memory_clk / 2` (the one
> LSB is gate-boundary quantisation). The RTL, the timing report and the
> hardware all agree.
>
> An intermediate revision of this document claimed clk_out was ~41.5 MHz,
> inferred from a garbled terminal capture. That was wrong and is withdrawn --
> the bytes it rested on were miniterm's UTF-8 replacement characters, not data.
> The console was fine at 57600 the whole time; the fault was in reading a
> mangled rendering instead of capturing raw bytes.

There are two ways out and only one of them is safe:

* **Single domain** — run the CPU at the PSRAM user clock. Zero CDC, but that
  now means asking the Kronos core to close timing at **83 MHz** on a GW1N `-6`.
  The old port ran at 27 MHz and the OneChipBook tops out at 25.77 MHz. Not
  credible.
* **Two domains** — CPU on 27 MHz, PSRAM user side on 83 MHz, an async handshake
  or 2-deep FIFO in the wrapper. Costs a few cycles per miss, which the burst
  buffer largely hides.

The 83 MHz figure makes the CDC **mandatory rather than optional**, and it
carries a design consequence: keep the 83 MHz side *thin*. Burst beats arrive
back-to-back at 83 MHz, so that domain does nothing but shovel them into a FIFO.
The tagged burst buffer and its hit comparators (§2.2) live on the **27 MHz**
side, where they are easy to close.

**Write the wrapper with the CDC from day one**, even if the first build happens
to be single-domain. Then CPU frequency and memory frequency become independent
knobs, and the §7 phase-1 test can sweep both. `perf-variance-is-cache-conflicts`
already recorded the cost of treating the clock as a free win: on the
direct-mapped cache the clock bump was a *net loss*.

One PLL generates `memory_clk`; the second is free for a future pixel clock.

---

## 6. Risks, ranked

1. **Fit (§4).** ~95% of the logic before anything goes wrong. *Mitigation:
   phase 0 — synthesize the stripped configuration before writing feature code.*
2. **The PSRAM IP is encrypted and cannot be simulated.** GHDL will never see
   `psram_code.v`. This is precisely the `GowinBlockRam` trap that cost the last
   port months: *"prefer inferred BSRAM over hand-wired vendor primitives;
   `*_sim` stubs hide bugs in the real wrappers."* Here the stub is unavoidable,
   so the mitigation has to be on hardware:
   * write a behavioural VHDL `psram_model` of the **user-side contract only**
     (cmd/addr/burst/`rd_data_valid`/`init_calib`), with configurable latency;
   * **harden it deliberately**, per `sdram-open-row` — an unhardened model "would
     have accepted ANY version of it";
   * and gate everything behind a standalone hardware soak test (§7 phase 1).
   The PHY and calibration layers are hardware-verifiable only. Accept that and
   plan the measurement instead of pretending the sim covers it.
3. **Gowin BSRAM read latency.** `src/BlockRam.vhdl` documents *"Read latency is
   1 cycle (outdata UNREGISTERED)"* and the whole cache timing rests on it.
   `tang-nano-9k` records Gowin pROM/BSRAM at **2 cycles**. Gowin BSRAM does have
   a bypass/normal read mode that is 1 cycle — but this must be *verified*, not
   assumed, and it is exactly where the last port broke (`stb_mem_d1`).
4. **Gowin BSRAM read-during-write is undefined** — the identical defect to
   Cyclone M4K. The current `DataCacheFM` is already hardened against it (the
   `MARK` state, which never writes a tag during `CACHE`), so this should carry
   over intact. Do not re-derive it; port the file as-is.
5. **Stale pin constraints.** Two `tangnano9k.cst` copies exist on
   `tang-nano-9k-port` and they disagree. The `Kronos2/src` copy assigns HDMI
   TMDS to pins 33–40, which **collides with the TF slot on 36–39**. The
   `tang_nano_kronos/src` copy (restored here as
   `reference/tangnano9k_old.cst`) has the whole HDMI block commented out with a
   bank-voltage note, and is the one to trust: its SD pins are the ones the
   working SD-boot build used. Display is out of scope for now, so this only
   matters later — but **re-derive TMDS pins from Sipeed's reference, not from
   the Kronos2 `.cst`.**

   Verified-good from `reference/`: `clk_27mhz`=52, `led[5:0]`=10,11,13,14,15,16
   (LVCMOS18), `uart_txd`=17 / `uart_rxd`=18 (LVCMOS33, to the on-board USB
   bridge), TF slot `sd_clk`=36 / `sd_mosi`=37 / `sd_cs`=38 / `sd_miso`=39
   (LVCMOS33). Note bank 2 was set to 1.8 V for the on-board LCD; with the LCD
   dropped that constraint can be revisited.
6. **Low memory clocks may not calibrate.** If Gowin only validates the IP near
   166 MHz, the tempting "108 MHz = 4x27, no CDC" configuration may simply not
   come up. The soak test should sweep memory clock, which is why it comes first.

---

## 7. Plan

Each phase ends in a **measurement**, not an opinion. That is the doctrine this
project earned the hard way (`capture-dont-infer`, and the LED diagnostic builds
that root-caused the Cyclone bring-up).

**Phase 0 — does it fit?** ✅ **DONE 2026-07-27 — PASSES at 80% logic / 88% CLS.**
`src/phase0_fit.vhdl` + `phase0_fit_dm.tcl`. Full results, the four Gowin
defects it flushed out, and the 2-way-cache finding are in §4b.
*Gate met — but only with the direct-mapped cache, and CLS (88%) is now the
binding budget rather than the logic count.*

**Phase 1 — is the PSRAM real?** ✅ **DONE 2026-07-27 — ALL GATES PASSED.**
Results in §2.0, protocol in §2.1a, the timing fight in §4b.
*(standalone bitstream, no CPU)*
Walking-1s, address-in-address, and pseudorandom patterns across all 8 MB — both
channels — with a cycle counter, reporting over the USB-C serial. Sweep memory
clock; sweep `Shift Delay` if the default misbehaves. (`CLK_RATIO` is not a knob:
the user clock is hardwired to `memory_clk / 2`.)

Three things this must settle beyond "does it retain bits", because each is
currently *derived* and each would silently corrupt or slow the CPU if wrong:

* **Address stride** — does consecutive `addr` step 2 bytes (16-bit words, as
  derived in `PSRAM_IP_SETUP.md` §3) or 4? The address-in-address pattern shows
  it immediately.
* **Burst alignment** — does a burst begin at `addr` (critical-word-first, free)
  or at the aligned boundary? Issue reads at successive offsets inside one burst
  and compare time-to-first-word. This decides whether burst size is latency-free
  or latency-bearing, and therefore whether 64 B is ever worth considering.
* **Channel independence** — can both channels have a command in flight at once?
  This is the premise of the phase-4 interleave (§2.3).
*Gate: 8 MB verified clean, and a measured ns/burst figure to replace the
estimates in §2.4.*

**Phase 2 — `psram_controller.vhdl`.** Wishbone slave identical to
`sdram_controller`, CDC, burst buffers, `data_mask` writes, `ready` from
`init_calib`. Behavioural `psram_model` + testbench, hardened. Then a
CPU-less bus-master testbench replaying a captured Kronos access trace.
*Gate: sim clean, and the burst-buffer hit rate reported on the replayed trace —
that number is the whole justification for §2.2.*

**Phase 3 — boot.** `address_size = 21`, `RAM_TOP = 0x1F0000`, SD boot loader
into PSRAM word 0 after `init_calib`, `dl11_console` on the BL616 USB-serial
(pins 17/18 — no DB9, no crosstalk, none of the `onechipbook-uart-pinout` saga).
Same `card.img` from `mkcard.py`.
*Gate: `Loaded OK`, then a `username:` prompt, then a shell over USB-C.*

**Phase 4 — measure, then decide.** `perf_report` + `dry`, **≥8 runs** before any
claim (`perf-variance-is-cache-conflicts`). Compare against the OneChipBook's
15,060 best / 14,976 mean. Then choose: chase the clock, widen the buffers, or
spend the remaining logic on HDMI.

---

## 8. To resolve in the IDE

**Resolved 2026-07-27** (see `PSRAM_IP_SETUP.md` §3 for the derivation):

1. ~~One x8 channel or two?~~ → **Two**, via `PSRAM_HS_2CH`. Dq Width 8 per
   channel, `CS_WIDTH = 1`, `MASK_WIDTH = 4`. The core exposes **two fully
   independent user ports**, not one wide bus — see §2.3.
2. ~~`ADDR_WIDTH` semantics~~ → 21 bits per channel counting **16-bit words**
   over 4 MB (`2^21 x 2 B x 2 ch = 8 MB`). Kronos word address maps to `addr`
   shifted left one, `addr[0] = 0`. **MEASURED ON HARDWARE 2026-07-27 — no
   longer derived.** Reading successive addresses returned a 16-bit sliding
   window:

   ```
   BST =000055AA      addr 1 = [0000][55AA]
   BST =55AA33CC      addr 2 = [55AA][33CC]
   BST =33CC0000      addr 3 = [33CC][0000]
   ```

   Each step advances by exactly ONE 16-bit halfword inside the 32-bit beat,
   which is only consistent with a 16-bit word address. **So the capacity is
   8 MB, not 16 MB, and `address_size` stays 21** — question 8a is closed and
   the free-memory upside is not there.

3. ~~Legal `CLK_RATIO` values~~ → **no such option exists** for this device. The
   user clock is fixed at `memory_clk / 2` = **83 MHz**. `Initial Latency` is
   likewise fixed at **6** memory clocks (= 36 ns at 166 MHz), confirming the
   §2.4 arithmetic rather than leaving it assumed.
4. ~~`Burst Mode` options~~ → 16/32/64/128 offered; **32 chosen** = 8 Kronos
   words per burst-buffer entry (`burst_num = 8` in the generated params). Trade
   table in `PSRAM_IP_SETUP.md` §4a; revisit after phase 2 measures hit rate.
5. ~~`Fixed Latency Enable`~~ → generated as `"Fixed"` with `Initial_Latency = 6`,
   i.e. **72 ns per access**, deterministic. ~1 CPU cycle at 27 MHz more than
   variable latency would cost; revisit in phase 4.
6. ~~The generated instance's own logic cost~~ → **1,062 LUT + 62 ALU + 684 REG
   + 2 BSRAM.** Folded into the §4 budget, which it pushes to ~102%.

**§8 is closed.** The IP is generated at
`src/psram_ip/psram_memory_interface_hs_2ch/`, module
`PSRAM_Memory_Interface_HS_2CH_Top`, with `SIMULATION=false` as required.

### 8a. New questions the generated IP raised

* ~~**Actual capacity.**~~ **CLOSED 2026-07-27 by measurement: 8 MB.** `addr`
  counts 16-bit words, proven by the halfword-sliding read-back above, so a
  channel is 4 MB and the pair is 8 MB — matching Gowin's documented 64 Mb.
  `address_size` stays 21 and there is no free memory to collect.
* **`DISABLE_IO=true`.** The IP does not instantiate the pad buffers, so the top
  level must declare the `O_psram_*` / `IO_psram_*` ports itself (per the
  generated `_tmp.v` template). Whether the `.cst` also needs `IO_LOC` lines for
  them — the pins are internally bonded — surfaces immediately at place time.
* **The two channels are not PHY-symmetric.** `psram_param.v` sets
  `C0_Reverse_Clk="false" / C0_Diff_Clk="false"` but
  `C1_Reverse_Clk="true" / C1_Diff_Clk="true"`. Internal to the IP and nothing to
  configure, but a useful diagnostic: **if channel 1 misbehaves while channel 0
  is clean, suspect this rather than our logic.**
* **`shift_delay = 232`** is the generated calibration default — the value to
  sweep first if the phase-1 soak test is dirty.

### 8b. Synthesis warnings worth remembering

The IP synthesises with latches inferred inside it (`ns_memsync[5:0]`,
`flag_d[1:0]`) and several *"simulation mismatch possible"* notes — undriven
`recalib`, undriven `Cs_n`/`STEN[0]` on `psram_init`, an unconnected `freeze`
port. None are ours to fix. They do underline §6.2: **the `.vo` netlist is not a
trustworthy simulation model**, which is exactly why the plan verifies against a
behavioural model of the user-side contract and gates on hardware.

---

## 9. Footnote: the Tang Nano 20K

The GW2AR-18 has 20,736 logic units — 2.4x the 9K — plus 8 MB of *conventional*
SDRAM on ordinary IOs, which `sdram_controller.vhdl` would drive nearly
unmodified, *and* the same 64 Mbit PSRAM. The entire M3b feature set including
VGA and PS/2 would fit with room to spare, and none of §4 or §6.2 would apply.

`tang9k-card-design` records that there is no 20K on hand. Noted only so the
trade is explicit: the 9K port's difficulty is almost entirely the 8,640-unit
logic budget and the encrypted PSRAM IP, and both of those are purchasable
problems.
