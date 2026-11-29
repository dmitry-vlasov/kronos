MODULE kbpeek; (* log every message that reaches /dev/kbi0 -- 2026-11-29 *)
(* kbpeek [file=F] [-q] &    reads /dev/kbi0 for ever (each read waits for the next message, so it
   costs nothing while the bus is quiet) and appends one line per message to F (default
   /usr1/c2/kbpeek.txt): uptime, source, destination, channel, payload words, SEQ, the retry
   bit (28), and the first four payload words. It is also the reader the host's kbi0 ring
   otherwise lacks: messages on channels that kbusd does not serve itself pile up in that ring,
   and when it is full the node refuses EVERYTHING, the console included (2026-11-29: nine
   unexplained messages from the card deadlocked the bus). -q: one line at start, then silent. *)
IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  bio: BIO;
IMPORT  arg: tskArgs;
IMPORT  str: Strings;
IMPORT  tim: Time;

VAR fi: bio.FILE;
    ibuf: ARRAY [0..255] OF INTEGER;
    line: ARRAY [0..255] OF CHAR;
    fname: ARRAY [0..63] OF CHAR;
    fs: STRING;
    h, n, k, count: INTEGER;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x) >> lo;
  IF width = 4 THEN s := s * {0..3} ELSE s := s * {0..7} END;
  RETURN INTEGER(s)
END field;

PROCEDURE save;
  VAR f: bio.FILE;
BEGIN
  bio.open(f, fname, "w");
  IF NOT bio.done & (bio.error = err.no_entry) THEN
    bio.create(f, "", "w", 1);
    IF bio.done THEN bio.link(f, fname, "") END
  END;
  IF NOT bio.done THEN RETURN END;
  bio.seek(f, 0, 2);
  bio.write(f, SYSTEM.ADR(line), str.len(line));
  bio.close(f)
END save;

BEGIN
  bio.check_io(FALSE);
  IF arg.string("file", fs) THEN str.copy(fname, fs) ELSE str.copy(fname, "/usr1/c2/kbpeek.txt") END;
  bio.open(fi, "/dev/kbi0", "r");
  IF NOT bio.done THEN str.print(line, 'kbpeek: cannot open /dev/kbi0\n'); save; HALT END;
  str.print(line, '=== kbpeek start  uptime %d s\n', tim.sys_time(tim.sec)); save;
  count := 0;
  LOOP
    bio.fread(fi, SYSTEM.ADR(ibuf), 0, SIZE(ibuf) * 4);
    IF bio.done THEN
      INC(count);
      h := ibuf[0]; n := bio.iolen DIV 4 - 1;
      str.print(line, '%d  t %d  src %d dst %d chan %d len %d seq %d retry %d  iolen %d  hdr %$8h |',
                count, tim.sys_time(tim.sec), field(h,0,4), field(h,4,4), field(h,8,8),
                field(h,16,8), field(h,24,4), field(h,28,4) MOD 2, bio.iolen, h);
      FOR k := 1 TO 4 DO
        IF k <= n THEN str.append(line, ' %$8h', ibuf[k]) END
      END;
      str.append(line, '\n'); save
    ELSE
      str.print(line, 'kbpeek: read error %h -- stopping\n', bio.error); save; HALT
    END
  END
END kbpeek.
