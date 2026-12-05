MODULE wtest; (* wtest [n=N] [flush=0] [file] -- N rounds of what rx3 does to a
                 file, with NO console input: create, write 100 bytes, flush,
                 close. Splits the 20K's "hang after an rx3 transfer" (ROADMAP
                 direction 4 q. 6) from the UART: run it, then `cat` something.
                 Defaults: n=10, flush=1, file=/usr1/kb/wt.tmp. *)

IMPORT sys: SYSTEM;
IMPORT bio: BIO;
IMPORT std: StdIO;
IMPORT arg: tskArgs;

VAR f: bio.FILE;
    i, n, fl: INTEGER;
    buf: ARRAY [0..99] OF CHAR;

PROCEDURE round(VAL nm: ARRAY OF CHAR; k: INTEGER): BOOLEAN;
BEGIN
  bio.create(f, nm, 'w', 0);
  IF NOT bio.done THEN std.print("wtest: create failed, round %d\n", k); RETURN FALSE END;
  bio.write(f, sys.ADR(buf), 100);
  IF NOT bio.done THEN std.print("wtest: write failed, round %d\n", k); RETURN FALSE END;
  IF fl # 0 THEN bio.flush(f) END;
  bio.close(f);
  RETURN TRUE
END round;

PROCEDURE one(k: INTEGER): BOOLEAN;
BEGIN
  IF HIGH(arg.words) >= 0 THEN RETURN round(arg.words[0], k)
  ELSE RETURN round('/usr1/kb/wt.tmp', k)
  END
END one;

BEGIN
  IF NOT arg.number("n", n) THEN n := 10 END;
  IF NOT arg.number("flush", fl) THEN fl := 1 END;
  FOR i := 0 TO 99 DO buf[i] := CHAR(ORD('0') + i MOD 10) END;
  FOR i := 1 TO n DO
    IF NOT one(i) THEN HALT(1) END
  END;
  std.print("wtest: %d rounds done, flush=%d\n", n, fl)
END wtest.
