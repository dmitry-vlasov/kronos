# vm/vhdl/gpu — the Kronos GPU and sound card on the Tang Nano 20K

Design: `doc/GPU.md`. Status: `doc/ROADMAP.md` direction 4 (step 2). **Deployed 2026-11-23: the console, the framebuffer scanout AND the bus DMA path are in the module's flash** (steps 2a-2c done, 2d first half and the node's DMA path done; next: the blitter, the text drawer, the host's VIRQ).

| directory | what |
|---|---|
| `card/vid_scan.vhdl` | step 2d: the framebuffer scanout engine (double line buffer, exact rational scalers, flip at vblank, registers 100h-108h on the 20K); `tb_vid_scan.vhdl` + `run_scan_sim.sh` run it on the real `sdram20k` (its line port) and the strict SDRAM model. |
| `card/gpu_dma.vhdl` | step 2d second half: the node's DMA path — bus channels 2 (addressed) and 4 (stream at DMA_ADR) out of kbus_regs' hardware-served packet interface into the SDRAM's write port; registers 0Ch-0Eh of the GPU block. `tb_gpu_dma.vhdl` + `run_dma_sim.sh` run it on the real controller and the strict model; `kbus/sim/tb_kbus_hw.vhdl` proves the register-block side with two real nodes. |
| `kronos/` | Excelsior programs: `gputest.m` (20K: regs, doom, full, flip, fill, text), `gpud.m` (20K: the GPU server on bus channels 2/3), `gpush.m` (host: status, doom [chunk=], stream, full, fill, scroll, text over the bus; `stream` = the DMA path, `chunk=` the host cost knob). Build: `vm/vhdl/kbus/kronos/build_kronos.sh out gputest.m`; push: `PORT=/dev/ttyUSB2 vm/uart/pushcod.sh /usr1/c2 out/gputest.cod`. |
| `card/` | step 2c, the card side: `vga_console.vhdl` + `font_rom.vhdl` (moved from the OneChipBook, unchanged), `con_rx.vhdl` (57600 8N1 receiver for CON_TX), `vid_console.vhdl` (console -> HS/VS/VD indexes), `vid_card_top.vhdl` (a bare console card for tests, SRAM only; `build_card.sh`). The Kronos-20K build includes the block (`WITH_VIDEO`, `tang_nano_20k/`). GHDL: `tb_vid_console.vhdl`, `run_card_sim.sh`. |
| `host/` | step 2c, the host side: `video_in.vhdl` (input registers on PCLK, palette M4K, registers 0x040-0x043, presence detector, fallback raster); in `onechipbook_kronos`'s build. GHDL: `tb_video_in.vhdl`, `run_host_sim.sh` (card console -> slot -> video_in). |
| `probe/` | step 2b: the video return-path probe pair. `vid_probe_20k.vhdl` drives PCLK + HS + VS + VD[7:0] (1024x768@60, 64.8 MHz, four self-predicting worst-case bands); `vid_probe_ocb.vhdl` is the host end: samples on PCLK, shows the picture as grey on the DAC, counts mismatches per band and reports on the console UART once a second. `tb_vid_probe.vhdl` + `run_probe_sim.sh` = the GHDL proof (clean / one flipped bit / one stuck line); `build_probe.sh` builds both bitstreams with the provisional pins of GPU.md 10. |

Rules (from the roadmap): GHDL before silicon; the probes are SRAM-only on
both ends (no `kbus_alive`, so never in a flash); never flood the 20K's
console (its debugger wedges; only a power cycle revives it).
