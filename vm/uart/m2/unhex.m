MODULE unhex; (* unhex in.hex out -- decode a hex-text file (whitespace ignored)
                 to binary; prints "unhex: N bytes sum S" (S = byte sum MOD 65521)
                 for the host to compare. The Modula-2 twin of unhex.c, for a
                 machine without the C runtime (the Tang Nano 20K's card). *)

IMPORT  SYSTEM;
IMPORT  bio: BIO;
IMPORT  std: StdIO;
IMPORT  arg: tskArgs;

CONST N = 4096;

VAR fi, fo: bio.FILE;
    ib, ob: ARRAY [0..N-1] OF CHAR;
    i, k, got, n, sum, hi, v: INTEGER;
    ch: CHAR;

PROCEDURE hv(c: CHAR): INTEGER;
BEGIN
  IF (c >= '0') & (c <= '9') THEN RETURN ORD(c) - ORD('0') END;
  IF (c >= 'a') & (c <= 'f') THEN RETURN ORD(c) - ORD('a') + 10 END;
  IF (c >= 'A') & (c <= 'F') THEN RETURN ORD(c) - ORD('A') + 10 END;
  RETURN -1
END hv;

PROCEDURE flush;
BEGIN
  IF k > 0 THEN bio.write(fo, SYSTEM.ADR(ob), k); k := 0 END
END flush;

BEGIN
  IF HIGH(arg.words) # 1 THEN std.print('usage: unhex in.hex out\n'); HALT(1) END;
  bio.check_io(FALSE);
  bio.open(fi, arg.words[0], "r");
  IF NOT bio.done THEN std.print('cannot open %s\n', arg.words[0]); HALT(1) END;
  (* replace an existing file, as C's fopen(.., "w") does: bio.create refuses
     an existing name, and a push over a file then silently left the old one *)
  bio.unlink(arg.words[1]);
  bio.create(fo, arg.words[1], "w", 0);
  IF NOT bio.done THEN std.print('cannot create %s\n', arg.words[1]); HALT(1) END;
  n := 0; sum := 0; k := 0; hi := -1;
  LOOP
    bio.fread(fi, SYSTEM.ADR(ib), 0, N);
    got := bio.iolen;
    IF got <= 0 THEN EXIT END;
    FOR i := 0 TO got - 1 DO
      v := hv(ib[i]);
      IF v >= 0 THEN
        IF hi < 0 THEN hi := v
        ELSE
          v := hi * 16 + v; hi := -1;
          ob[k] := CHR(v); INC(k); INC(n); sum := (sum + v) MOD 65521;
          IF k = N THEN flush END
        END
      END
    END
  END;
  flush;
  bio.close(fo); bio.close(fi);
  std.print('unhex: %d bytes sum %d\n', n, sum)
END unhex.
