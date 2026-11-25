IMPLEMENTATION MODULE Dbg; (* 2026-11-25 *)
IMPORT SYSTEM;
IMPORT bio: BIO;
IMPORT str: Strings;
VAR f: bio.FILE; ok: BOOLEAN; s: ARRAY [0..255] OF CHAR; i: INTEGER;
PROCEDURE log(fmt: ARRAY OF CHAR; SEQ args: SYSTEM.WORD);
  VAR l: INTEGER;
BEGIN
  IF NOT ok THEN RETURN END;
  str.print(s, fmt, args);
  l := 0; WHILE (l <= HIGH(s)) & (s[l] # 0c) DO INC(l) END;
  bio.write(f, SYSTEM.ADR(s), l)
END log;
BEGIN
  FOR i := 0 TO HIGH(n) DO n[i] := 0 END;
  bio.open(f, "/dev/tty0", "w"); ok := bio.done
END Dbg.
