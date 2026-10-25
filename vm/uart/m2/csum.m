MODULE csum; (* csum <file> -- print "csum <file> <bytes> <sum>", sum = byte sum
                MOD 65521, to verify a deployed file against the host. The
                Modula-2 twin of csum.c (no C runtime needed). *)

IMPORT  SYSTEM;
IMPORT  bio: BIO;
IMPORT  std: StdIO;
IMPORT  arg: tskArgs;

CONST N = 4096;

VAR f: bio.FILE;
    b: ARRAY [0..N-1] OF CHAR;
    i, got, n, s: INTEGER;

BEGIN
  IF HIGH(arg.words) # 0 THEN std.print('usage: csum <file>\n'); HALT(1) END;
  bio.check_io(FALSE);
  bio.open(f, arg.words[0], "r");
  IF NOT bio.done THEN std.print('csum: cannot open %s\n', arg.words[0]); HALT(1) END;
  n := 0; s := 0;
  LOOP
    bio.fread(f, SYSTEM.ADR(b), 0, N);
    got := bio.iolen;
    IF got <= 0 THEN EXIT END;
    FOR i := 0 TO got - 1 DO s := (s + ORD(b[i])) MOD 65521 END;
    INC(n, got)
  END;
  bio.close(f);
  std.print('csum %s %d %d\n', arg.words[0], n, s)
END csum.
