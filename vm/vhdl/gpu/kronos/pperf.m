MODULE pperf; (* perf_ctr, both banks, from the shell -- 2026-12-01, direction 8 phase 0 *)
(* pperf run    -- clear every counter and start them
   pperf        -- stop, print bank 0 (the memory path) and bank 1 (the CPU path)
   pperf stop   -- stop without printing
   Bracket a benchmark: `pperf run`, the benchmark, `pperf`. Counters wrap at
   2^32 (84 s at 51 MHz) -- keep the window shorter, or use DOOM's -perf N.
   Bank 1 (perf_ctr.vhdl): instructions retired, D-stall clocks, I-stall
   clocks, way mispredicts, drawer clocks (SYS 10h-17h), all stalled clocks,
   stalled drawer clocks. *)
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST PERF = 50h;

VAR k: INTEGER;
    c: ARRAY [0..13] OF INTEGER;

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

BEGIN
  IF word("run") THEN out(PERF, 3); std.print('pperf: cleared, running\n'); HALT END;
  out(PERF, 0);                                 (* stop, bank 0 *)
  IF word("stop") THEN std.print('pperf: stopped\n'); HALT END;
  FOR k := 0 TO 6 DO c[k] := inp(PERF + 1 + k) END;
  out(PERF, 4);                                 (* bank 1, still stopped *)
  FOR k := 0 TO 6 DO c[7 + k] := inp(PERF + 1 + k) END;
  out(PERF, 0);                                 (* leave it on bank 0 *)
  std.print('bank0: cycles %d  rd %d  wr %d  busy %d  rowmiss %d  idle %d  access %d\n',
            c[0], c[1], c[2], c[3], c[4], c[5], c[6]);
  std.print('bank1: instr %d  dstall %d  istall %d  mispred %d  draw %d  stall %d  draws %d\n',
            c[7], c[8], c[9], c[10], c[11], c[12], c[13])
END pperf.
