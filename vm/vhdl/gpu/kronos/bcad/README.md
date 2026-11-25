# bCAD on the 20K (2026-11-25)

bCAD ("base Computer Aided Design", brd 1991, `excelsior/src/users/bCad`) is the Kronos 2.6
workstation's 2D drafting system: the editor `bcad` and the vector-font editor `pf`
(`bcad.txt`, `bcad.doc`, `pf.doc` in the source directory describe them).

- `build_bcad.sh out` -- the 24 modules in make.@'s order, against the world's /sym.
- `mk_pm.py gen` -- the world's window libraries Fonts, pmWnd, pmPUP with their Kronos 2.6
  graphics microcode (bmv 97h, bmg inrect/dvl/bblt) in Modula-2 (../bmg/mk_bmg.py's
  routines); compiled against the world's .sym: `build_kronos.sh out/pm gen/*.m`.
- `stage/` (git-ignored) = what goes to the card's /usr1/bcad: the .cod set, the three
  software libraries (the loader takes them from "." before /bin, so /bin stays original),
  the fonts and plotter fonts under the names the code opens (bcDesk1.fnt, bcMain.plf ...;
  the repo copies are lower case), the sample drawings ii/mm/tt.bdf.
- `push_bcad.sh PORT` -- mkdir + push; the launchers `bcad` and `pf` go to /etc.

The mouse: bCAD is mouse-driven (pmCrs follows CPD only). The KEYBOARD MOUSE MODE in TT2KB
(F5 in kterm) feeds busmouse: arrows move, F1 left click, F2 left down/up, F3 right click,
F4 step 1/4/16/64.

**tt.bdf and junk z (2026-11-25):** the sample drawing's vertices carry a junk third word
(702, FFFFFFFFh = NaN) -- a 2D-era file. The VM's IEEE floats carry the NaN silently; the FPGA
traps 42h "real overflow" in bcBase.extr (found with `hi` + .ref maps, `REFS=1` in
build_kronos.sh). `mk_bcfile.py` makes the reader turn any word that is not a valid REAL into
0.0; build_bcad.sh compiles that copy. Debugging on the card: push the module's .ref next to
it, run the program from kterm, then `hi` there (HISTORY is per shell).
