MODULE kbdtest; (* the bus through kbusd's devices, against the 20K's exerciser *)

(*   kbdtest [n=COUNT] [me=N] [peer=N] [bulk] [OUT IN]
                                         default OUT = ":kbo0", IN = ":kbi0"
     (the ":name" form needs the superuser; otherwise make device nodes:
      mknode /usr1/c2/kbo0 kbo0; mknode /usr1/c2/kbi0 kbi0)
   Sends COUNT messages to node 1 with kbus_pattern payloads (lengths 0..63,
   channels 16..31, its own SEQ numbers), reads and checks every message that
   arrives in between, and prints the totals. Needs kbusd running.
   bulk: each write is 8 full packets (8 x 255 words) in ONE call, COUNT
   writes; then the driver's counters (CONTROL 1) are printed too.
   me/peer (default 0 and 1): this node's number and the destination. The
   test is symmetric -- two Kronos machines each run it with the numbers
   swapped (host: kbdtest; the 20K card: kbdtest me=1 peer=0) and each
   checks the other's patterns.                                             *)

IMPORT  SYSTEM;
IMPORT  bio: BIO;
IMPORT  req: defRequest;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;

VAR ME, PEER: INTEGER;
    fo, fi: bio.FILE;
    obuf: ARRAY [0..8*255] OF INTEGER;
    ibuf: ARRAY [0..255] OF INTEGER;
    lastseq: ARRAY [0..15] OF INTEGER;
    n, i, sent, sfail, got, wrong, dup, polls, bseq: INTEGER;
    ctr: ARRAY [0..5] OF INTEGER;
    rq: req.REQUEST;

PROCEDURE xorshift(s: BITSET): BITSET;
BEGIN
  s := s / ((s<<13) * {13..31});
  s := s / ((s>>17) * {0..14});
  s := s / ((s<<5)  * {5..31});
  RETURN s
END xorshift;

PROCEDURE pattern(src,seq,chan,idx: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := ((BITSET(src)<<28) * {28..31}) + ((BITSET(seq)<<24) * {24..27})
     + ((BITSET(chan)<<16) * {16..23}) + (BITSET(idx) * {0..15});
  s := s / ((BITSET(0A5C3h)<<16) + BITSET(961Eh));
  IF s = {} THEN s := {0} END;
  RETURN INTEGER(xorshift(xorshift(s)))
END pattern;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF width = 4 THEN s := s * {0..3} ELSE s := s * {0..7} END;
  RETURN INTEGER(s)
END field;

PROCEDURE ready(): INTEGER;                     (* bytes of the next message *)
BEGIN
  rq.op := req.READY; rq.len := 0;
  bio.doio(fi, rq);
  RETURN rq.len
END ready;

PROCEDURE receive;
  VAR h,src,chan,len,seq,k: INTEGER; ok: BOOLEAN;
BEGIN
  WHILE ready() > 0 DO
    bio.fread(fi, SYSTEM.ADR(ibuf), 0, 1024);
    IF NOT bio.done THEN std.print('kbdtest: read error %h\n', bio.error); RETURN END;
    h := ibuf[0];
    src := field(h,0,4); chan := field(h,8,8); len := field(h,16,8); seq := field(h,24,4);
    ok := (bio.iolen = (len + 1) * 4) & (field(h,4,4) = ME);
    FOR k := 0 TO len - 1 DO
      IF ibuf[k + 1] # pattern(src,seq,chan,k) THEN ok := FALSE END
    END;
    IF NOT ok THEN INC(wrong)
    ELSIF lastseq[src] = seq THEN INC(dup)
    ELSE INC(got); lastseq[src] := seq
    END
  END
END receive;

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR j: INTEGER;
BEGIN
  FOR j := 0 TO HIGH(arg.words) DO IF arg.words[j] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

PROCEDURE send(k: INTEGER);
  VAR chan,len,seq,j: INTEGER;
BEGIN
  chan := 16 + k MOD 16; len := k MOD 64; seq := k MOD 16;
  obuf[0] := INTEGER({31} + ((BITSET(seq)<<24) * {24..27})
                    + ((BITSET(chan)<<8) * {8..15}) + (BITSET(PEER) * {0..3}));
  FOR j := 0 TO len - 1 DO obuf[j + 1] := pattern(ME,seq,chan,j) END;
  bio.write(fo, SYSTEM.ADR(obuf), (len + 1) * 4);
  IF bio.done THEN INC(sent)
  ELSE
    IF sfail = 0 THEN std.print('kbdtest: write: error %h (%s), %d bytes went\n', bio.error, bio.ename, bio.iolen) END;
    INC(sfail)
  END
END send;

(* bulk: 8 packets of 255 words to PEER in one write, SEQs bseq..bseq+7 *)
PROCEDURE sendbulk;
  VAR chan,p,j: INTEGER;
BEGIN
  chan := 16 + bseq MOD 16;
  obuf[0] := INTEGER({31} + ((BITSET(bseq)<<24) * {24..27})
                    + ((BITSET(chan)<<8) * {8..15}) + (BITSET(PEER) * {0..3}));
  FOR p := 0 TO 7 DO
    FOR j := 0 TO 254 DO obuf[1 + p*255 + j] := pattern(ME,(bseq + p) MOD 16,chan,j) END
  END;
  bio.write(fo, SYSTEM.ADR(obuf), (1 + 8*255) * 4);
  IF bio.done THEN INC(sent, 8)
  ELSE
    IF sfail = 0 THEN std.print('kbdtest: bulk write: error %h (%s), %d bytes went\n', bio.error, bio.ename, bio.iolen) END;
    INC(sfail)
  END;
  bseq := (bseq + 8) MOD 16
END sendbulk;

VAR words: INTEGER;

BEGIN
  IF arg.flag('-','-') OR word("help") THEN
    std.print('kbdtest [n=COUNT] [me=N] [peer=N] [bulk] [OUT IN]   -- the bus through kbusd (kbo0/kbi0)\n'); HALT
  END;
  IF NOT arg.number("n", n) THEN n := 1000 END;
  IF NOT arg.number("me", ME) THEN ME := 0 END;
  IF NOT arg.number("peer", PEER) THEN PEER := 1 END;
  words := HIGH(arg.words) + 1; IF word("bulk") THEN DEC(words) END;
  IF words >= 2 THEN                          (* the paths are the LAST two words *)
    bio.open(fo, arg.words[HIGH(arg.words)-1], "w"); bio.check_io(TRUE);
    bio.open(fi, arg.words[HIGH(arg.words)],   "r"); bio.check_io(TRUE)
  ELSE
    bio.open(fo, ":kbo0", "w"); bio.check_io(TRUE);
    bio.open(fi, ":kbi0", "r"); bio.check_io(TRUE)
  END;
  bio.check_io(FALSE);              (* a refused send is counted, not fatal *)
  FOR i := 0 TO 15 DO lastseq[i] := -1 END;
  sent := 0; sfail := 0; got := 0; wrong := 0; dup := 0;
  bseq := 0;
  IF word("bulk") THEN
    FOR i := 0 TO n - 1 DO sendbulk; receive END
  ELSE
    FOR i := 0 TO n - 1 DO send(i); receive END
  END;
  FOR polls := 1 TO 20000 DO receive END;
  std.print('kbdtest: sent %d ok, %d failed; received %d good, %d wrong, %d dup\n',
            sent, sfail, got, wrong, dup);
  rq.op := req.CONTROL + 256; rq.buf := SYSTEM.ADR(ctr); rq.pos := 0; rq.len := 24;
  bio.doio(fo, rq);
  IF rq.res = 0 THEN
    std.print('kbusd:   sent %d (retries %d, given up %d); received %d (duplicates %d, ring full %d)\n',
              ctr[0], ctr[1], ctr[2], ctr[3], ctr[4], ctr[5])
  END;
  bio.close(fo); bio.close(fi)
END kbdtest.
