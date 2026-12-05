# `rx` — push files to the Kronos board over UART (no SD-card swap)

`rx` is a tiny Excelsior (Modula-2) receiver that lets you send a file from the
host to the board over the serial console, so you can edit a source file on the
laptop, stream it to the board, and rebuild — without pulling the SD card.

Proven 2026-07-23: streamed a full 28 KB `kmm.c` byte-perfect (checksum matched),
then `cc kmm` rebuilt it, entirely over UART.

```
host file  ──rxstream.py──▶  UART  ──▶  rx.cod on board  ──▶  file on disk
```

## Contents of this directory

| File | Runs on | What it is |
|------|---------|-----------|
| `rx.m`        | board | TEXT receiver (Modula-2 source; build to `rx.cod`) |
| `rx2.m`       | board | HEX receiver for **binary** files (`.cod` etc.) — the keyboard layer eats 0x1C, so raw binary can't go through `rx` |
| `exdrive.py`  | host  | bootstrap-only installer: drives the `ex` editor to type `rx.m` onto the board |
| `rxstream.py` | host  | streams a host TEXT file to a running `rx`, verifies the checksum |
| `rx2send.py`  | host  | streams a host BINARY file to a running `rx2` (hex on the wire, 2× size), verifies the checksum |
| `rx3.m`       | board | BULK receiver for large TEXT files (multi-MB): per chunk (≤32 KB) — `go` handshake, checksum report, host `k`/`r` keep-or-resend, then write + **`bio.flush` in the host-silent window** (async buffer writeback during a later receive was punching ~2 KB holes: disk I/O masks console interrupts) |
| `rx3send.py`  | host  | drives `rx3`; `GAP` paces 32-byte bursts. **Sustainable input ceiling ≈ 2.4 KB/s (GAP=0.0004)** — 4.5 KB/s already stalls; effective ≈ 1.4 KB/s with handshakes (5 MB ≈ 1 h). Retries absorb residual loss. **`MATCH` checks the chunks in `rx3`'s RAM, not the file: `rx3` does not test `bio.done` after its writes, so on a FULL volume it reports MATCH over a short or empty file** (2026-12-05: a 5.2 MB database "pushed" to the 20K's full `/usr1` left 768 KB). Run `du <dir>` on the board first, and `csum <file>` after (`pushcod.sh` does the csum for you) |
| `sercmd.py`   | host  | minimal console helper — send a command, capture the reply (used to run `mx`, `cc`, etc.) |
| `bcmd.py`     | host  | run ONE command, wait for the next shell prompt, report the elapsed time; exit 0 prompt / 2 timeout / 3 board died (fixes `run1.py`'s ANSI stripping) |
| `run1.py`     | host  | the older one-command runner (`bcmd.py` supersedes it) |
| `runtime.py`, `mmtime.py`, `dhrytime.py` | host | run a program and time it with the host clock: streaming (see below), at the end only (`kmm`), DHRY-START/DONE markers (`dry3`) |
| `pushcod.sh`  | host  | BINARY files of any size: hex via `rx3`, decoded by `unhex` on the board (see below) |
| `unhex.c`, `m2/unhex.m` | board | hex text → binary, prints `N bytes sum S`; the Modula-2 twin is for a machine without the C runtime (the 20K) |
| `csum.c`, `m2/csum.m` | board | `csum <file>`: byte count + byte sum mod 65521, to compare with the host |
| `tohex.c` + `getfile.py` | board + host | pull a file OFF the board: `tohex` dumps hex with a checksummed trailer, `getfile.py` captures and verifies it |
| `mkarch.py` + `unpack.c` | host + board | one flat archive instead of N pushes (each push costs ~25 s of handshakes) |
| `push20k_staged.sh`, `trial20k.py`, `rxstress.py` | host | the Tang Nano 20K: a push spread over three boots, scripted trials with the port held open, a console-RX stress test (ROADMAP direction 4 q. 6) |
| `m2/iotest.m`, `memsnap.m`, `rtest.m`, `stale.m`, `wtest.m` | board | probes for the 20K's hang/damage after a disk write (direction 4 q. 6) |
| `dry_ext.c.example` | — | the C dhrystone (`dry3`) source; `toolchain/pcc/tests/build_tests.sh` builds it |

**ex is only for bootstrapping `rx` itself.** Driving the editor corrupts files
beyond ~1.5 KB (the board drops serial input during its own screen redraws —
`rx2.m` at 2 KB came out with garbage lines). Once `rx` is installed, push any
further text (including `rx2.m`) through `rx`, never through `ex`.

All host scripts are pure Python 3 stdlib (termios), no pyserial needed.

## Physical setup (the serial console)

- 3.3 V TTL, **57600 8N1**. GND = DB9 pin 9, board TX = DB9 pin 2.
  (See also `doc/KRONOS-EXCELSIOR-HANDBOOK.md` 5.3.)
- The USB-serial adapter (CP2102) **re-enumerates** — `/dev/ttyUSB0` becomes
  `/dev/ttyUSB1` and back, device number climbing. **Always auto-detect the port**;
  every script honors a `PORT=` env var. Detect with:
  ```sh
  export PORT=$(ls /dev/ttyUSB* | head -1)
  ```
  If a long transfer/measure dies with the fd going silent, the port re-enumerated
  mid-run — re-detect `PORT` and retry.
- The board must be **logged in and at a shell prompt** (e.g. `HH:MM dir ! `).
  Console text is KOI8-R.

## One-time install of `rx` on the board

`rx` is installed once and lives on the board's disk. Two steps: type the source
in with the `ex` editor, then compile it with `mx`.

```sh
export PORT=$(ls /dev/ttyUSB* | head -1)

# 1. Type rx.m onto the board (creates /usr1/c/rx.m).
EXFILE=/usr1/c/rx.m SRC=tools/uart/rx.m python3 tools/uart/exdrive.py

# 2. Compile it (Modula compiler). Produces rx.cod next to the source.
python3 tools/uart/sercmd.py '{ SYM=/sym mxOUT=*=/usr1/c CD=/usr1/c } mx rx\r' 20
```

Notes:
- Pick a directory that's on the shell's command search path so `rx` resolves as a
  command later; `/usr1/c` is where the C toolchain lives, so it's convenient.
- `exdrive.py` needs the ~4 s editor settle and a throwaway leading Enter (both
  built in) to absorb the first keystroke `ex` eats. `ex` auto-indents, but
  Modula is free-form so it's harmless. Ctrl-E (0x05) saves+exits.

## Sending a file

`rx` takes the **destination path** as its argument, prints `rx: ready`, then
reads a decimal byte-count followed by exactly that many raw bytes, writes them in
one block, and prints `rx: <N> bytes sum <S>`.

`rxstream.py` in `SIMPLE` mode drives that handshake and checks the checksum:

```sh
export PORT=$(ls /dev/ttyUSB* | head -1)
SIMPLE=1 CONTENT_FILE=kmm.c DEST=/usr1/c/kmm.c GAP=0.005 \
    python3 tools/uart/rxstream.py
```

Expected tail:
```
RESULT: rx: 28680 bytes sum 17260
host:   28680 bytes sum 17260
MATCH
```

`GAP` is the per-byte pacing in seconds (0.005 works; 28 KB ≈ 2.4 min). On
`MISMATCH`, just resend — it's idempotent (creates the file fresh each time).

After it lands, rebuild on the board as usual, e.g. `cc kmm` for the C toolchain
or `mx foo` for Modula, driven with `sercmd.py`.

## Why it's built this way (hard-won gotchas)

These are the constraints that shaped `rx`; ignore them and transfers silently
corrupt or hang.

- **No shell redirection.** `echo x > f` writes the `>` literally. The only
  built-in file *creator* is the `ex` editor — hence `exdrive.py` for the install.
- **A launched program reads the console via `Keyboard.read`, not `StdIO`.**
  The shell does `read := Keyboard.read`. `StdIO.read` gets nothing. `rx` uses
  `Keyboard.read` (aliased `key.read`).
- **`0x1C` (FS / ASCII.EOF) is swallowed** by the keyboard layer, so it can't be a
  terminator. `rx` uses a **decimal length prefix** instead.
- **The board drops incoming bytes whenever `rx` does its own I/O** — console
  output *or* a disk write. Ack-based flow control fails (the ack echo drops the
  next byte); even a silent per-byte-to-disk receive drops a byte and hangs.
  **The fix is the core design: read the whole file into a RAM array using ONLY
  `key.read`, then do one bulk `bio.write` at the very end.** `mem` is
  `ARRAY[0..40000]` — bump it for larger files.
- Modula quirks in `rx.m`: octal char constants (`034c`, not `1Cx`); no `RETURN`
  in a module body (use nested IF/ELSE).
- The board's serial channel itself is clean; a 200-char echo test was verbatim.
  (Earlier "corruption" was a `vm/int` emulation artifact, not the board.)

## Related gotcha — reading `.mm`/data files from FAT

Unrelated to `rx` but discovered alongside it: the C runtime's low-level
`open`/`read` (block reads via `BIO.read`) **works on the native FS but HANGS on
FAT (`/mnt`, the MSDOS server)** — returns garbage, then the reader hangs. Use
`fopen`/`fread` (byte/stream I/O), which works on both.

## pushcod.sh: BINARY files of any size (2026-08-27)
`rx2` is binary-safe but capped at 40 KB; `rx3` is chunked and fast but text
only (the keyboard layer eats 0x1C).  `pushcod.sh DESTDIR file.cod ...` combines
them: hex-encode on the host, push the text with `rx3`, decode on the board with
`unhex` (`tools/uart/unhex.c`, K&R; compile once in `/usr1/c2` with `cc unhex`),
verify byte count + sum mod 65521, delete the `.hex`.  This is how the 20 `.cod`
of Metamath (512 KB) reached `/usr1/mm` (~25 min).  Use `GAP=0.0006`: the old
default 0.0002 stalled every 32 KB chunk (`go` / `cs -1` forever) -- and a
sender that gives up leaves `rx3` waiting for `k`/`r`, so send `^C` x4 before
retrying.  `run1.py`-style one-command-per-`sercmd` still applies.

## runtime.py: run + host-time + STREAM (2026-08-27)
`mmtime.py` prints only when the run ends, so "the command never landed" looks
exactly like "still working" -- which cost an hour when the board had gone to
sleep and was swallowing UART input (only a PS/2 key wakes it; the VGA blanks
via DPMS, so the screen is dark too).  `runtime.py` writes the console to `LOG`
as it arrives and reports the split:

    PORT=.. CD=/usr1/c2 PROG=kmm FILE=/usr1/mm/set100kf.mm \
        LOG=kmm.log CAP=1200 python3 tools/uart/runtime.py
    -> [HOST-TIMED] kmm: load 45.0 s, marker->end 136.2 s, total 181.2 s

`START_RE` marks the end of the load phase (default `checking`), `END_RE` the
finish (default `=== done|TRAP\(|out of memory|no such entry|cannot open`).
For Metamath: `PROG=metamath FILE='"read x.mm" "exit"' START_RE='bytes were
read' END_RE='statements;'` splits file-read from parse.
**Before any timing session run `sleeptime 0`** (auto-sleep disabled) -- and note
that `sleeptime` cannot read its register back, so a value you set earlier
cannot be verified, only re-asserted.  If the board seems dead: listen 25 s
sending nothing (a running kmm prints every 200 proofs), then send a bare CR --
a prompt means the shell is idle and your command never landed.
