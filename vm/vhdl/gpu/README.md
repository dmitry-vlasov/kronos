# vm/vhdl/gpu — the Kronos GPU and sound card on the Tang Nano 20K

Design: `doc/GPU.md`. Status: `doc/ROADMAP.md` direction 4 (step 2).

| directory | what |
|---|---|
| `probe/` | step 2b: the video return-path probe pair. `vid_probe_20k.vhdl` drives PCLK + HS + VS + VD[7:0] (1024x768@60, 64.8 MHz, four self-predicting worst-case bands); `vid_probe_ocb.vhdl` is the host end: samples on PCLK, shows the picture as grey on the DAC, counts mismatches per band and reports on the console UART once a second. `tb_vid_probe.vhdl` + `run_probe_sim.sh` = the GHDL proof (clean / one flipped bit / one stuck line); `build_probe.sh` builds both bitstreams with the provisional pins of GPU.md 10. |

Rules (from the roadmap): GHDL before silicon; the probes are SRAM-only on
both ends (no `kbus_alive`, so never in a flash); never flood the 20K's
console (its debugger wedges; only a power cycle revives it).
