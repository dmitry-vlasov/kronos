# ped on the 20K's IGD480 (2026-11-24)

`ped` is the 1987-89 Kronos printed-circuit-board editor
(`excelsior/src/users/eugene/ped`: 29 modules of its own — Model, Windows,
Menu, VG vector graphics, VF vector fonts, SCRtty — over the system's Screen,
BMG, Keyboard and CPD). It is the first real original graphics program run on
the card: its VG addresses the IGD480 exactly as the 1990 driver lays it out
(the register block at the bitmap base minus 8000h, the palette at +10h, the
pause word at +20h), so it drives `igd_regs` directly. There are two later
generations beside it, `ped.6` (Gerber and board import/export) and
`ped-exciv` (chip models `*.mdl`), with the same core modules.

## Build (in the VM, ~2 minutes)

    ./build_ped.sh OUT          # -> OUT/*.sym, OUT/*.cod (27 modules + ped)

One source is patched here: `pedMouse.m`, where `fs.root` became a function in
this world. `cdsHash` is left out (it imports `mCodeMnem`, which the world
lacks, and nothing in ped imports it). Everything is compiled in one staging
directory so the version keys agree.

## The mouse: `busmouse.m`

CPD attaches `$CPD` (= /dev/mou0) at its first call and ped HALTs if that
fails, so a mouse driver must exist. The stock `MOUSEqq` needs a serial port
the card does not have, and the node /dev/mou0 was missing. `busmouse` is a
driver with MOUSEqq's protocol that reports no events (READ waits for ever,
READY 0, WAIT times out, CONTROL _info gives a relative 2-key device); step 6
of GPU.md 14 will feed it from the host's mouse over the bus. On the card:

    /usr1/ped/busmouse           # once per boot (an IPR; in /usr1/rc.@ since 2026-11-24)
    mknode /dev/mou0 mou0        # once ever (done on the card)

## What the first start taught (2026-11-24 evening)

ped died at once with `#BREAK` (OS error 50h). The bisection with sixteen
one-module probes (`probe/`) put it in pedVG's initialisation, then VF's
loader, then the open of the second font — all red herrings: the real cause
was busmouse rejecting CPD's `_info` control. CPD's `bioctl` passes `r.len` as
the number of argument WORDS (one), busmouse checked for four bytes, the
attach failed, pedMouse's mouse process HALTed, and a HALT in a secondary
process stops the task's main process with `abort_tag`, which fires as trap
50h at its next `unlock` — the shell's `#BREAK`. Lessons: a `#BREAK` without a
Ctrl-C is a secondary process halting; a driver's CONTROL lengths are words.

Two more facts for later. ModelPbl, ped's exception mechanism, raises by
`os.stop(process)` + stack surgery + `os.start`; this kernel's `stop` on a
running process only marks it for abort, so an exception at run time will
end ped the same way until ModelPbl is ported (`os.suspend`?). And the
`#BREAK` that a probe prints is the task's own exit code, not pedMouse's
waiting processes: a normal end prints nothing.

## Run

Everything lives in /usr1/ped on the card (the .cod files and `mbus.mdl`, a
model to open). The screen is the panel; the keyboard is the card's console,
i.e. the serial line /dev/ttyUSB2 on the PC — open it with a terminal program
and watch the panel:

    picocom -b 57600 /dev/ttyUSB2        # Ctrl-A Ctrl-X leaves
    20K % cd /usr1/ped
    20K % ped

While a terminal program holds /dev/ttyUSB2 nothing else may use that port.
