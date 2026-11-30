MODULE cpbench; (* the cost of DOOM's frame copy into the GPU's memory -- 2026-11-30 *)
(* cpbench [reps=20]
   On the panel DOOM runs 14.2 fps against 19.5 headless; the 20K's counters say a frame
   costs 0.97 M cycles more, only 0.32 M of them SDRAM-busy. The difference is I_FinishUpdate's
   copy of the 64,000-byte frame (16,000 words, clib memcpy = one MOVE) into the back buffer
   at 1B8000h/1BC000h -- above RAM_TOP, so NOT cacheable: every word is its own SDRAM write.
   This times that copy and its parts with the memory-path counters (perf_ctr, I/O words
   050h-057h: 0 CTL, 1 cycles, 2 SDRAM reads, 3 writes, 4 busy clocks, 5 row misses, 6 idle,
   7 accesses), each test REPS times, per 16,000 words:
     ram     MOVE  RAM -> RAM                (both cacheable)
     fb      MOVE  RAM -> FB1                (DOOM's copy, the source clean)
     fbdirty MOVE  RAM -> FB1, the source rewritten just before (dirty in the cache, as
                   DOOM's screens[0] is when it is copied)
     fbsm    MOVE  a 1,000-word source (cached) -> FB1, 16 times: the uncached writes alone
     ramsm   the same into RAM
     st1     stores to FB1, consecutive words (each 256-word run is ONE SDRAM bank)
     st256   stores to FB1, 256 words apart (the bank changes at every store)
     ram1    st1 into RAM;  ram256  st256 into RAM  (the loops' own cost)
     rd      loads of the 16,000-word source (cacheable)
   FB1 (1BC000h) is DOOM's second buffer: nothing shows it while the console is up.

   cpbench hw [reps=20]  -- only this part (also run after the above):
   THE HARDWARE COPY (2026-11-30): a store to I/O word 058h makes the data cache write every
   dirty word back (the clean walk, build.sh DCLEAN=1; 058h reads 434Ch << 16 + the cleans so
   far), then the blitter copies the 320x200 frame from RAM into FB1 in bursts. Checked: a
   pattern stored (so dirty in the cache), cleaned, blitted and read back from FB1 three times
   -- 0 words wrong -- and the control, NOT cleaned, which must find wrong words. Timed:
     clean   the walk after a 16,000-word fill (the dirty words written back)
     clean0  the walk over a clean cache
     blit    the copy alone
     hwcopy  clean + blit after a fill: DOOM's frame copy, done by the hardware *)
IMPORT  sys: SYSTEM;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  env: tskEnv;
IMPORT  low: lowLevel;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST N = 16000; NB = 16384; FB1 = 1BC000h; PERF = 50h; KHZ = 51000;
      CLEAN = 58h; WIN = 108h;
      BLTDST = 110h; BLTSRC = 111h; BLTW = 112h; BLTH = 113h; BLTDS = 114h; BLTSS = 115h; BLTOP = 117h;

VAR src, dst, fb: sys.ADDRESS;
    reps, r, sink: INTEGER;
    c: ARRAY [0..6] OF INTEGER;

PROCEDURE clear;
  VAR k: INTEGER;
BEGIN FOR k := 0 TO 6 DO c[k] := 0 END END clear;

PROCEDURE start;
BEGIN out(PERF, 3) END start;

PROCEDURE stop;
  VAR k: INTEGER;
BEGIN
  out(PERF, 0);
  FOR k := 0 TO 6 DO c[k] := c[k] + inp(PERF + 1 + k) END
END stop;

PROCEDURE report(VAL name: ARRAY OF CHAR);
  VAR cr: INTEGER;
BEGIN
  cr := c[0] DIV reps;
  std.print('%s\t%4d.%02d cyc/word  %3d.%02d ms  | per 16000 words: rd %5d  wr %5d  busy %6d  acc %5d  rowmiss %5d\n',
            name, cr DIV N, cr MOD N * 100 DIV N, cr DIV KHZ, cr MOD KHZ * 100 DIV KHZ,
            c[1] DIV reps, c[2] DIV reps, c[3] DIV reps, c[6] DIV reps, c[4] DIV reps)
END report;

PROCEDURE fill(a: sys.ADDRESS; n, v: INTEGER);
  VAR i: INTEGER;
BEGIN FOR i := 0 TO n - 1 DO a^ := v + i; a := a + 1 END END fill;

PROCEDURE stores(base: sys.ADDRESS; stride: INTEGER);   (* 250 x 64 = 16,000 stores *)
  VAR j, k, ostep: INTEGER; a: sys.ADDRESS;
BEGIN
  IF stride = 1 THEN ostep := 64 ELSE ostep := 1 END;
  FOR j := 0 TO 249 DO
    a := base + j * ostep;
    FOR k := 0 TO 63 DO a^ := k; a := a + stride END
  END
END stores;

PROCEDURE loads(a: sys.ADDRESS): INTEGER;
  VAR i, s: INTEGER;
BEGIN
  s := 0;
  FOR i := 0 TO N - 1 DO s := s + INTEGER(a^); a := a + 1 END;
  RETURN s
END loads;

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

PROCEDURE pat(i, r: INTEGER): INTEGER;
BEGIN RETURN INTEGER(BITSET(i) / (BITSET(i) << 13) / (BITSET(r * 7 + 1) << (r MOD 29))) END pat;

PROCEDURE fillpat(r: INTEGER);
  VAR i: INTEGER; a: sys.ADDRESS;
BEGIN a := src; FOR i := 0 TO N - 1 DO a^ := pat(i, r); a := a + 1 END END fillpat;

PROCEDURE bcopy(): INTEGER;             (* the frame, src -> FB1, by the blitter: its status *)
  VAR s, guard: INTEGER;
BEGIN
  out(BLTDST, FB1 * 4); out(BLTSRC, INTEGER(src) * 4); out(BLTW, 320); out(BLTH, 200);
  out(BLTDS, 320); out(BLTSS, 320);
  out(BLTOP, INTEGER({0, 31}));         (* 1 = copy, bit 31 = go *)
  guard := 0;
  REPEAT s := inp(BLTOP); INC(guard) UNTIL NOT (31 IN BITSET(s)) OR (guard > 1000000);
  RETURN s
END bcopy;

PROCEDURE wrong(r: INTEGER): INTEGER;   (* FB1's words that are not pattern r *)
  VAR i, n: INTEGER; a: sys.ADDRESS;
BEGIN
  n := 0; a := fb;
  FOR i := 0 TO N - 1 DO IF INTEGER(a^) # pat(i, r) THEN INC(n) END; a := a + 1 END;
  RETURN n
END wrong;

PROCEDURE hw;
  VAR v, win, s, k, r: INTEGER;
BEGIN
  v := inp(CLEAN);
  IF INTEGER((BITSET(v) >> 16) * {0..15}) # 434Ch THEN
    std.print('hw: no clean walk in this bitstream (058h reads %$8h)\n', v); RETURN
  END;
  win := inp(WIN); out(WIN, 1);         (* the CPU may read FB1 *)
  FOR k := 1 TO 3 DO
    fillpat(k); out(CLEAN, 0); s := bcopy();
    std.print('hw: pattern %d stored, cleaned, blitted: %d words wrong (status %$8h)\n', k, wrong(k), s)
  END;
  fillpat(9); s := bcopy();
  std.print('hw: control, NOT cleaned: %d words wrong (must be > 0)\n', wrong(9));
  clear; FOR r := 1 TO reps DO fillpat(r); start; out(CLEAN, 0); stop END; report('clean');
  clear; FOR r := 1 TO reps DO start; out(CLEAN, 0); stop END; report('clean0');
  clear; FOR r := 1 TO reps DO start; s := bcopy(); stop END; report('blit');
  clear; FOR r := 1 TO reps DO fillpat(r); start; out(CLEAN, 0); s := bcopy(); stop END; report('hwcopy');
  std.print('hw: %d cleans so far\n', INTEGER(BITSET(inp(CLEAN)) * {0..15}));
  out(WIN, win)
END hw;

PROCEDURE small(to: sys.ADDRESS);
  VAR k: INTEGER;
BEGIN FOR k := 0 TO 15 DO low.move(to + k * 1000, src, 1000) END END small;

BEGIN
  IF NOT arg.number("reps", reps) THEN reps := 20 END;
  IF reps < 1 THEN reps := 1 END;
  env.allocate(src, NB);
  IF NOT env.done THEN std.print('cpbench: no memory\n'); HALT END;
  env.allocate(dst, NB);
  IF NOT env.done THEN std.print('cpbench: no memory\n'); HALT END;
  fb := sys.ADDRESS(FB1);
  fill(src, NB, 0); fill(dst, NB, 0);
  std.print('cpbench: %d reps, src %$8h dst %$8h fb %$8h, cycles at %d kHz\n',
            reps, INTEGER(src), INTEGER(dst), INTEGER(fb), KHZ);
  IF word("hw") THEN hw; HALT END;

  clear; FOR r := 1 TO reps DO start; low.move(dst, src, N); stop END; report('ram');
  clear; FOR r := 1 TO reps DO start; low.move(fb, src, N); stop END; report('fb');
  clear; FOR r := 1 TO reps DO fill(src, N, r); start; low.move(fb, src, N); stop END; report('fbdirty');
  clear; FOR r := 1 TO reps DO start; small(fb); stop END; report('fbsm');
  clear; FOR r := 1 TO reps DO start; small(dst); stop END; report('ramsm');
  clear; FOR r := 1 TO reps DO start; stores(fb, 1); stop END; report('st1');
  clear; FOR r := 1 TO reps DO start; stores(fb, 256); stop END; report('st256');
  clear; FOR r := 1 TO reps DO start; stores(dst, 1); stop END; report('ram1');
  clear; FOR r := 1 TO reps DO start; stores(dst, 256); stop END; report('ram256');
  clear; FOR r := 1 TO reps DO start; sink := sink + loads(src); stop END; report('rd');
  hw;
  std.print('cpbench: done (%d)\n', sink MOD 10)
END cpbench.
