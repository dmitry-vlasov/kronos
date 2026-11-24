MODULE kterm; (* a terminal on the interprocessor bus: log into the other Kronos -- 2026-11-24 *)

(* kterm [node]      node 1 = the Tang Nano 20K (the default); Ctrl-Q leaves.
   The keys typed here go as packets on channel 5 to the node's TT2KB, the
   terminal driver that serves a `login` on its tty1/key1; what that shell
   prints comes back on channel 5 through kbusd's /dev/kbi1 and is written to
   this terminal unchanged (ANSI, as TT2ANSI would write it here). One byte
   per payload word, up to 255 a packet. Needs kbusd on both machines and
   TT2KB on the other. A host kbusd without kbi1 (before 2026-11-24): kbi0 is
   read instead, which gpush also needs -- do not run both then.
   The break key is off while kterm runs (Ctrl-C goes to the other machine)
   and on again when it leaves.  *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  arg: tskArgs;
IMPORT  nms: Strings;
IMPORT  std: Terminal;
IMPORT  key: Keyboard;
IMPORT  bio: BIO;

CONST CONCH = 5;
      QUIT  = 021c;                              (* Ctrl-Q *)

VAR fi, fo: bio.FILE;
    ibuf: ARRAY [0..255] OF INTEGER;             (* header + bytes received *)
    obuf: ARRAY [0..255] OF INTEGER;             (* address word + keys *)
    str : ARRAY [0..255] OF CHAR;
    rq  : req.REQUEST;
    node, n, i, w, pos, inpk, outpk: INTEGER;
    ch  : CHAR;
    did, quit, done: BOOLEAN;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF width = 4 THEN s := s * {0..3} ELSE s := s * {0..7} END;
  RETURN INTEGER(s)
END field;

PROCEDURE pending(): INTEGER;                   (* bytes of the next message waiting *)
BEGIN
  rq.op := req.READY; rq.len := 0; rq.pos := 0; rq.buf := NIL; rq.res := err.ok;
  bio.doio(fi, rq);
  IF rq.res # err.ok THEN RETURN 0 END;
  RETURN rq.len
END pending;

BEGIN
  node := 1;
  IF HIGH(arg.words) >= 0 THEN
    pos := 0; done := TRUE; nms.iscan(node, arg.words[0], pos, done);
    IF NOT done OR (node < 0) OR (node > 15) THEN
      std.print('kterm [node]   -- a terminal on the bus; node 1 = the Tang Nano 20K; Ctrl-Q leaves\n'); HALT
    END
  END;
  bio.check_io(FALSE);
  bio.open(fo, "/dev/kbo0", "w");
  IF NOT bio.done THEN std.print('kterm: cannot open /dev/kbo0 (%h) -- is kbusd running?\n', bio.error); HALT(1) END;
  bio.open(fi, "/dev/kbi1", "r");
  IF NOT bio.done THEN
    bio.open(fi, "/dev/kbi0", "r");
    IF NOT bio.done THEN std.print('kterm: cannot open /dev/kbi0 (%h)\n', bio.error); HALT(1) END;
    std.print('kterm: no /dev/kbi1 (an old kbusd): reading kbi0, which gpush needs too\n')
  END;
  std.print('kterm: node %d on channel %d; Ctrl-Q leaves\n', node, CONCH);
  IF pending() > 0 THEN std.print('kterm: (output that waited for a reader follows)\n') END;
  key.set_break(0);
  obuf[0] := node MOD 16 + CONCH*256;
  inpk := 0; outpk := 0; quit := FALSE;
  LOOP
    did := FALSE;
    n := 0;
    WHILE (key.ready() > 0) & (n < 255) & NOT quit DO
      key.read(ch);
      IF ch = QUIT THEN quit := TRUE ELSE INC(n); obuf[n] := ORD(ch) END
    END;
    IF n > 0 THEN
      bio.write(fo, SYSTEM.ADR(obuf), (n+1)*4);
      IF bio.done THEN INC(outpk) END;
      did := TRUE
    END;
    IF quit THEN EXIT END;
    IF pending() > 0 THEN
      bio.fread(fi, SYSTEM.ADR(ibuf), 0, BYTES(ibuf));   (* fread: a short read is not an error *)
      IF bio.done & (bio.iolen >= 4) & (field(ibuf[0],8,8) = CONCH) THEN
        w := bio.iolen DIV 4 - 1;
        FOR i := 1 TO w DO str[i-1] := CHAR(ibuf[i] MOD 256) END;
        IF w > 0 THEN std.write(str, 0, w) END;
        INC(inpk)
      END;
      did := TRUE
    END;
    IF NOT did THEN key.wait(20) END
  END;
  key.set_break(1);
  std.print('\nkterm: back (%d packets out, %d in)\n', outpk, inpk)
END kterm.
