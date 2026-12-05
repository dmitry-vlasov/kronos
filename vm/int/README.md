# vm/int — Kronos3vm, the software Kronos

The emulator is the reference oracle that the FPGA cores, the C toolchain and the
OS rebuilds are checked against.

- `SourceCode/`: the upstream Windows sources (`Kronos3vm.sln`, `.dsp`, `.vcproj`).
- `src/`: our portable copy, which CMake builds. All our fixes and switches are
  in `src/` only. A change made in `SourceCode/` is not compiled.

## Build and run

    cmake -B build && cmake --build build          # -> build/kronos_vm (needs SDL2)
    SDL_VIDEODRIVER=dummy build/kronos_vm XD0 XD1 [XD2]

- The VM boots from **disk index 1** (the second argument, the system volume).
- It opens every image **read-write**, and the OS writes to them. Boot copies.
- The console is stdin/stdout and must be a **pty** (a pipe does not work).
- The tracked images are `excelsior/xd/xd0.dsk` and `xd1.dsk`: the
  December-2025 world. The C bridge in `toolchain/pcc/bridge/bin` (used by the
  ANSI world `crts/build3`, DOOM and Metamath) is keyed to this world.
- The K&R world's bridge (`toolchain/pcc/ktool/bin`) is keyed to the older
  Feb-2001 world. That image is not on master: it is the untracked repo-root
  `xd1.dsk`, and on branch `tang-nano-9k-port` it is `git show c0756a5:xd1.dsk`.

Switches (environment variables): `KRONOS_YEAR`, `KRONOS_SLIP_PTY`,
`KRONOS_WATCH`, `KRONOS_LASTW`, `KRONOS_TRACE_COPY`, `KRONOS_LOWWRITE`,
`KRONOS_MEMTRACE` (+ `KRONOS_MEMTRACE_N`), `KRONOS_OPHIST` (`SIGUSR1` dumps a
section), `KRONOS_PROF` (per-module/PC instruction counts, `apps/doom/prof.py`) and
`KRONOS_FILL`. Most are described in `doc/KRONOS-EXCELSIOR-HANDBOOK.md` 5.2.

## tools/

| file | what |
|---|---|
| `vmdrive.py` | Boots the VM headless on a pty, logs in (`KUSER`, default `guest`; `PASS`), sends the `;`-separated `CMDS` one by one, waits for the prompt (`WAIT` s each), detects OS death, writes the console to `LOG` and trap dumps to `LOG.err`. `YES=1` answers `?` prompts. **`XD0`/`XD1` unset** = fresh copies of `excelsior/xd/xd0.dsk` and `xd1.dsk` in a temporary directory, deleted at the end. **Set** = that image is booted and may be written, so pass a copy. `XD2` = the third volume (default `<repo>/xd2.dsk` if it exists; empty = two disks). Used by `toolchain/pcc/rt3/closure.sh`, `apps/metamath/build_mm.sh`, `run_suite.py` and `worldbuild.sh`. The VM is killed without a cache flush: never trust a file that another boot produced. |
| `worldbuild.sh`, `mkoverlay.sh`, `overlays/` | Rebuilds the Excelsior world in the VM on a copy of an image and compares it byte for byte (Handbook 4.6). |
| `ophist_run.py`, `histrep.py` | Opcode histogram of one command (`KRONOS_OPHIST`), and its report (`toolchain/pcc/OPTIMIZATION.md`). `ophist_run.py` defaults `XD0`/`XD1`/`XD2` to the untracked `<repo>/xd*.dsk`, so pass them. |
| `cachemodel20k.c`, `cachemodel20k_v2.c`, `cachemodel_lines.c`, `cachemodel_dline.c` | The Tang Nano 20K cache/SDRAM models, run on `KRONOS_MEMTRACE` traces (`doc/PIPELINE.md`, ROADMAP directions 6 and 8). |
| `slippeer.py`, `test_slippeer_tcp.py`, `tcptest.sh`, `sizeserver.py` | SLIP/TCP: a user-space peer for `KRONOS_SLIP_PTY`, its self-test, an end-to-end `tget` test, and a probe for the size at which a NAT drops TCP data. |
| `../trace_dry.py` | Boots, runs a benchmark and keeps the memory-access ring trace. Its disks are the untracked `<repo>/xd0.dsk`, `xd1.dsk` and `xd2.dsk`. |
