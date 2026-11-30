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
   FB1 (1BC000h) is DOOM's second buffer: nothing shows it while the console is up. *)
IMPORT  sys: SYSTEM;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  env: tskEnv;
IMPORT  low: lowLevel;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST N = 16000; NB = 16384; FB1 = 1BC000h; PERF = 50h; KHZ = 51000;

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
  std.print('cpbench: done (%d)\n', sink MOD 10)
END cpbench.
