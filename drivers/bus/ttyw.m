MODULE ttyw; (* diagnostics: open a terminal device and write to it, reporting every step -- 2026-11-24 *)
(* ttyw [DEV]   default /dev/tty1 *)
IMPORT  SYSTEM;
IMPORT  bio: BIO;
IMPORT  req: defRequest;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
VAR f: bio.FILE; s: ARRAY [0..31] OF CHAR; r: req.REQUEST; name: ARRAY [0..63] OF CHAR;
BEGIN
  IF HIGH(arg.words) >= 0 THEN name := arg.words[0] ELSE name := "/dev/tty1" END;
  bio.check_io(FALSE);
  bio.open(f, name, "w");
  std.print('ttyw: open %s: done %d error %h\n', name, ORD(bio.done), bio.error);
  IF NOT bio.done THEN HALT END;
  std.print('ttyw: kind %$8h\n', INTEGER(bio.kind(f)));
  s := "hello from ttyw" 36c;
  bio.write(f, SYSTEM.ADR(s), 16);
  std.print('ttyw: bio.write 16: done %d error %h iolen %d\n', ORD(bio.done), bio.error, bio.iolen);
  r.op := req.WRITE; r.buf := SYSTEM.ADR(s); r.pos := 0; r.len := 16; r.res := 0; r.drn := 0; r.ofs := 0;
  bio.doio(f, r);
  std.print('ttyw: doio WRITE: bio.done %d error %h r.res %h r.len %d r.pos %d\n', ORD(bio.done), bio.error, r.res, r.len, r.pos);
  bio.close(f)
END ttyw.
