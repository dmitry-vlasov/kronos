MODULE iotest; (* iotest [op=5] [dsk=2] [sec=16376] [len=4096] [n=1] -- issue the
                  io2 disk instruction directly from a user task, bypassing the
                  OS's disk driver and file system: does the CPU-side handling
                  of a write op alone damage the machine (ROADMAP direction 4
                  q. 6)? op 5 ONLY on a WRITE_FAKE build (the words go nowhere);
                  op 4 (read) is harmless anywhere. *)

IMPORT sys: SYSTEM;
IMPORT std: StdIO;
IMPORT arg: tskArgs;
FROM SYSTEM IMPORT ADDRESS;

PROCEDURE diskop(op,d,s: INTEGER; buf: ADDRESS; len: INTEGER): BOOLEAN;
CODE 92h END diskop;

VAR buf: ARRAY [0..1023] OF INTEGER;
    op, dsk, sec, len, n, i: INTEGER;

BEGIN
  IF NOT arg.number("op",  op)  THEN op  := 5 END;
  IF NOT arg.number("dsk", dsk) THEN dsk := 2 END;
  IF NOT arg.number("sec", sec) THEN sec := 16376 END;
  IF NOT arg.number("len", len) THEN len := 4096 END;
  IF NOT arg.number("n",   n)   THEN n   := 1 END;
  FOR i := 0 TO 1023 DO buf[i] := i END;
  FOR i := 1 TO n DO
    IF diskop(op, dsk, sec, sys.ADR(buf), len) THEN
      std.print("iotest: op %d dsk %d sec %d len %d ok\n", op, dsk, sec, len)
    ELSE
      std.print("iotest: op %d dsk %d sec %d len %d FAILED\n", op, dsk, sec, len)
    END
  END
END iotest.
