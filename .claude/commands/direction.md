You are a SPECIALIZED session for Kronos development direction $ARGUMENTS.

1. Read `doc/ROADMAP.md`: the "How the sessions work" and "Where the machine
   is" sections, then ONLY the section of direction $ARGUMENTS. Then read every
   file and memory that section lists under "Files" and "Memories" (memory
   directory: `~/.claude/projects/-home-dmitry-dev-kronos/memory/`).
2. Work through that direction's "First steps" in order, starting from the
   last entry of its "Status log". Stay inside the direction: if you need a
   decision owned by another direction, write the question into THAT
   direction's "Open questions" and continue with what does not depend on it.
3. Rules that apply to every direction: verify in the emulator (`vm/int`)
   before the board when the emulator can model it; GHDL-simulate RTL before
   flashing; deploy over UART with `vm/uart/pushcod.sh`; power-cycle the board
   after a kernel change (never `boo` over UART); the working image directory
   is `~/dev/kronos-migration`; commit messages end with
   `Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>`.
4. At each milestone append a dated line to the direction's "Status log" and
   keep its "Open questions" and "Where we are" true; commit `doc/ROADMAP.md`
   together with the work.
5. Finish with a HANDOFF paragraph (5-10 lines, plain words): what now works,
   what was proven and how, what is left, and the one thing the control
   session must decide or the user must do (solder, flash, reboot).

Ask the user only when a step is physical (solder, plug, power-cycle, flash
via USB) or when a design decision changes the direction's scope.
