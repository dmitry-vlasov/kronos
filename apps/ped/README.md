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
driver with MOUSEqq's protocol (CONTROL _info gives a relative 2-key device)
whose events are injected: by TT2KB's keyboard mouse mode (F5 in kterm) and,
since step 6 of GPU.md 13 (2026-11-26), by the host's USB mouse (kterm's mouse
words over channel 5), through a READY with r.len = 'MOUS' (CONTROL 10h also
works but deadlocks against CPD's blocking READ). On the card:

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

## The second microcode layer: VG and Menu (2026-11-25)

With busmouse fixed, ped started and sat in its event loop with a black panel:
nothing drawn yet, because the cursor starts off and the menu draws on the first
event. The drawing would have trapped: ped's own graphics layer VG does not
use BMG — it calls the Kronos 2.6 graphics microcode directly (`bitmove` = bmg
2, `in_rect` = bmg 0 with the raw inclusive test, `dch` = bmg 3, `ddt`/`dvl` =
bmg 1, `crc`/`ARC`/`crf`/`trf` = bmg 6/7/9/8, `clp`/`dln` = bmg 4/5, plus the
`bbp`/`bbu` bit-field opcodes), and Menu uses `bbp` too. `mk_vg.py` derives
`gen/VG.m` and `gen/Menu.m` with those CODE procedures replaced by Modula-2,
the same way and with the same helpers as `../bmg/mk_bmg.py`; `build_ped.sh`
compiles them in place of the originals. VG's records (BMD: w,h,wpl,base,…;
the font: w,h,base) are what the microcode expected, so the ports are direct.
The arc stepper has no VM model; it is BMG.m's own dot-by-dot arc loop as one
step. Every other CODE in ped is standard Kronos instructions.

The output directory `out/` (git-ignored) holds the consistent .cod/.sym set;
the symbol files MUST be kept with the binaries on the card, because a module
rebuilt alone must be compiled against them (`build_kronos.sh EXTRA=…`), or the
version keys disagree and the loader refuses it.

## Run

Everything lives in /usr1/ped on the card (the .cod files and `mbus.mdl`, a
model to open). The screen is the panel; the keyboard is the card's console,
i.e. the serial line /dev/ttyUSB2 on the PC — open it with a terminal program
and watch the panel:

    picocom --noreset -b 57600 /dev/ttyUSB2    # Ctrl-A Ctrl-X leaves; --noreset: see below
    20K % cd /usr1/ped
    20K % /usr1/c2/igdfirst              # puts the panel into the IGD480 mode (ped does not)
    20K % ped                            # Ctrl-C ends it; /usr1/c2/gputest text brings the console back

While a terminal program holds /dev/ttyUSB2 nothing else may use that port.

**The 20K's USB-serial bridge dies when the modem lines drop** (2026-11-24/25,
four times: twice after `openFPGALoader -r`, twice right after a plain picocom
session ended — picocom lowers DTR/RTS on exit). The card runs on, both
directions of the console are silent, raising the lines again, a line break and
a USB device reset do not revive it, only a power cycle does. Hence
`picocom --noreset` (the port's lines are left as they are on exit), the SRAM
loader `load20k.sh` (port held open) instead of `-r`, and the bus terminal
`kterm` as the way in meanwhile.

## Driving it without a mouse (2026-11-25)

ped is mouse-only: a menu highlights the item under the POINTER and selects it
on Enter or a mouse button, keys reach a window only while the pointer is
inside it, and only mouse events move the pointer. Since step 6 (2026-11-26)
the host's USB mouse drives the pointer; without one, `pedMouse.m` here turns
the serial terminal's key sequences into pointer events: the arrow keys move the pointer 16 pixels,
Ctrl-arrows 64, Home is the mouse button down and End the button up (the
editor's drag), Enter selects a menu item, and the pointer starts mid-screen.
The panel shows the pointer as ped's own cursor.

**Correction, 2026-11-25 afternoon:** the card's key driver (TT2KB, the kterm session; TT2ANSI
underneath) DECODES the terminal's sequences before the program reads them -- an arrow arrives
as one key code (200c..203c), never as `ESC [ A` -- so the first keyboard pointer would not
have moved. `pedMouse` now takes the decoded keys: arrows move by the step (16 at start),
PgUp coarser (up to 64), PgDn finer (down to 1), Home = button down, End = button up,
Ins = a click; the raw `ESC [` parse stays for a raw-mode terminal. Lone rebuild against the
set's .sym files: `EXTRA="$(ls out/*.sym)" build_kronos.sh out/kbdmouse2 pedMouse.m`.
The same on the function keys (the OneChipBook's keyboard has no Ins/Home/End/PgUp/PgDn):
F1 a click, F2 button down, F3 button up, F4 coarser, F5 finer.
