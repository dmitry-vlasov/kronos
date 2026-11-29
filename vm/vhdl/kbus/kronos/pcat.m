MODULE pcat; (* a paced cat for the bus terminal -- 2026-11-29 *)
(* pcat FILE [ms=M] [from=L] [to=L]   prints lines L.. of FILE (default all), waiting M ms
   (default 40) after each, so that kterm on the host, whose console ring holds 8 packets,
   drops nothing (a plain cat of a long file loses most of it there). Reads at most 256 KB. *)
IMPORT  SYSTEM;
IMPORT  std: Terminal;
IMPORT  bio: BIO;
IMPORT  arg: tskArgs;
IMPORT  tim: Time;

CONST MAX = 262144;
VAR buf: ARRAY [0..MAX-1] OF CHAR;
    line: ARRAY [0..255] OF CHAR;
    f: bio.FILE;
    len, i, j, ms, ln, from, to: INTEGER;
BEGIN
  bio.check_io(FALSE);
  IF HIGH(arg.words) < 0 THEN std.print('pcat FILE [ms=M] [from=L] [to=L]\n'); HALT END;
  IF NOT arg.number("ms", ms) THEN ms := 40 END;
  IF NOT arg.number("from", from) THEN from := 1 END;
  IF NOT arg.number("to", to) THEN to := MAX END;
  bio.open(f, arg.words[0], "r");
  IF NOT bio.done THEN std.print('pcat: %s: %s\n', arg.words[0], bio.ename); HALT END;
  len := bio.eof(f); IF len > MAX THEN len := MAX END;
  bio.fread(f, SYSTEM.ADR(buf), 0, len);
  bio.close(f);
  i := 0; ln := 1;
  WHILE i < len DO
    j := 0;
    WHILE (i < len) & (buf[i] # 12c) & (buf[i] # 15c) & (buf[i] # 36c) DO
      IF j < HIGH(line) THEN line[j] := buf[i]; INC(j) END; INC(i)
    END;
    line[j] := 0c;
    IF (i < len) & ((buf[i] = 15c) OR (buf[i] = 36c)) THEN INC(i) END;
    IF (i < len) & (buf[i] = 12c) THEN INC(i) END;
    IF (ln >= from) & (ln <= to) THEN std.print('%4d %s\n', ln, line); tim.delay(ms, tim.milisec) END;
    INC(ln)
  END;
  std.print('pcat: %d lines, %d bytes\n', ln - 1, len)
END pcat.
