MODULE rtest; (* rtest file -- cat's reading calls one by one, a line after each
                 (open, eof, get, getch, close): which one hangs right after a
                 file write on the 20K (ROADMAP direction 4 q. 6). *)

IMPORT bio: BIO;
IMPORT std: StdIO;
IMPORT arg: tskArgs;

VAR f: bio.FILE;
    size: INTEGER;
    ch: CHAR;
    buf: ARRAY [0..63] OF CHAR;

PROCEDURE say(VAL what: ARRAY OF CHAR);
BEGIN
  IF bio.done THEN std.print("rtest: %s ok\n", what)
  ELSE std.print("rtest: %s FAILED %d\n", what, bio.error)
  END
END say;

BEGIN
  IF HIGH(arg.words) < 0 THEN std.print("rtest: no file\n"); HALT(1) END;
  std.print("rtest: before open\n");
  bio.open(f, arg.words[0], 'r');  say("open");
  IF NOT bio.done THEN HALT(1) END;
  size := bio.eof(f);              say("eof");
  std.print("rtest: size %d\n", size);
  bio.get(f, buf, 16);             say("get 16");
  bio.getch(f, ch);                say("getch");
  bio.close(f);                    say("close");
  std.print("rtest: done\n")
END rtest.
