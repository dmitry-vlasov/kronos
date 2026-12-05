# drivers/gpu — the Excelsior side of the GPU / sound card

The programs that drive the card (`fpga/gpu`, design `doc/GPU.md`) from Excelsior on
both machines. Build each with the VM-based builder of `drivers/bus`:
`drivers/bus/build_kronos.sh out gputest.m` (the `.cod` lands in `out/`), then push it
to a board with `PORT=/dev/ttyUSB2 tools/uart/pushcod.sh /usr1/c2 out/gputest.cod`
(the 20K's console; `/dev/ttyUSB0` is the host's).

| program | machine | what |
|---|---|---|
| `gputest.m` | 20K | regs, doom, full, flip, fill, blt, bfill, bscroll, glyph, check = the DOOM buffers against the pictures' formula, igd, pal, vbl, text |
| `snd.m` | both machines | the host's test tone and receive counters, the card's sine / stream / mixer, GPU.md 8 |
| `igdfirst.m` | 20K | the IGD480 test picture through the original Screen + BMG |
| `pperf.m` | 20K | the perf counters at I/O 050h-057h around a benchmark |
| `vsync.m` | host | counts the VIRQ interrupts over n frames, an interrupt coroutine on vector 14h |
| `gpud.m` | 20K | the GPU server on bus channels 2/3: FILL/COPY through the blitter (`-s` = software), TEXT through the text drawer; started by the card's `rc.@` |
| `gpush.m` | host | status, doom [chunk=], stream, full, fill, scroll, print words..., type [n=], text over the bus; its pictures live in the staging window when the host has the DMA fill; `stream` = the DMA path, `chunk=` the host cost knob |
| `cpbench.m` | 20K | the cost of DOOM's frame copy into the GPU's memory and its parts (MOVE to RAM/FB, uncached stores by bank, loads) with the memory-path counters, per 16,000 words. 2026-11-30: 15.2 cycles a word = 4.8 ms a frame; `cpbench hw` = the HARDWARE copy (the cache's clean walk, I/O 058h, + a blitter copy out of RAM), checked word for word: 1.21 ms a frame against 4.99 |

The graphics software that runs on the card's IGD480 mode (ped, the software BMG, the
1988 games, bCAD, the `/etc` launchers) is under [`apps/`](../../apps).
