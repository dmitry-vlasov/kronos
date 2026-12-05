# Kronos + Excelsior iV — a working handbook

*How the system is put together, how it is deployed and extended, and how the
whole world is rebuilt. Written 2026-09-07 from the official manuals, the OS
sources, the emulator and FPGA sources, and the project notes. Every claim that
comes from code carries a `file:line` pointer (paths relative to
`excelsior/src` unless they start with `vm/`, `doc/` or `hw/`; in the
OneChipBook columns, `src/…`, `os_util/…` and `tools/…` are under
`vm/vhdl/onechipbook_kronos/`). Status statements were brought up to date
on 2026-12-05; dated entries are history.*

---

## 0. Why this handbook exists, and the three answers in one page

Two recent efforts stalled for the same reason: the SLIP/WiFi driver reached
the board but its clients could not see it, and the 2017 date ceiling could not
be lifted by patching one module. Both failures were caused by not having a
shared, explicit model of three things:

1. **Architecture** — how the OS is laid out, how it is deployed (what a
   bootable volume contains), how it is extended (drivers, servers, resident
   code), and how it reaches the hardware.
2. **"Build the world"** — a pipeline that can recompile *everything* from
   source, coherently, because Modula-X version keys are timestamps and any
   partial rebuild breaks the world.
3. **Doing it on the Kronos itself** — the OS ships its own build scripts and
   compiler; nothing on the host can substitute for `mx` + `config`.

The short answers:

- **1. Architecture.** Excelsior iV is a single boot image (`SYSTEM.BOOT`,
  inode 1 of the root volume) holding the kernel modules, plus a partition of
  "resident" utility code files and a list of boot-time (IPR) tasks taken from
  `/sys/system.cnf`. Everything else is loaded from `.cod` files on demand,
  along the `BIN` path, by a dynamic linker in the kernel (`osLoader`) that
  checks timestamp version keys. Every task has its own memory *area* and its
  own instance of every module it uses unless the module is (a) in the kernel
  image or (b) a *unique* module already instantiated in an *ancestor* task.
  Drivers and file-system servers are ordinary tasks that register procedure
  values in kernel-owned, name-keyed registries (`define_driver`,
  `define_filesys`); clients reach them through `/dev` nodes and `mount`, and
  the driver code runs *in the client's process*. Hardware is reached through
  three M-code opcodes (`io0/io1` = `inp/out` on a 12-bit register page,
  `io2` = the disk/clock request) and a vector table of process descriptors.
  The FPGA emulates the **Kronos3vm** device model, not a real Kronos 2.6.
  Details: §1–§3.
- **2. Build the world.** The OS's own scripts already form the pipeline:
  `sys/def.sh` (definitions → `.sym`, in dependency order), `sys/comp.sh`
  (implementations → `.cod`/`.ref`), `sys/cpbin.sh` (install), `sys/all.@`
  (`config system -mc …; config -b /dev/xd1 system; boo /dev/xd1`). The
  December-2025 upstream release *did exactly this* and the result is the
  `excelsior/xd/xd1.dsk` at HEAD (Time with `LAST_YEAR = 2053`). Since
  2026-09-12 the board runs that December world (128-column console, re-keyed
  C bridge, net kernel; `doc/MIGRATION-RUNBOOK.md`). The
  rule that governs everything: **recompiling a `.d` mints a new key; every
  importer, transitively, must then be recompiled in the same pass, and the
  boot image regenerated.** Details: §4.
- **3. On the Kronos itself.** Yes — that is the only place it can be done.
  `mx`, `config`, `boo`, `mas` and the scripts live on the system volume; the
  VM (`vm/int`) is the safe rehearsal machine and the board the target. What
  is missing is not knowledge but tooling: a host driver that runs the chain
  inside the VM as `su`, answers the `?` prompts, and harvests the result; and
  a way to reconcile the git tree with the sources actually on the image
  (they differ). Details: §5–§6.

---

## 1. The documentation map

### 1.1 What is in the repo

Two editions of the official manuals are checked in. Both are UTF-8, CRLF,
with troff-like `.HEAD/.TAIL/.PAGE` directives.

| Set | Where | What it is |
|---|---|---|
| **A — the 1988 Excelsior-II edition** (9 files, also rendered as `doc/*.pdf` — local only, not in git) | `excelsior/src/doc/` | `adm` (1990, administrator), `ar1`–`ar3` (processor architecture, the M-code interpreter in Modula-2, instruction reference, "Kronos in pictures"), `lib` (definition modules with commentary), `pr` (the *m2* programming system), `shell` (the old `sh`), `util1`/`util2` (the 1988 utilities: `m2`, `abs`, `mkboot`, `up`, `sp`, …). |
| **B — the 1991/92 Excelsior-iV edition** (10 files) | `excelsior/src/users/filippov/doc/` (see its `read.me`); the five files set A lacks are also copied to `doc/` as `sys1`–`sys4.doc`, `util.doc` and rendered as `doc/*.doc.pdf` (2026-09-07; the PDFs are local only, not in git) | `sys1`–`sys4` = *Руководство по ОС Excelsior* (three books, 250 pages: beginners; the `mx` compiler and the `shell`; **file subsystem, disk format, device drivers**; graphics/windows) and `util.doc` = the 1992 utilities reference **with `config`, `boo`, `mknode`, `human`, `mou`, `mx`, `vx`, `pm`, `mshell`**. `adm`, `ar1-3`, `lib` are byte-identical to set A. |

**Set B is the edition that matches the sources** (`mx`, `config`,
`system.cnf`, `BIN/SYM/mxOUT`, `shell root=`, `profile.@`). Set A's
`util1/util2/shell/pr` describe the 1988 world (`m2`, `mkboot`, `up`, `path`)
and mislead if taken literally. The chapters that answer this handbook's
questions:

| Question | Manual and chapter |
|---|---|
| Driver model (`def_drv`/`rem_drv`, three driver types, the REQUEST record) | sys3 Part 10 + `lib.doc` defRequest |
| `config` flags and the `.cnf` grammar; `boo` | util.doc `config` (l.704-811), `boo` (l.531-557) |
| The 17-step recipe for a bootable volume | adm.doc ch. 1 |
| Shell start-up (`shell root=` runs `profile.@` and exits; `-home` = login session), code-file search, `{+mod}`/`{-mod}`/`{=mod file}`, environment parameters | sys2 §7.6.1, §7.3.5, §7.7 |
| Compile order and version conflicts; the compiler environment `SYM mxTEXT mxOUT mxERRLIM mxCPU mxFLAGS` | sys2 §5.2.5–5.2.7 |
| Disk layout (block 0 booter, block 1 superblock, inode 1 = `SYSTEM.BOOT`) | sys3 Part 9 |
| BIO (file API), device files, `mount`, `mknode`, `doio` | sys3 Part 8 |
| M-code, process descriptor, interrupt numbers, `TRA`/`TRAP` | ar1 Parts I–II, ar2 |

What the manuals do **not** contain: the `.sym`/`.cod`/`.ref` formats (sys2
§5.4.3 says "read the comments in coolSym / visCode / xRef" — i.e. the
sources), `define_filesys` and the pluggable file-system descriptor, the
loader's sharing rules, any interrupt-registration API (drivers write the
vector table directly), the `$ ROOT` and `$ CASH ASYNC` configuration lines,
and the `cpu=`/`RES=`/`-R` options of `config`. Those are reconstructed from
the sources in §2.

### 1.2 What is on kronos.ru

<https://www.kronos.ru/documentation> hosts set B as PDFs
(`/sites/default/files/SYS.DOC_.pdf`, `UTIL.DOC_.pdf`, `ADM.DOC_.pdf`,
`LIB.DOC_.pdf`, `AR.DOC_.pdf`) and one document the repo does not have:
**`AR.ENG_.pdf` — the architecture manual in English** (89 pages: the M-code
interpreter, the full instruction set, `TRANSFER`/`TRAP`, the interrupt
numbers, `IO0..IO7`). The literature page has the 1986–92 papers; the useful
ones are *Symfiles as the OS interface* (1987, why `.sym` carry compile
times), *KRONOS: a processor family for high-level languages* (1989, the
2.2/2.5/2.6 line, process descriptor, interrupts as process switches) and the
workstation paper (1988, the four design principles: openness, modularity,
integrability, interface convenience). *Kronos in multiprocessor systems*
(1986) is about the Kronos-P2.5 channel model and says nothing about
Excelsior internals.

### 1.3 This repository's own documents

`README.md` (overview), `doc/ROADMAP.md` (the status of every development
direction — start there), `doc/MIGRATION-RUNBOOK.md` (what was done to the
board in 2026-09), `doc/BUS.md` (the interprocessor slot bus),
`doc/GPU.md` (the Tang Nano 20K as GPU / sound card), `doc/PIPELINE.md` (the
20K's pipelined core), `doc/CARRIER-WIRING.md` and `hw/carrier20k/README.md`
(the 20K's carrier), `vm/vhdl/onechipbook_kronos/README.md` (build, flash,
SD card, the clock), `vm/vhdl/onechipbook_kronos/doc/DESIGN.md` (the port's
design and bring-up story; note its "console is memory-mapped at 0x7F000"
section is superseded by the DL11 `out` path),
`vm/vhdl/onechipbook_kronos/doc/ONECHIPBOOK_PINOUT.md`,
`vm/vhdl/onechipbook_kronos/doc/SUSPEND_TO_RAM.md`, `vm/uart/README.md`
(console and file transfer), `vm/pcc-host/{README,OPTIMIZATION,ANSI-FRONTEND,MX-STUDY}.md`
and `vm/pcc-host/rt2/BOOTSTRAP.md`, `rt3/BOOTSTRAP3.md`, `rt3/board/README.md`
(the C toolchain bootstraps), `vm/vhdl/onechipbook_kronos/os_util/README.md`
(the board utilities), `vm/vhdl/gpu/README.md`, `vm/vhdl/kbus/README.md`,
`vm/doom/README.md`.

---

## 2. The system, from the CPU up

### 2.1 The Kronos machine model (what the OS assumes)

Kronos is a 32-bit, **word-addressed** stack machine executing M-code (a byte
stream; `ar1` Part II is the reference interpreter and "also the
specification of the microprograms"). What the OS relies on:

- **Process descriptor.** Seven words at `P`: `G, L, PC, M, S, H, T`
  (`sys/os/osKernel.d:32-42`; `vm/int/src/VM.cpp:266-289`). `G` = the
  module's global frame, `L` = local frame, `M` = interrupt mask, `S/H` =
  P-stack top/limit, `T` = trap number. `mem[0]` holds the current `P`,
  `mem[1]` the `P` saved at the last switch.
- **Coroutine switch.** `tra` (opcode `85h`) = `Transfer(to, from)`:
  `mem[from] := P; P := mem[to]` (`VM.cpp:217-224`). Every interrupt or trap
  `n` is *the same thing*: `Transfer(2n, mem[2n+1])` — word `2n` points at
  the handler's descriptor, word `2n+1` says where to save the interrupted
  one (`VM.cpp:356`; FPGA `src/Kronos.mkas:468-472`; 2.6 firmware
  `fw/2.6vm/kr6main.mas:9-26`). **A driver installs itself by writing those
  two words** (`sys/drvvm/SIOqqBUS.m:224-225`).
- **Masking.** `M` bit 0 gates all device interrupts (`0Ch..3Eh`), bit 1 the
  timer (`01h`), bit 31 the software traps (`≥ 3Fh`, folded to vector `3Fh`
  with the real number in `P+6`). The OS only ever toggles bits 0 and 1
  (`osKernel.m:33-34`, `SIOqqBUS.m:63-64`).
- **Fixed numbers.** `01h` timer, `03h` memory violation, `04h` power,
  `07h` unimplemented instruction, `0Bh` debug, `0Ch..3Eh` devices, `40h`
  P-stack overflow, `41h` integer overflow, `47h` HALT, `49h` invalid
  instruction, `4Ah` bounds, `4Ch` E-stack over/underflow (the one the aopt
  R10 bug produced), `4Dh` abort, `4Fh` illegal parameter
  (`sys/def/defErrors.d:78-93`; ar1 §4.1).
- **Timer.** 50 Hz on vector 1; `tick = 20 ms`; the kernel's `Clock`
  coroutine rotates the ready ring and bumps `time` every 50 ticks
  (`osKernel.m:861-921, 1447-1452`).
- **I/O opcodes** (`sys/pure/lowLevel.d`; `defCodes.d:82-91` records that the
  numbers moved between Kronos generations):

  | opcode | name | OS use |
  |---|---|---|
  | `90h` `io0` | `inp(reg)` | read a device register; `SIOqqBUS.m:67`, `booXD.m:17`, `rtcset.m:16` |
  | `91h` `io1` | `out(reg, w)` | write a device register |
  | `92h` `io2` | `diskop(op, unit, sector, adr, len)` | **the disk and the clock**, `XD.m:27-28`, `booXD.m:84-85` |
  | `82h/83h` | `getm/setm` | interrupt mask |
  | `84h` | `trap` | software interrupt |
  | `85h` | `tra` | transfer |
  | `86h` | `tr` | test-and-reset (mutex) |
  | `87h` | `idle` | wait for interrupt |
  | `0FAh` | `activ` | push `P` |
  | `0FCh` | `sys` | CPU identification (`lowLevel.m:73-74`) |

  Registers are named PDP-11 style: a CSR *byte* address in octal, halved by
  the driver (`kcsr := csr DIV 2`, `SIOqqBUS.m:211-217`), so the console
  `177560b` is word register `0FB8h..0FBBh` (RCSR, RBUF, XCSR, XBUF). The
  interrupt parameter is likewise a vector *byte* address: `60b` → ipt `0Ch`
  → words `18h/19h` (`trap DIV 4 * 2`).

- **Memory size.** Nowhere a constant in the OS: the booter probes RAM in 64
  K-word banks (`booXD.m:101-114`) and stores the top at word `88h`
  (`booXD.m:176`), which the kernel reads back (`osKernel.m:1333`). `KB`
  means 256 words throughout the OS sources.

### 2.2 The three machines

| | Real Kronos 2.6 (WS / Q-bus) | **Kronos3vm** (`vm/int`) | **OneChipBook** (`vm/vhdl/onechipbook_kronos`) |
|---|---|---|---|
| Microcode | `fw/2.6ws/*.mas`, `fw/2.6vm/*.mas` (the *paged-VM* experiment), assembled by the Excelsior `mas` utility | none (C++ interpreter, `VM.cpp`) | `src/Kronos.mkas`, an independent 40-bit microprogram assembled by `vm/vhdl/5.0/cpu/mkas.py` (a Python re-implementation of the lost Java tool) |
| Disk | Q-bus controllers (`drv6`, `drvws`) | **`io2` opcode** on host files, one per argv word; **boots from disk index 1, sector 0** (`Kronos3vm.cpp:119-123`) | `io2` on MBR partitions (unit N → partition N+1); the boot block comes from unit 0 (`sd_disk_controller.vhdl:475-489`) |
| Console | serial line, `SIOqqBUS`/`SIOws` | DL11 at `0FB8h`, ipt `0Ch` (`Kronos3vm.cpp:65`) | the same DL11 (`src/dl11_console.vhdl`), 57600 8N1 on the DB9; its TX stream is rendered on the 20K card (CON_TX, `vm/vhdl/gpu/card/vga_console.vhdl`) and returned to the host's VGA through `vm/vhdl/gpu/host/video_in.vhdl` (since 2026-11-22); PS/2 injected into the receiver |
| Second line | — | `sio3` at `0FC4h` = `177610b`, ipt `12h`; **pty-backed with `KRONOS_SLIP_PTY=1`** (TCP lines do not work on Linux) | `0F0h..0F3h` = `740b`, `cpu_ireq(2)` → ipt `12h` (`OneChipBook.vhdl:515,639-654`) |
| Clock | none | `io2` op 6 from the host, **year pinned to 2017** unless `KRONOS_YEAR=real|NNNN` (`VM.cpp:2376-2403`) | `io2` op 6 from the DS3231 via `i2c_rtc`, valid 2000..2053 (year = 2000 + BCD; `YEAR_MAX` 2053 since e9cbe65), else fallback date; set through `30h..36h` (`os_util/rtcset.m`) |
| RAM | up to 4 MB (2.6ws map in `fw/2.6ws/kr6.def:37-56`) | `MemorySize = 1E0000h` words = 7.5 MB, capped below the IGD480 aperture at `1F0000h` (`Kronos3vm.cpp:131`) | `RAM_TOP = 7F0000h` words = 31.75 MB, 23-bit bus; the 60 K-word gap below the I/O page is reserved (DOOM card) |
| I/O page | Q-bus adapter windows `683800h/783800h` (`kr6main.mas:1314-1325`) | 12-bit register space, one device per 4 registers (`SIO.cpp:128-136`) | `7FF000h + reg`, uncached (`Kronos.mkas:1358-1368`, `DataCacheFM.vhdl:420`) |
| Instruction set | 2.6ws = the full "P4.0" set | superset: + `io2..io4`, `rcmp`, `wmv`, `bmv` | the VM set minus `bmv`, `for1/for2`, `bbu/bbp/bblt`, `bmg`, `usr`, `nii` (trap 7). The OS utilities and the toolchain do not use them; **`netKernel.m` did** (`bmv` for its byte copy — found on the board 2026-09-12 as `TRAP(7h)` in the first `slsend`; its `move` is now a Modula loop). Extra: SYS 10h-17h (the DOOM drawers, FixedMul/FixedDiv; `src/Kronos.mkas:1411-1755`, the ROM is shared with the 20K) |

**The FPGA emulates the VM, not a Kronos 2.6.** `DESIGN.md:17-61` says so,
and every RTL header repeats it ("VM-compatible", `sd_disk_controller.vhdl:11`,
`dl11_console.vhdl:5-15`). The consequence is exactly what makes development
possible: a driver written against the VM's device model needs only its
`csr`/`trap` numbers changed for the board (`os_util/NETslip.m:16-22`), and the
`sys/drvvm` driver family is the *only* hardware-specific code in the OS.

A fourth machine, the **Tang Nano 20K** (`vm/vhdl/tang_nano_20k`), runs the
same OneChipBook microcode ROM on a pipelined fork of the core
(`doc/PIPELINE.md`), boots its own December world from its own microSD, and is
bus node 1 and the host's GPU / sound card (`doc/GPU.md`, `doc/BUS.md`,
`doc/ROADMAP.md`). This handbook's device tables describe the OneChipBook.

### 2.3 Kernel objects: area, process, task

Three objects, all defined in `sys/os/osKernel.d` and implemented in
`osKernel.m`:

- **Area** (`osKernel.d:71`; `.m:1006-1026`) — a memory arena. All RAM is one
  free list (`common`) carved into blocks of ≥ 256 words; an area owns
  blocks. `ALLOCATE(area, a, words)` serves small requests from the area's
  work blocks and gives large ones their own block; `new(area)` allocates the
  descriptor from `system` (task0's area); **`delete(area)` returns every
  block at once** — this is how a dead task's memory is reclaimed
  (`.m:1245-1277`).
- **Process** (`OS_descriptor`, `osKernel.d:117-134`) — a coroutine wrapped
  in scheduling state: status (`new/ready/suspended/wait/brk_wait/aborted`),
  priority, `guard` (uninterruptible while > 0), a `halt` signal, its
  workspace, its task, its node in the process tree. `make_process(proc,
  base, size)` allocates the workspace **from the current task's area**
  (`.m:1822-1841`). `new_process` (`.m:64-112`) is the bare hardware
  coroutine used by interrupt handlers. `os.suspend(os.active(), -1)` parks a
  process for ever — the idiom drivers use to "register and sleep"
  (`XD.m:110`, `MSDOS.m:1629`).
- **Task** (`task_rec`, `osKernel.d:85-105`) — the unit of loading,
  ownership and memory: `{id, user, area, env list, header process, main
  process, finalisers, ipr flag, 16 signals (start/stop/kill/ipr/suspend/
  resume in and out), mucode, loader}`. `create(task, father)` does
  `new(area)` and starts a *header* coroutine that supervises the task
  (`.m:1911-1985, 2033-2161`): on `stop` it aborts the process subtree, runs
  the finalisers and signals `out[stop]`; on `kill` it kills the children,
  unlinks, and queues the task for `task_manager`, which `delete(area)`s it.
  **task0** is the kernel: id 0, area = `system`, `opens = 999999`
  (`.m:1414-1435`).

Synchronisation is by signals (counter + queue; `send/wait/alt_wait/
broadcast`, `.m:601-769`) and re-entrant mutexes (`.m:774-856`). Scheduling
is a ready ring rotated by the `Clock` coroutine; `prio < 0` processes are not
preempted.

The library layers on top: `sys/lib/Tasks.m` (`create` = `os.create` +
`load` + environment copy from the **creating** task, `.m:376-464`),
`sys/lib/Execute.m` (what the shell uses: resolve `x` → resident? → `x.cod`
in BIN → `x.sh`/`x.@` in ETC; papa = the task named by env `BASE` or the
shell itself; stack = env `STK` KB, default 4; `&` = close immediately and
report `awake`, `.m:419-771`), `sys/lib/tskEnv.m` (`become_ipr`, `final`,
`exit`, the environment).

### 2.4 Code files and the loader

**The `.cod` format** (`sys/def/defCode.d:12-56`): a 16-word header —
`vers` (low byte = format version, bit 8 = `check_time`, bits 24..31 = cpu),
**`def_time`** (the module's version key), `imp_time`, `str_size`,
`code_size`, `min_stack`, `add_stack`, `glo_size`, `no_exts` (imports + 1),
`no_proc`, `no_mg`, `size`, `language`, `tag` (`MODULE name[1]` → 1 =
*unique*), `usercode` — then the string pool (starting with the module
name), the procedure table + code, the multi-global table, and the **import
list: one word = the imported module's key, then its name**
(`osLoader.m:120-135`). `mx` writes `02000102` (version 1, time-checked,
cpu 2; `mxGen.m:2193`); the C linker writes `02010002` (check_time **off**;
`vm/pcc-host/doasm/clink.c:694`). A file that does not start with
`02 01 00 02` (`02000102` little-endian) is not a Modula code file — the
sanity check that would have caught the 2026-09-06 block collision at once.

**Where code comes from** (`osLoader.lookupModule`, `osLoader.m:105-118`):

1. the task's own loader record, then each ancestor's (`t.papa, …`): first
   the `nodes` (code added by the `load` utility, no globals), then the
   `entry` list (instantiated modules, with their `G`);
2. `lookupSystem`: the boot image's **INIT list at word `84h`** (kernel
   modules, with `G`) and then the **CODES list at `87h`** (resident utility
   code, no `G`);
3. only then the caller's callback: for boot-time tasks `system.m:31-42`,
   which is resident-only and **quits the machine** with `code file absent`
   otherwise; for everything else `Tasks.lookup` (`Tasks.m:241-276`): the
   alias table (`-name` force disk, `+name` share the ancestor's instance,
   `=name file`), then `bio.lookup(BIN, "name.cod")` along the **`BIN`
   environment path** — `no such entry` (`8Fh`) if absent.

**What is checked** (`osLoader.check_code`, `.m:137-166`): the format
version (`illegal version`), the cpu byte against `low.cpu_vers` (`illegal
cpu version`), the name in the pool against the requested name
(`"x"#"y"`), and — if the imported code has `check_time` set and the
importer recorded a key ≥ 0 — **the importer's recorded key against the
imported module's `def_time`**: `recompile "<older>": time conflict with
"<newer>"`, error `data inconsistency` (`8Bh`).

**What is shared** (`.m:230-236`): an instance found up the ancestor chain
or in the kernel is reused only if the module is unique (`tag = 1`), or a
`+name` alias was given, or the instance belongs to this very task.
Otherwise **the task gets its own instance**: a local DFT of `glo_size`
words, `G = lDFT + no_exts`, `G^ = F`, `(G+1)^ = string pool`, and the
module body is queued to run in post-order on the task's starter
(`make_init`, `.m:260-299`). Two sibling tasks under task0 therefore never
share a module's globals unless that module is in the kernel image — the
fact at the root of the NETslip failure (§2.10).

`load` (`sys/util/major/load.m`) adds code files to a running task's
`nodes` (default task0) — code only, no globals. `link` (`link.m`) is a
*static* pre-linker that folds a program's imports into one `.cod`
(it treats key 0, not −1, as "no key").

### 2.5 Version keys — the rule that governs every rebuild

The key of module `X` is **`def_time`: the OS clock reading when `X.d` was
compiled** (`mxPars.m:1357`). It is stored in `X.sym`'s header
(`coolSym.d:88-94`) and its first `import` atom, copied into every `.sym`
that imports `X` (`mxSym.m:99-105`), written into `X.cod`'s header and into
the import list of every `.cod` that imports `X` (`mxGen.m:2194, 2218-2228`).
Compiling `X.m` **does not change it** (`mxPars.m:1358-1360` reads the
existing `.sym`); only `imp_time` moves.

Three checks use it:

| Where | Rule | Message |
|---|---|---|
| `mx`, reading a sym (`mxSym.m:493`) | `key > clock` | `Приходите после <date>` ("come back after") — the machine clock is behind the sym |
| `mx`, reading a sym (`mxSym.m:494-497`) | the same module already seen with a different key | fault 78, `Конфликт версий (по времени компиляции)` |
| loader (`osLoader.m:156-162`), `config` (`config.m:178-214`), `link` (`link.m:191-194`) | importer's recorded key ≠ imported `def_time` | `recompile "X": time conflict with "Y"` / `timecheck("X"): data inconsistency` |

Therefore:

- **Recompile `X.d` → new key → every `.sym` and `.cod` that imports `X`,
  transitively, is now inconsistent and must be recompiled, definitions
  first in dependency order, then implementations; and the boot image must
  be regenerated if `X` or any importer is in it.** A lost `.sym` cannot be
  regenerated with the old key.
- Recompiling an implementation only is always safe.
- A **new** module changes no key and can be added freely (this is why
  `NETslip` could be built on a shipped world).
- The C toolchain sidesteps the check by writing `FFFFFFFF` (−1) as the key
  of every Modula import (`vm/pcc-host/rt/lnk.c:733-737`), so C programs are
  insensitive to Modula keys — but the bridge modules `k_run`/`c_run`
  themselves are Modula and **are** keyed against `BIO`, `Heap`, … (see
  `bridge-rebuild-recipe` in the notes: rebuild only the four bridge units,
  never the library `.d`s).

`config -l system` prints every module's `d<date> i<date>`; the first word
after a `.cod`'s multi-global table is its first import key.

### 2.6 The boot chain

1. **Block 0** of the boot volume holds a ≤ 4 KB "ice" booter made by
   `config -m booXD` + `config -I /dev/xdN booXD` (or `-B`;
   `config.m:1785-1919`). Its layout is the process model itself: words 0
   and 1 = 6, words 6..12 = a process descriptor whose `PC` is the module
   body of `booXD`, then its code and a one-entry DFT. The CPU's warm
   restart (`rs_mode = "01"` on the FPGA; `Transfer(0,1)` from the console
   microprogram on real hardware) simply resumes that process. The VM reads
   the block from disk index 1 (`Kronos3vm.cpp:119-123`); the board from
   unit 0 (`sd_disk_controller.vhdl:475-489`). `sys/booXD.boot` (1780
   bytes, 2001-02-11) is the built product on every image.
2. **`booXD`** (`sys/drvvm/booXD.m`): probes memory, mounts unit 0, then
   **hard-codes `boot_device := "xd1"`** (`:208-209`), reads block 2 of xd1
   (the first inode block), takes **inode 1** (16 words in), and loads the
   file's blocks — by the inode's own block list, not by name — to word
   `4000h`, refusing if it would not fit (`:116-159`). It stores the memory
   top at `88h` and `"xd1"` at `89h`, fabricates a three-instruction process
   (`move, tra, quit`) that moves the image to word 0 and transfers into it
   (`:169-199`). `boo` (`sys/util/major/boo.m`) is the warm re-boot with the
   identical stub: it reads a `.boot` file or a device's first 4 KB, sends
   `POWER_OFF` to every device, and starts it.
3. **`SYSTEM.BOOT`** is the `config` image (`config.m:36-38`):

   ```
   0..9Fh  HEAD | 90h PROC0 | kernel modules | UTIL: ipr records, codes | boot stack | multi-globals | FREE
   ```
   HEAD words: `83h` IPR list head, `84h` INIT list head, `85h` FREE (start
   of the kernel memory pool), `86h` UTIL, `87h` CODES list, `88h` MEMTOP
   and `89h` BTDEV (set by the booter), `8Ch` assembly time, `90h..96h` the
   boot process (`config.m:23-34`). The boot process's hand-assembled code
   walks the INIT list and calls procedure 0 (the body) of each kernel
   module in import post-order, `system` last (`makeinitcode`,
   `config.m:273-299`). Kernel bodies therefore run before any task exists.
4. **Kernel init** (`sys/os/system.m` imports `osKernel, osLoader, Users,
   osFiles`; `--IMPORT osNet` is commented out at `:17`): `osKernel`
   (`.m:2216-2230`) sets the mask, builds the memory pool from `FREE` to
   `MEMTOP` (plus any `$ MEM addr size` parameters), creates task0, the
   idle process, the `Clock` on vector 1 and the `interrupt` process on
   vectors `2..3Fh`; `osFileSystem` (`.m:3819-3844`) parses `$ CASH MEM n`
   / `$ CASH addr n` / `$ CASH SYNC` and `$ ROOT dev` (**`$ CASH ASYNC` is
   not a keyword and is silently ignored**), starts the sync process,
   redirects `os.print` to any `SYSLOG*` terminal driver, and registers the
   native file system as `"EXC"`. **The root is mounted lazily** on the
   first `open` (`.m:2447-2454`), which is why `$ ROOT xd1` may name a
   device whose driver only starts later.
5. **`system`'s body** (`system.m:118-123`): interrupts on, then `run_new`
   walks the IPR list at `83h`: for each `system.cnf` line it creates a task
   under task0, loads it **from resident code only** (a missing module
   prints `code file absent: "X"` and quits the machine — the 2026-09-06
   "NETslip as a boot task" failure), sets env `ARGS`/`NAME`, starts it, and
   **waits until the task either calls `env.become_ipr` or stops**
   (`:45-73`). The `&` in the `.cnf` line is recorded but never read by this
   kernel; the hand-off is the IPR signal every driver sends right after
   registering (`XD.m:109`, `TT2ANSI.m:507`, `shell.m:252`). Finally the boot
   process becomes `task_manager`, the reaper.
6. **The shipped `system.cnf`** (`sys/system.cnf`; on the board's xd1 the
   same three tasks):

   ```
   [20] TT2ANSI &        -- tty0/key0/SYSLOG0 on the console DL11 (csr 177560b, trap 60b)
   [20] XD xd0 &         -- registers xd0..xd7 (the argument is unused, XD.m:101-108)
   [20] shell root='/' & -- runs /profile.@ and exits
   $ ROOT xd1
   $ CASH MEM 256K
   $ CASH ASYNC
   ```
   `shell root=dir` (`shell.m:251-253, 86-98`) becomes IPR at once, sets
   `CD`/`HOME`, runs `profile.@` from that directory and reads the console.
   The image's `/profile.@` starts the terminals, `MOUSEqq`, `IGD480` and
   two `login`s; `sys/profile.@` in the tree is a maintenance profile
   (`su; fschk; fsdb`). **`login`** (`login.m`) loops on `username:` with a
   4-second inter-key timeout, checks the kernel's user table (loaded from
   `/etc/PASS.WD` by `human -i`; `su` and `sys` have empty passwords,
   `guest` is unprivileged), and creates the user's shell **as a child of
   task0** with `[n]` KB of stack. `shell -home dir` then runs
   `$TTY_up.@` and the user's `profile.@`.

### 2.7 `config` and system generation

From `sys/util/major/config.m` and util.doc:

| Command | Effect |
|---|---|
| `config -m system [cpu=N] [stack=N] [RES=N]` | build `system.boot`: `system.cod` plus its transitive imports found along **`BIN`** (`:154-229`), a global frame and DFT per module, the INIT order, the boot process |
| `config -c system [cnf=name] {extra codes}` | read `system.cnf` and insert the UTIL partition: `[stk] util [args] [&]` lines become IPR records (with their `.cod` and non-kernel imports copied into the CODES list), `$ text` lines become parameter records; extra command-line words are appended as resident codes. `-mc` combines both |
| `config -b <root-dir\|dev> system` | copy `system.boot` over `SYSTEM.BOOT`, **asserting it is inode 1** (`:1761-1765`), after a `?` prompt |
| `config -B dev booter` / `-I dev booXD` | write the cold / ice booter into block 0 |
| `config -l system` | list the image: modules with `d`/`i` times, IPRs as `[nK+nnnn] util args&`, codes with link counts |
| `config -r`, `-R [-f] [cnf=]` | strip / re-edit the configuration |

`cpu=N` defaults to `low.cpu_vers`, which in the shipped kernel is **2**
(the image's `lowLevel.cod` was built from `lowlevel7.m`, not
`lowLevel.m`), so a `02000102` header always passes; a `cpu_check("X"):
data inconsistency` on a file that should be fine means the file is not
what its name says.

`sys/all.@` is the generation script: `su`; `BIN=". /bin /usr/bin /ipr"`;
`/bin/config system -mc $1 … $9`; `/bin/config -b /dev/xd1 system`; `boo
/dev/xd1`. **`BIN` must be quoted** in a `.@` file. `allx.@` and
`all-clean.@` embed a fixed utility set into the image (a self-contained
rescue system); `b.@` = `boo system.boot` (test-boot without installing);
`sdf.@` diffs the built image against the installed one.

### 2.8 The file system, devices and servers

- **Volume** (sys3 Part 9; `osFileSystem.m:1933-1989`): 4096-byte blocks;
  block 0 booter; block 1 superblock (label, counts, block map, inode map —
  a set bit means *free*; a large volume's superblock spans 2 blocks);
  inode blocks from block 2 (16 words per inode, 64 per block); **inode 0 =
  root, inode 1 = `SYSTEM.BOOT`, inode 2 = `BAD.BLOCKS`**, created by
  `mkfs`. Short files keep ≤ 8 block numbers in the inode; `long` files use
  an indirect block. Directories are arrays of 64-byte nodes.
- **Device nodes.** `mknode /dev/xd1 xd1` creates an inode with
  `mode = escape` whose `ref[]` words hold the *driver name*
  (`osFileSystem.m:2598-2626`). Opening it calls `open_driver(name)` on the
  kernel's `ports` registry and yields a FILE whose reads and writes end in
  the driver's `doio`, **executed by the calling process** under the port's
  lock (`.m:2477-2493, 914-944`). A disk opened with the `fsys` flag mounts
  its superblock instead (`_root`).
- **Drivers** register with `fs.define_driver(name, host, drn, mode, doio)`
  (`osFileSystem.d:157`; `.m:420-478`): name ≤ 7 chars, `mode` ∈ `disk`,
  `tty`, `spec`; `host = name` means "allocate my own lock", another name
  shares that driver's lock. The port records `task := os.self()` and a
  finaliser marks the port dead when the task dies (`.m:533-547`). The
  registry lives in `os.system` and is global to the machine.
- **Requests** (`sys/def/defRequest.d`, sys3 Part 10): `REQUEST = {op,
  drn, res; ofs, buf, pos, len | disk spec | serial spec}`; ops `NOP 0, LOCK
  1, UNLOCK 2, READ 3, WRITE 4, WAIT 5, READY 6, CONTROL 7 (sub-code in the
  high bytes), GET_SPEC 8, SET_SPEC 9, POWER_OFF 10, FORMAT 11, SEEK 12,
  MOUNT 13, UNMOUNT 14`. Disk READ/WRITE: `ofs` = sector, `len` = sectors;
  serial: `pos`/`len` bytes, `len` returns the count not transferred.
- **File-system servers** register with `fs0.define_filesys(name, fsdesc0)`
  (`osFileSystem.d:104-140`; `MSDOS.m:1574-1618`), a method table
  (`openfh, makefs, mount0, …`). `mou dir dev fs=NAME` → `open_filesys(NAME)`
  in the `fsystems` registry (`no such entry` if the server is not running)
  → the server's `mount0` → the mount point becomes an alias to the foreign
  root, and every later operation dispatches on the FILE's method table in
  the client's process (`osFiles.m:117-140`). The server task must stay
  alive (its finaliser waits on the `halt` signal while mounted).
- **Everything else** (`Flist` of open files, the block cache `c_ring`, the
  task tree, the `traps[]` vector owners, the `Users` tables) is kernel state
  in `os.system`. Per task: area, environment, loader record (module
  instances), process tree, finalisers.

### 2.9 Worked examples from `sys/drvvm`

**`XD.m` (disk).** `doio` (`:53-90`) first does `diskop(TIME)` and
`tim.set_time` — **on every request** — then maps READ/WRITE to `diskop(4/5,
drn, ofs, buf, len*512)`, MOUNT/UNMOUNT to ops 1/2, GET_SPEC to the host's
spec or a synthesised one (`ssc = 9`, 512-byte sectors, size from
`GETSIZE4K`), and accepts SEEK/POWER_OFF/FORMAT/SET_SPEC as no-ops. Body:
`define_driver("xd0".."xd7", …, fs.disk, doio)`, `become_ipr`, sleep.

**`SIOqqBUS.m` (serial line) — the interrupt idiom.** `init(csr, trap)`
derives the four registers, probes RCSR bit 6, and installs a *hardware*
coroutine (`os.new_process(kdriver, …)`) into the vector pair (`:211-229`).
`kdriver` loops: read the byte from RBUF into a ring, and if the monitor
process is idle, swap the return path so that `transfer(kdrv, kipt)`
resumes the monitor instead of the interrupted process (`:155-178`). The
monitor (`:250-259`) enables receiver interrupts, **removes itself from the
scheduler with `os.suspend(os.active(), -1)`**, and from then on runs only
when the interrupt coroutine hands it the CPU; it decodes bytes and
`os.send`s a signal that readers block on. Output is polled (XCSR bit 7).
This — buffering in the interrupt coroutine, processing in a separate
signal-woken process — is the model for any interrupt-driven link driver.

**`TT2ANSI.m` (terminal).** Takes `tno csr trap` from `ARGS` (defaults `0
177560b 60b`), calls `sio.init`, registers `tty<n>`, `SYSLOG<n>` (sharing
the tty's lock — the `SYSLOG` prefix is what routes kernel messages) and
`key<n>`; `CONTROL` requests become VT/ANSI escape sequences (`ESC J`,
`ESC[50;1H` + LF, `ESC[1T`), everything else is forwarded to `sio.doio`.
`tt_reset` hard-codes 50 lines and, since 2026-09-07, **128 columns** in
the source (the VGA console is 1024/8 = 128 columns × 50 of the 768/14 = 54
rows); before that the shipped 80 was patched in the binary by
`tools/patch_columns.py`. `kc` now derives its layout width from the
terminal (`columns - 2`, which is the original 78 on an 80-column line)
instead of a constant. A terminal on the board's second UART is simply
`TT2ANSI 1 740b 110b`.

**`MSDOS.m` (FAT server).** Fills the method tables, `define_filesys("MSDOS",
…)`, `become_ipr`, sleeps; `MSDOS &` then `mou /mnt /dev/xd3 fs=MSDOS`.

### 2.10 Case study: why `NETslip` registered `sl0` and nobody could open it

`sys/net/netKernel.m` is `IMPLEMENTATION MODULE netKernel[1]` — a *unique*
module — and its body binds `marea := p^.task^.area` with `os.new(marea)`
commented out (`:371-396`). It was designed to be **part of the kernel**:
`sys/net/osNet.m` exists only to import `netKernel, netdrv, ip, udp, rpc,
nfs` into the boot image, and `system.m:17` shows the `IMPORT osNet` that
this build dropped. In the kernel, the body runs on the boot process,
`marea` is `os.system`, the finaliser is on task0, and `lookupSystem` hands
every task **the same `G`** — so `netdrv`'s registry `dque` (`netdrv.m:15-16`,
a plain module global) is one list for the machine.

Loaded by a shell task instead, the same code puts the arena in *that*
task's area, and — decisively — a sibling task that imports `netKernel` is
not a descendant of the first, so the loader gives it **a second, empty
instance** (§2.4). `open sl0: 143` (`no_entry`) is not a bug in NETslip;
it is the loader's sharing rule. Enabling `os.new(marea)` would only move
the buffers into a private arena and would not merge the instances.

Options that match the design (pick one):

1. **Put the stack back into the kernel** — `IMPORT osNet` in `system.m`
   (or a smaller `osNet` naming only `netKernel netdrv ip`), then
   `config -m`. Every task then shares one registry. This is what the
   original workstation did; it needs the full stack to compile against the
   current keys (they are leaves, so no cascade) and a regenerated
   `SYSTEM.BOOT`.
2. **Make the link a kernel-registered device** — `define_driver("sl0", …,
   fs.spec, doio)` from NETslip, and let the IP side open `/dev/sl0` (or
   `osFiles.open_dev`) and drive it with `doio`; both sides then share only
   kernel objects.
3. **One task** — driver, registry and clients as processes of a single task
   (`os.make_process`), exposing the service to other tasks only through
   kernel objects.

What cannot work: any design in which two sibling tasks expect to see the
same module globals.

**Option 1 is implemented and proven on the board (2026-09-12):** `system.m`
imports a reduced `osNet` (netKernel + netdrv + ip), the three modules are
compiled from `/sys/net` before `comp.sh` and land in `SYSTEM.BOOT`
(304 792 bytes); `NETslip` started from the shell registers `sl0`, and
`slsend` in another task opens it and gets `3/3 replies` from the ESP. One
hardware detail surfaced on the way: `netKernel.m`'s byte copy used the
`bmv` opcode, which the OneChipBook microcode lacks (§3.3); it is now a
Modula loop.

**The IP layer itself (2026-09-12, emulator).** `ip.m` turned out to be a
Kronos-only dialect: header fields little-endian, byte 0 written as `54h`,
checksum stored uncomplemented, and `definepath` never linking its path
(so no gateway route could work). With those corrected (network byte
order throughout, `udp.m` too), `slnet` binds the layer to `sl0`,
`ipping` gets echo replies through `ip.transmit`/`ip.install`, and `ntp`
made the first request from a Kronos to an internet server: an SNTP
answer from time.google.com, through `udp` instantiated in the client
task, the kernel's `ip`, `NETslip` and a user-space SLIP peer on the
emulator's pty (`vm/int/tools/slippeer.py`). Runbook §2.4 has the
programs, the build and the board procedure. A Modula-X detail worth
knowing for any of this code: `<<` and `>>` on a `BITSET` rotate.

---

## 3. The hardware interface (VM ↔ board)

### 3.1 Device map

| Device | OS view | Interrupt (ireq → ipt → vector words → OS `trap`) | Driver | VM | FPGA |
|---|---|---|---|---|---|
| Console DL11 | `csr 177560b` → regs `FB8h..FBBh` | board `ireq(0)` → `0Ch` → words `18h/19h` → `60b`; VM `Console con(0xFB8, 0x0C)` | `SIOqqBUS` + `TT2ANSI` | `Kronos3vm.cpp:65`, `SIO.cpp:19-56` | `src/dl11_console.vhdl`; `OneChipBook.vhdl:504, 689-700` |
| Link UART | board `csr 740b` → `0F0h..0F3h`; VM `177610b` → `FC4h..FC7h` (sio3) | both ipt `12h` → words `24h/25h` → `110b`; board `ireq(2)` | `os_util/NETslip.m` | `Kronos3vm.cpp:69,78-98`, `SIO_Pty.cpp` | `OneChipBook.vhdl:515, 639-654` |
| Timer | vector 1 only | `ireq(1)` → `01h`; VM 20 ms thread | `osKernel.Clock` | `VM.cpp:22-38` | `OneChipBook.vhdl:462-473` |
| Disk | `io2` ops 1 mount, 2 dismount, 3 size/4K, 4 read, 5 write, 6 time, 8/9 specs (VM only) | none (polled) | `XD`, `booXD` | `VM.cpp:2088-2097, 2353-2411`, `Disks.cpp` | `src/sd_disk_controller.vhdl` regs `7FF010h..7FF017h`; microcode `Kronos.mkas:1369-1404` |
| Clock | `io2` op 6, six words `y m d h mn s` | — | `XD.doio` → `Time.set_time` | host clock, year pinned 2017 | DS3231 via `i2c_rtc`, valid 2000..2053 (`YEAR_MAX` 2053 since e9cbe65) |
| RTC set | `out(30h..35h, BCD)`, `out(36h, 1)`, `inp(36h)` bit 0 busy | — | `os_util/rtcset.m` | — | `OneChipBook.vhdl:516-541` |
| Sleep | `out(20h, seconds)`, `out(21h, x)` | — | `os_util/sleeptime.m`, `sleep.m` | — | `OneChipBook.vhdl:488-500` |
| VGA, PS/2 | none (the DL11 TX rendered on the 20K card; PS/2 injected into its RX) | via the DL11 | — | — | `vm/vhdl/gpu/card/vga_console.vhdl` (on the card since 2026-11-22), host side `vm/vhdl/gpu/host/video_in.vhdl`; `src/ps2_keyboard.vhdl` |
| Mouse | serial protocol on a SIOqqBUS line (`MOUSEqq tno csr trap`) | VM `SioMouse(0xFDC, 0x1E)` | `MOUSEqq` | `SIO_Mouse.cpp` | USB low-speed mouse on the Type-A socket, regs `044h` STATUS / `045h` MOTION (`src/usb/usb_mouse.vhdl`, flashed 2026-11-26); no MOUSEqq — the bus terminal `kterm` forwards it to the card's `/dev/mou0` (`busmouse`) |
| IGD480 graphics | memory-mapped at `1F0000h` (control), `1F8000h` (bitmap) | polled | `IGD480` | window above `MemorySize`; **no display in the Linux build** | none (plain SDRAM there) |
| Slot bus | node registers `0E0h..0EFh` + a 4K-word window at `7F4000h` | `ireq(3)` → `13h` | `kbusd` (`kbo0`/`kbi0`) | — | `vm/vhdl/kbus/rtl/`, `OneChipBook.vhdl:718-722` (`WITH_KBUS`) |
| Video return path | `040h..043h` PAL_ADDR, PAL_DATA, VSTATUS, VIRQ | `ireq(4)` → `14h` (the card's vblank, VIRQ enabled) | `kbusd` (palette), `vsync.m` | — | `vm/vhdl/gpu/host/video_in.vhdl` |
| Card audio | `046h..047h` ACTL, ASTAT | — | — | — | `vm/vhdl/gpu/host/audio_in.vhdl` |
| ESP reset + rx FIFO | `0F4h` RST mask (bit 1 = FPGA 12, the real wire), `0F5h..0F7h` overrun / high-water / fill | — | `os_util/esprst.m`, `slstat.m` | — | `src/esp_reset.vhdl`, the FIFO in `src/dl11_console.vhdl` |
| Memory fault | ipt 3 | — | kills the process | `Memory.h:172-188` | `cpu_err` tied to 0: never fires |

The board's five `ireq` lines map to ipt `0Ch, 01h, 12h, 13h, 14h` (DL11,
timer, ESP UART, slot bus, the card's vblank; `OneChipBook.vhdl:572,599-611`,
`NINT => 5` since f067aac); `int_en` for lines 0/2/3/4 is `M` bit 0, for line
1 bit 1 (`DataStorage.vhdl:296-303`). The FPGA's `io2` transaction is done
entirely in microcode: LEN, SEC, DSK, CMD registers, then poll FLAGS and
move DATA words through the cache (for I/D coherence; DMA is used only for
the boot load).

### 3.2 The seams — what to change where

- **A new register-level device** needs RTL only: a `sel_*` decode, a read
  mux entry, a write process in `OneChipBook.vhdl`, optionally an `ireq`
  line; and on the OS side a driver using `inp/out` and, if interrupt-driven,
  the vector-pair idiom of §2.9, registered with `define_driver`, started
  from `system.cnf` or the shell. **No kernel change.** The second UART is
  the proof: `SIOqqBUS.init(csr, trap)` derives everything from two
  parameters (`SIOqqBUS.m:214-225`).
- **The clock** is reached through `XD.doio` → `io2` op 6, so the RTC needed
  no OS change; the *ceiling* is in the `Time` module linked into the image
  (§4.5).
- **Memory limits**: OS — the booter's probe (`booXD.m:101-114`); VM —
  `MemorySize` (`Kronos3vm.cpp:131`, do not raise it past the IGD480
  aperture); FPGA — `RAM_TOP`, `address_size`, and the cache's
  `mem_cacheable0` (`DataCacheFM.vhdl:421-425`).
- **The emulator cannot rehearse**: > 7.5 MB workloads (`kmm -h 24000`,
  a 24 MB Metamath heap), the board's uninitialised RAM (`KRONOS_FILL`
  approximates it), RTC set/sleep registers (trap 3 in the VM), or a
  memory-fault-free probe.

### 3.3 Microcode lineage

`fw/2.6ws` is the Kronos 2.6 workstation firmware (flat memory, full
instruction set, floppy/WD boot, bitmap ops); `fw/2.6vm` is an
**experimental paged-virtual-memory** variant of the same 1987 board
firmware (two-level tables in `kr6mem.mas`) with an *older* instruction
set — it is not the emulator's specification. Neither has `io2`; the
disk-through-an-opcode idea exists only in Kronos3vm (1998–2001) and, from
it, on the FPGA. The 5.0 core's `Kronos.mkas` is an independent
microarchitecture; the OneChipBook copy retargets its I/O block to
`IO0, IO1, IO2, sio_write, –, RCMP, WMV, –` and `int0` to `0Ch`. The
firmware is **not** an input to the OS build (`fw/*/m.@` assemble it with
`mas`, and `parity`/`ld` have no buildable sources).

---

## 4. Building the world

### 4.1 The tools and their environment

`mx` (Modula-X, `sys/util/mx`, "v0.993 /03-Nov-91/") reads its environment
from the task's parameters (sys2 §5.2.7):

| Parameter | Meaning |
|---|---|
| `SYM` | space-separated directories searched for `.sym` files, **in order** |
| `mxTEXT` | directories searched for source files |
| `mxOUT` | `pattern=dir:pattern=dir` output redirection (`*=/sys` puts everything in `/sys`) |
| `mxCPU` | instruction-set version 0/1/2 (default: the machine you run on) |
| `mxFLAGS` | `N+T-…` run-time check modes; pragmas `(*$A F I N R T*)` in the source |
| `mxERRLIM` | error limit |
| `CD` | current directory (where sources are read) |

The idiom `{ SYM='. /sys /sym' mxOUT=*=/sys CD=/sys/lib } mx Time.d`
sets them for one command. Definitions are named with `.d`, implementations
without an extension; outputs are named after the **module**, not the file
(`netDrv.m` → `netdrv.cod`). `mx` must run as a user allowed into `/sys`
(`sys` or `su`; `guest` gets "security violation").

**Order matters for `.sym` search paths.** With `SYM='. /sys /sym /usr/sym'`
from `/sys/net`, `mx` found `netDrv.d` in `.` first and **recompiled the
definition**, minting a new key and breaking `NETslip`; with
`SYM='/sym /usr/sym /sys'` it used the existing `netdrv.sym`. Put the
directories holding the keys you want to keep *before* the source
directory.

Other tools: `config`/`boo` (§2.7), `mas` (micro-assembler, not needed),
`link` (static pre-linker), `load` (make code resident in a running task),
`pm` (project manager: dependency graph, generates build command files),
`vx` (code-file visualiser), `hi` (post-mortem history).

### 4.2 The scripts and the dependency order

Every source directory under `sys/` carries `def.@` (its `.d` files →
`.sym` in `/sys`) and `comp.@` (its `.m` files → `.cod` + `.ref` in `/sys`).
The top-level drivers (on the image; the tree has the per-directory scripts):

| Script | Does |
|---|---|
| `sys/def.sh` | `def pure os lib api cool drvws graph drvVM` — the definitions **in dependency order** (`util/mx/def.@` and `util/ex/def.@` must be run by hand afterwards) |
| `sys/comp.sh` | `api cool def lib os graph pure util/mx util/ex util/major drvVM` — implementations, any order |
| `sys/cpbin.sh` | install: `.d` → `/lib`, `/def`; `.sym` → `/sym`, `/usr/sym`; `.ref` → `/ref`, `/usr/ref`; `.cod` → `/bin`, `/usr/bin`, `/ipr` (**only over names that already exist there**; new modules are copied by hand once) |
| `sys/public.sh` | owners and protections |
| `sys/all.@` | the boot image (§2.7) |

Definition-level dependencies (from the IMPORT lists):

```
pure  -> (none)         def   -> (none)
os    -> def            lib   -> def
api   -> def, lib       cool  -> lib
graph -> def, lib       drvvm -> def
util/mx -> lib, cool    util/ex -> lib, cool     net -> os
```

Per directory (module lists as in the scripts): `pure` = Strings ASCII
Formats lowLevel Random; `def` = the 13 `def*` modules (empty bodies);
`os` = deBug osKernel osLoader osFiles Users osFileSystem (+ `system`);
`lib` = CPD Time strEditor Heap Terminal BIO exeCut Shell Keyboard tskArgs
tskEnv myEditor Signals Threads Tasks StdIO Lexicon Printer Exceptions
Statistics Plotter, then Execute Shell ttyWindows ttyMenus; `api` = regExpr
fsWalk realMath Sorts PCX LZW0; `cool` = coolDefs coolIO coolSym coolSystem
visCode xRef; `graph` = Screen Fonts BMG pmPUP pmWnd pmWM pmCrs; `drvVM` =
SIOqqBUS TT2ANSI XD booXD MOUSEqq IGD480; `util/mx` = mx + 6 passes +
turbo2x pm sv; `util/ex` = 9 parts + ex excal; `util/major` = 41 utilities
(+ msex link mas load dry krest7 unpkr); `drv` = LEXICON LD;
`usr/util` = senv setkb sort kcScreens kc.

**Traps in the scripts:** `pure/comp.@` in the tree compiles `lowLevel`
(`cpu_vers := 0`), the image's copy compiles **`lowLevel7`** (`cpu_vers := 2`,
reads the CPU with `sys`) — use the latter. `usr/util/comp.@` in the tree
lacks the `SYM=". /sys /sym"` block the image's copy has. `util/mx/comp.@`
invokes `/bin/mx` explicitly (the installed compiler builds the new one).
Not built by anything and not on the images: all of `sys/net`, `sys/test`,
the hardware driver directories `drv2/5/6/ws`, `msflx`, `hel`, `remind`.

### 4.3 The recipe: rebuild everything on a running Excelsior

Preconditions: logged in as `su` or `sys`; sources under `/sys/**` as on the
image; the installed `/bin/mx`; **the clock set deliberately** — later than
every `.sym` you will import, and remembering that every `.d` you compile is
keyed with *now* (the December release pinned the VM to 1987-08-19 for the
definitions so that no machine's clock could ever be "before" a key).

Scripts are run **by name** from `/sys` (`ETC='. /etc /usr/etc'` makes the
shell find `comp.sh` / `all.@` in the current directory; `.@` is tried
first, then `.cod`, then `.sh`):

```
cd /sys
# 1. definitions -> /sys/*.sym            (dependency order; a KEY RESET for the whole world)
def                                      (def.sh: def pure os lib api cool drvws graph drvVM)
util/mx/def
util/ex/def
#    the SYM paths start with ". /sys /sym": the fresh .sym in /sys shadow the old ones in /sym
# 2. implementations -> /sys/*.cod *.ref  (any order; every .m sees the new .sym)
comp                                     (comp.sh: api cool def lib os graph pure util/mx util/ex util/major drvVM)
drv/comp                                 (LEXICON is in the boot profile)
/usr/util/comp                           (senv setkb sort kcScreens kc)
# 3. install
cpbin                                    (.d -> /lib /def, .sym -> /sym /usr/sym, .ref, .cod -> /bin /usr/bin /ipr)
public /
# 4. the boot image, install it, reboot into it
allx                                     (= all with December's embedded utility set; b.@ test-boots; sdf.@ diffs)
# 5. tidy
rm /sys/*.cod /sys/*.ref -q
```

Two variants of step 1:

- **Full key reset** (steps 1–5): every `.cod` in the world, including
  `/usr/bin/kc.cod` and anything under `/usr1`, must be rebuilt in the same
  pass. Anything compiled before it — the C bridge, `os_util`, `MSDOS` —
  is dead until recompiled.
- **Implementations only** (skip step 1): keeps all keys; safe for changing
  any `.m` (`Time.m`, `dt.m`, `XD.m`, `TT2ANSI.m`, `netKernel.m`) and for
  adding new modules. This is what the December 2025 rebuild did in its
  second phase, and it is the right default.

Answer the `?` prompts of `config -b` and `boo` with `y`; the OS's `cp`
asks `<name> ?` with no echo, `rm` asks unless `-q`.

### 4.4 The inventory: what is on the images, and the two worlds

| Image | `/SYSTEM.BOOT` | World |
|---|---|---|
| `excelsior/xd/xd1.dsk` **(HEAD)** | 298 520 bytes, 2025-12-01 12:54 | **the December-2025 rebuilt world**: 127 `/bin/*.cod` compiled 2025-12-01, `Time` from the `LAST_YEAR = 2053` source, `dt` accepting 1986..2053; 67 `/sym/*.sym` keyed 1987-08-19 (the pinned-clock definition pass of 2025-09-15/16), `kcScreens.sym` 2025-09-16 |
| `xd1.dsk` (repo root), `mycard_xd1.dsk`, `xd1_cols128.dsk`, `xd1_fixed_L126.dsk`, `snap_xd1.dsk` (all local only, not in git: `/*.dsk` is ignored) | 298 656 bytes, 2001-02-12 (the last four with the 128-column / L126 patches applied in place) | **the Feb-2001 shipped world — what the board ran until 2026-09-12**; `/sym` dated 1995–2001. Since 2026-09-12 the board runs the December world rebuilt with the tree's 128-column driver (runbook step 1; the pre-migration card is in `~/dev/kronos-backups/2026-09-12/card`) |
| `excelsior/xd/xd0.dsk` = root `xd0.dsk` = `snap_xd0.dsk` (the root copies local only) | 392 068 bytes, 2001-02-12 | the boot volume: a self-contained image, `/sym` copy, **no `.cod` at all** |
| `xd2.dsk` (root, local only) | empty | label `ctool`: the C toolchain volume (2024–2026), not an OS world |
| `full-kronos.zip` | 118 104 bytes | a Jan-1998 world (label `UL`), the 1995 `int` VM sources, the 1998 `Kronos3vm.exe`, per-project source zips |

Cross-checks on the HEAD image: **every one of the 158 `.cod` has a `.m` in
the tree** (case differences only: `MSDOS`, `netdrv`, `DKwsScsi`); one
`.sym` without a `.d` (`/usr/sym/FWDC.sym`, a 1991 floppy controller); 79
sources with no `.cod` (all of `sys/net` and `sys/test`, the other hardware
driver families, `lowlevel2/7`, `msflx`, `hel`, `remind`). `netKernel.cod`
and `pc.cod` in `/bin` are 1992 binaries never rebuilt.

**The tree and the image are not the same lineage.** After decoding
(the image is KOI8-R with RS line ends; `mkxd.py export` converts), 23
files differed for real on 2026-09-07. They were reconciled as follows:

- **Adopted from the image into git:** `dt.m` (year editor 1986..2053 —
  git still said 2017), `pure/comp.@` (compile `lowLevel7`, which is what
  the image's `lowLevel.cod` was built from), `usr/util/comp.@` (the
  missing `SYM` block), `util/ex/ex.m` (`^Y` also deletes a line),
  `test/dry.m` (LOOPS 1 000 000).
- **Kept from git (deliberate or cosmetic):** `allx.@` (embeds `shell`),
  `drv/comp.@` (printer/plotter drivers commented out), `m.@`, `u.@`,
  `profile.@` (personal scripts), `boo.m`/`unpkr.m`/`dry.m` header
  comments, `CPD.m` (git is the cleaned version), `DKwsScsi.m` (git is the
  1989 rewrite of an unused driver), `Formats.m` and `net/MSDOS.m` (git has
  the readable Russian comments; the image copies are mis-encoded).
- **Forks, resolved 2026-09-12 by building git's versions and running the
  same command list on both worlds in the emulator (runbook step 3): git
  wins all six.** `ls`: the December binary lists in *descending* order by
  default and `-r` makes it ascending, `-t` oldest first; git's is
  ascending, `-r` reverse, `-t` newest first — what util.doc says. `config`:
  `config -l` output identical, git adds `-Rf cnf=` (Hady, Jan-92), and the
  image it builds boots. `mv` (cross-directory move, rename, failure path),
  `cp` and `find` (`-h`, a search): identical output; git's `cp` lacks the
  image's undocumented `-E`/`-M` Excelsior↔MS-DOS text conversion (and has
  a `-l` the image lacks) — the two are divergent branches, not a lineage,
  and nothing uses the conversion. `dsu`: the image's is the ttyWindows menu version (unusable over
  the serial console), git's the plain-text one. `mkoverlay.sh` now always
  carries the six, so every world built from the tree has them. The
  December image remains the oracle for everything else:
  `mkxd.py export excelsior/xd/xd1.dsk /sys DIR` gives the exact sources of
  every shipped `.cod`.

Everything else (the other ~380 sources) is identical after decoding; the
only tree-side extras are the `sys/lib/*.d` duplicates, `#/` backups,
`coolsyst.*`, `msflx.m`, and the fonts.

How the December world was made (reconstructed from inode timestamps; no
note exists): 2025-09-15/16 with the VM clock at 1987-08-19 → `def.sh` +
`util/mx/def.@` + `util/ex/def.@` (67 syms in two seconds); clock to real
time → `kc` etc.; 2025-11-30/12-01 → encoding repairs and the real edits on
the image, `comp.sh` (+ `drvVM`, `drv`), `all.@` at 12:54:05, `cpbin.sh`,
then `rm /sys/*.cod *.ref`. The `.sym` were **not** regenerated in December,
so every December `.cod` loads against the September keys.

### 4.5 The 2017 ceiling — where it actually stands

- The shipped (2001) `Time` keeps leap years in a 32-bit `BITSET` and asserts
  `y - 1986 IN {0..31}`; `dt.m` hard-codes `edit_dig(Year, 1986, 2017)`. The
  compiled immediate cannot be patched past 2017 without breaking the assert
  and the table. The December `Time.m` rewrites the arithmetic
  (`y MOD 4/100/400`) with `LAST_YEAR = 2053`. Both `XD.doio` (every disk
  access) and `dt` link `Time` statically.
- Recompiling `Time` alone on the 2001 world fails at `config` with
  `timecheck("Time")` (a fresh key; §2.5). Transplanting only the December
  `SYSTEM.BOOT` into the 2001 volume lifts the ceiling but kills `cat`,
  `du`, `mou` (`time conflict with "Terminal"`): the boot image and the
  `/bin` files must come from the same key generation
  (`tools/lift_2017_ceiling.py`'s own docstring records this).
- **The coherent world already exists**: `excelsior/xd/xd1.dsk` at HEAD.
  Lifting the ceiling on the board is therefore a *migration*, not a
  rebuild: (1) take the December xd1, re-apply `patch_columns.py`, add the
  `/dev` nodes and `/usr1` mount it needs; (2) rebuild the four C bridge
  units (`k_run.d c_run.d k_run.m c_run.m`) in a VM booted from that image,
  since they are keyed against `BIO`/`Heap`/… of the 2001 world; (3)
  recompile `MSDOS`, `os_util/*` and any Modula program on `/usr1` there;
  (4) raise `YEAR_MAX` in `i2c_rtc.vhdl`, move the RTC forward ten years,
  and set `KRONOS_YEAR=real` when testing in the VM; (5) write the card with
  `mkcard.py`. **Steps 1–3 and 5 were done on 2026-09-12** (runbook step 1):
  the board runs the December world, every C world loads through the
  re-keyed bridge, Metamath gets its 24 MB heap, the console is 128 columns
  (the shell clears 117 characters after the prompt). The RTC step was done
  the same day (e9cbe65: `YEAR_MAX` 2053, flashed; the DS3231 holds the true
  date, set with `rtcset`).

### 4.6 The closure, proven in the emulator (2026-09-07)

`vm/int/tools/worldbuild.sh` does the whole thing on a copy of an image:

```
[XD1=excelsior/xd/xd1.dsk] [REF=$XD1] [OUT=/tmp/worldbuild] [IMAGE=allx] [KEYS=0] [OVERLAY=dir]
    bash vm/int/tools/worldbuild.sh
```

It copies the images, optionally `put`s tree files onto the copy (an
`OVERLAY` directory mirroring the image's paths — note `/sys/drvVM`, not
`drvvm`), boots the copy as `sys` with the real clock (`vmdrive.py
KUSER=sys YES=1 KRONOS_YEAR=real`), runs `cd /sys; [def;] comp; allx` in
that one boot with the `?` prompts answered, then exports every
`/sys/*.cod` and `/SYSTEM.BOOT` and compares them with the reference image
with the two header time words masked.

Result on the December image, implementations only (`KEYS=0`): **140 of 140
`.cod` identical modulo timestamps; `SYSTEM.BOOT` 298 520 bytes with 97
differing words = the assembly-time word plus two time words per embedded
module.** The rebuilt kernel boots and logs in. December was therefore
built with `allx.@` (bare `all.@` gives a 112 744-byte image with no
embedded utilities). Two emulator facts: `boo` never comes back in
`vm/int` (relaunch to boot the new image; the driver detects the
`powered off` line and stops), and `pkill` must use a pattern that does
not match the driving shell (`build/kronos_v[m]`).

With the tree's changed `TT2ANSI.m` and `kc.m` overlaid (`OVERLAY=`), the
same run takes **52 seconds** and reports 144 identical modules, `TT2ANSI`
differing by the columns byte, `kc` by its new width code (and the
`kcScreens` key its script re-mints), `LD` by 1991 import keys, and the
four printer/plotter drivers that the image's `drv/comp.@` builds and
December never installed. That is the "tree source → emulator → `.cod` →
comparison" loop of point 2, and the rebuilt image on `OUT/xd1.dsk` is
ready to be booted, harvested with `mkxd.py export`, or written to a card.

With `KEYS=1` the same script runs `def.sh` first: every key changes and
every `.cod` is expected to differ — that is the reset pass, to be used only
when a definition module really changes, and then together with the C
bridge.

### 4.7 The C toolchain and the world

`vm/pcc-host` cross-builds `cpp / p_code / aopt / a_asm / lnk` and the
runtime; the native world lives on the `ctool` volume (`/usr1/c`, `/c2`,
`/c3`) and self-hosts on both machines. It touches the Modula world in one
place only: `k_run.cod`/`c_run.cod` (Modula, keyed against the system
libraries) — everything C-built imports Modula modules with `−1` keys and
is immune. So the C world survives a Modula rebuild iff the bridge pair is
recompiled against the new keys (recipe in the notes: stage the four units,
four `mx` commands in one VM boot, `xdget` the results into `bridge/bin`).

---

## 5. Deployment and the host-side tooling

### 5.1 Images and cards

| Tool | Use |
|---|---|
| `vm/vhdl/onechipbook_kronos/mkxd.py` | `info`, `ls`, `create --size-mb N --label L`, `import VOL HOSTDIR` (UTF-8 → KOI8-R and LF → RS for text extensions; everything else raw). **Import once per volume** (a second import loses the first directory). An unpadded `xd0.dsk` is zero-padded on load. Also `export`, `put`, `cat`, `ls -l --md5` |
| `vm/vhdl/onechipbook_kronos/mkcard.py` | MBR + xd0 + xd1 [+ xd2] + FAT partition → `card.img`; `dd` it to the card. FAT12 ≤ 32 MB if `msex` must read it; FAT16 if the `MSDOS` server is used |
| `vm/pcc-host/rt2/xdget.py` | extract one file or one directory (`--glob .o`) from a volume (older than `mkxd.py export`, which is the general extractor) |
| `vm/pcc-host/tests/ansi/mkvol.py`, `vm/pcc-host/rt2/mkvol2.py`, `vm/pcc-host/rt3/mkvol3.py`, `vm/pcc-host/ktool/mk_ctool.py` | one-shot C-toolchain volumes |
| `vm/vhdl/onechipbook_kronos/tools/lift_2017_ceiling.py` | write a boot image into `SYSTEM.BOOT`'s existing blocks (see §4.5 for why it must not be used across worlds) |
| `vm/vhdl/onechipbook_kronos/tools/patch_columns.py` | the 128-column console and the `kc` width, in place |
| `vm/xdu` | the upstream Windows volume tool (Win32 API; does not build on Linux) |
| not in git (session scratch only) | `xdput.py` (put one file), `xdls.py` (listing with inode dates and md5), `xddiff.py`, `xdinfo.py` |

**Rule: never write to an image with host tools after the OS has booted
it.** The host allocator and the OS allocator disagree about the free map;
`xdput` once wrote `/sleeptime.m` into the block the OS had given
`/bin/netdrv.cod`. Stage everything, then boot, and from then on only the
OS writes. Every `.cod` you extract must start with `02 01 00 02`.

### 5.2 The emulator as the rehearsal machine

`SDL_VIDEODRIVER=dummy vm/int/build/kronos_vm xd0.dsk xd1.dsk [xd2.dsk]` —
boots from **disk index 1**, opens every image read-write, console on
stdout, input over a **pty** (a pipe does not work). Switches:
`KRONOS_YEAR`, `KRONOS_SLIP_PTY`, `KRONOS_WATCH`, `KRONOS_LASTW`,
`KRONOS_TRACE_COPY`, `KRONOS_LOWWRITE`, `KRONOS_MEMTRACE`, `KRONOS_MEMTRACE_N`,
`KRONOS_OPHIST`, `KRONOS_PROF`, `KRONOS_FILL` (`KRONOS_OOR` is dead in the CMake build). The one surviving
driver is `vm/int/tools/vmdrive.py` (`XD0/XD1/XD2` -- unset, it boots fresh temporary
copies of `excelsior/xd/xd0.dsk`/`xd1.dsk`, the December world; `CMDS` `;`-separated,
`WAIT`, `LOG`): logs in as **`guest`** unless `KUSER=sys` (`PASS=` for a
password), sends each command, waits for the prompt, detects OS death,
answers the bare `?` prompts only with `YES=1` (otherwise each one waits out
`WAIT`), and the VM is killed without a cache flush — **chain a pipeline in
one boot; never trust a file another boot produced**. `vm/pcc-host/rt3/closure.sh`,
`vm/pcc-host/tests/ansi/mm/{build_mm.sh,run_suite.py}`,
`vm/vhdl/gpu/kronos/bmg/vmrun.sh` and `vm/vhdl/kbus/kronos/build_kronos.sh`
are built on it.

### 5.3 The board

Console: CP2102 at 57600 8N1 (`/dev/serial/by-id/usb-Silicon_Labs_CP2102_*`);
`vm/uart/sercmd.py` (one string, listen N s), `bcmd.py` (one command, waits
for the next prompt, detects death), `runtime.py` (run and host-time a
program, stream the log). Files up: `rxstream.py` + `rx.m` (text ≤ 40 KB),
`rx3send.py` + `rx3.m` (bulk text, `GAP=0.0006`), `pushcod.sh` + `unhex.c`
(binaries via hex, verified with `csum`), `mkarch.py` + `unpack.c` (one
archive beats N pushes). Files down: `tohex.c` + `getfile.py`, verify with
`csum`. Bitstream: `vm/vhdl/onechipbook_kronos/tools/flash.sh <project>` (compile, `quartus_cpf` for
the `.pof`, program, then power-cycle). SD: `dd` of `card.img` or of one
partition at its LBA.

Traps that cost real time: `cp` waits silently for `y`; `rm` asks unless
`-q`; the receiver drops bytes while it does I/O (read everything into RAM,
one write); auto-sleep after 20 min without a PS/2 key or console output
(`sleeptime 0` first); `dt` refreshes only on a disk access (`cat` a file,
then `dt`); the Blaster and the CP2102 share a USB port; a hang needs a
power cycle and no script can detect it; the board's `ls DIR` echoes only
the name (`ls DIR/*`).

---

## 6. What is missing for points 1–3, and the plan

### 6.1 Point 1 — architecture

Understood and now written down (§2–§3). Two corrections to earlier notes:
the NETslip blocker is the **loader's module-instance rule**, not the arena
binding (§2.10); and the driver/registry model is documented in sys3 Part
10 and util.doc, which are in the repo under `users/filippov/doc`, not in
`doc/`. Keep this handbook next to the code and update it when a fact
changes.

### 6.2 Point 2 — a "build the world" pipeline

Exists on the machine (§4.2–4.3), proven by the December release, and
**closed in the emulator on 2026-09-07** (§4.6). Status of the parts:

1. **Source lineage** — partly done (§4.4): the December edits are in git,
   the six forked utilities are listed and the December image remains the
   oracle. The forks are decided (§4.4): git's versions won all six and
   `mkoverlay.sh` carries them.
2. **A host driver for the chain** — done: `vmdrive.py` (`KUSER`, `YES`)
   and `worldbuild.sh` (copy, overlay, build, harvest, compare).
3. **Volume tools in git** — done in `mkxd.py`: `export`, `put`, `ls -l
   --md5`, `cat`. Still open: the double-import bug, and a `diff` of two
   images (today: `ls -l --md5` of each and `diff`).
4. **A key manifest** — open: after every build, record `config -l system`
   and each `.cod`'s header words beside the image.

### 6.3 Point 3 — on the Kronos itself

**The exact procedures are in `doc/MIGRATION-RUNBOOK.md`** (2026-09-12):
step 1 migrates the board to the December world (128 columns, the bridge
and the board utilities re-keyed, the card written partition by partition,
the RTC change as an optional last step), step 2 links `netKernel`,
`netdrv` and `ip` into the kernel, step 3 decides the six forked
utilities. Everything emulator-side in it was rehearsed: with the net
kernel in `SYSTEM.BOOT` (`IMPORT osNet` in `system.m`, a reduced
`osNet.m`; `vm/int/tools/overlays/net`, assembled by `mkoverlay.sh --net`),
`NETslip` registers `sl0` and `slsend` in a second task opens it — the
2026-09-06 blocker is gone by design, not by patching.

**Done (2026-09-12..14):** the board runs the December world (the 2017
ceiling is gone, the `/sym` keys match the VM image), the net kernel
(`netKernel netdrv ip` in `SYSTEM.BOOT`) and git's six utilities; ICMP, UDP,
NTP and TCP (`tget`) work on silicon over the ESP-01S (runbook steps 1–3,
2.5–2.7). What remains open is **rebuilding on the board itself**:
`comp.sh` + `allx.@` there (as `su`) is the same recipe as in the VM; the
version-key reset (`def.sh`) is needed only when a definition changes, and
then the whole world — C bridge included — goes through the pass together.
Ongoing work is tracked in `doc/ROADMAP.md`.

---

## Appendix A — Messages and who produces them

| Message | Producer |
|---|---|
| `code file absent: "X"` | `system.m:39` — a boot-time task needs a module that is not resident; the machine quits |
| `recompile "X": time conflict with "Y"` | `osLoader.m:142,156-162` — key mismatch at load |
| `illegal version "X"` / `illegal cpu version "X"` | `osLoader.m:147,150` |
| `"X"#"Y"` + `data inconsistency` | `osLoader.m:154` — the module name in the file differs |
| `timecheck("X"): data inconsistency` | `config.m:179,212` — key mismatch while collecting the image |
| `cpu_check("X"): data inconsistency` | `config.m:181` — header cpu byte > `cpu=`; usually a corrupt file |
| `no such entry` (`8Fh`) | code file not in `BIN`; unknown env name; unknown device (`open_driver`) or file system (`open_filesys`); unknown task id |
| `Приходите после <date>` | `mxSym.m:493` — a `.sym` key is later than the clock |
| `Конфликт версий (по времени компиляции)` | `mxSym.m:494-497` — two keys for one module |
| `security violation` | privilege: use `sys` or `su` |
| `#AWAKE n` | the shell: a child became IPR |
| `inaccessable RTS procedures` | not in the OS sources (only in a comment in `os_util/slsend.m`) — a run-time library message of the C/`NEW` path |

## Appendix B — Environment parameters the OS uses

`BIN` (code-file search dirs), `ETC` (command/data files), `CD` (current
directory), `SYM`, `REF`, `mxOUT`, `mxTEXT`, `mxCPU`, `mxFLAGS`, `mxERRLIM`,
`STK` (KB for started tasks, default 4), `BASE` (task to load on top of; 0
= the kernel, "useful for drivers"), `ALIAS` (`+mod`/`-mod`/`=mod file`),
`SHELL` (interpreter for `.sh`), `HOME`, `USER`, `TASK`, `FATHER`, `SON`,
`NAME`, `ARGS`, `CHAIN`, `CEMETRY`, `PROMPT` (`%t` time, `%/` dir), `TTY`,
`KEY`, `SCR`, `MSG`, `LP`, `CMASK`, `INSERT`, `BELL`, `ECHO`, `INFO`.
`NAME=value` sets, `NAME=` deletes, a leading `.` makes a parameter private
(not inherited), `{ NAME=v … } cmd` overrides for one launch.

## Appendix C — Layout of a system volume (adm.doc ch. 1, as shipped)

```
/SYSTEM.BOOT  inode 1, the config image        /BAD.BLOCKS  inode 2
/profile.@    run by "shell root='/'" at boot
/bin          utility and library .cod         /usr/bin     kc, senv, setkb, sort
/ipr          driver .cod (TT2ANSI XD MOUSEqq IGD480 SIOqqBUS LEXICON LD …)
/sym /usr/sym .sym (the keys)                  /ref /usr/ref .ref (debug)
/lib /def     the .d texts                     /sys          kernel .cod, system.cnf, all.@, def.sh, comp.sh, cpbin.sh, booXD.boot, the sources
/etc          PASS.WD, SYSERR.ENG/RUS, EX.SETUP, KC.SETUP, ttyN_up.@
/dev          tty0-8 key0-8 xd1-8 fd0 mou0 scr0 ENGLISH RUSSIAN
/fnt /doc     fonts, manuals                   /usr1         mount point for the C world (xd2)
```
