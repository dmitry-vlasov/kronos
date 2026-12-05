MODULE kc; (* client: open PATH for writing, write 4 bytes, report each step *)

IMPORT  SYSTEM;
IMPORT  bio: BIO;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;

VAR f: bio.FILE; w: INTEGER;

BEGIN
  bio.check_io(FALSE);
  bio.open(f, arg.words[0], "w");
  std.print('kc: open %s done=%d error=%h\n', arg.words[0], ORD(bio.done), bio.error);
  IF NOT bio.done THEN HALT END;
  w := 12345;
  bio.write(f, SYSTEM.ADR(w), 4);
  std.print('kc: write done=%d error=%h iolen=%d\n', ORD(bio.done), bio.error, bio.iolen);
  bio.close(f);
  std.print('kc: close done=%d error=%h\n', ORD(bio.done), bio.error)
END kc.
