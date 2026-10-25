MODULE kbusd; (* the interprocessor bus as two Excelsior devices -- 2026-10-25 *)

(* Start once per boot (as NETslip):   kbusd
   It registers two special devices with the file system and takes interrupt
   line 3 (vector 13h) from the bus node of the WITH_KBUS host (doc/BUS.md 8):

     kbo0  WRITE:  word 0 = address, words 1.. = payload. Up to 255 payload
           words make one packet; a longer write is split into 255-word
           packets to the same address with consecutive SEQs (bulk: one call
           for a whole frame). A packet that fails all its tries ends the
           write: len = the bytes really sent (address word included).
           CONTROL 1 (bio.doio, op = 7 + 1*256) copies the driver's counters
           into buf: sent, retries, given up, received, duplicates dropped,
           ring-full events (6 words).
             address bits  3..0  destination node
                     bits 15..8  channel (16..255 are for programs)
                     bit  31     "use my SEQ": bits 27..24 are the sequence
                                 number to send (tests); otherwise the driver
                                 numbers the messages to each destination
           the request length must be a multiple of 4 and at least 4.
     kbi0  READ waits for the next message and returns word 0 = the header as
           received (bits 3..0 source, 7..4 destination, 15..8 channel,
           23..16 payload words, 27..24 sequence) and its payload words;
           a buffer shorter than the message gets as many words as fit.
           READY = bytes of the next message (0 = none); WAIT = until one.

   Two names because the file system holds a device's lock for the whole of a
   request: a reader waiting on kbi0 must not block a writer on kbo0.

   Receive: the interrupt copies each packet from the window into a ring of
   NSLOT messages and frees the node's buffer (that also drops the level
   interrupt). A full ring switches the receive interrupt off and leaves the
   packet in the node; the bus then refuses senders until a reader makes room
   (flow control -- nothing is lost). A repeated SEQ from the same source (a
   retried packet whose acknowledge was lost) is dropped.
   Send: in the writer's process. This node transmits unbuffered and the bus
   waits only 64 BCLK (~5 us) for each word, so the payload goes into the
   window with ONE block move, with interrupts off for that move.

   A refusal (the receiver's ring is full) is flow control, not an error: it
   is retried for up to BUSY tries (~1 s) before the TRIES budget is touched.
   Device nodes: kbusd makes /dev/kbo0 and /dev/kbi0 itself when they are
   missing (that needs the superuser once per system disk; by hand:
   `mknode /dev/kbo0 kbo0`, `mknode /dev/kbi0 kbi0`). Use the nodes: the
   ":kbo0" form fails (2026-10-25: 87h on every write, garbage from CONTROL).
   `kbusd stat [KBO0]` prints the node's registers and the driver's counters
   (KBO0 = a path to the kbo0 node, default /dev/kbo0): sent, retries, given
   up, received, duplicates, ring full, and the failed tries by reason.
   Options for measurements: -n leaves interrupts on during a send, -c skips
   the warm-up before each header (see `packet`).                           *)

IMPORT  SYSTEM;
IMPORT  cod: defCodes;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;
IMPORT  low: lowLevel;
IMPORT  bio: BIO;

TYPE ADDRESS = SYSTEM.ADDRESS;

CONST ID = 0E0h; STAT = 0E1h; CTL = 0E2h; ACK = 0E3h; CHMASK = 0E4h;
      TXHDR = 0E6h; RXHDR = 0E7h; ERRCNT = 0E8h; TXABT = 0E9h;  (* TXABT: ID version >= 2 *)
      IE_RX = 2; ARM = 8;                      (* CTL bits *)
      VECTOR = 13h * 2;                        (* interrupt line 3 -> Ipt 13h *)
      NSLOT = 8;
      TRIES = 8;
      BUSY = 1000;                             (* refusals waited out, ~1 ms each *)

VAR win  : ADDRESS;                            (* the data window, 7F4000h *)
    me   : INTEGER;                            (* this node's number *)
    ring : ARRAY [0..NSLOT-1] OF ARRAY [0..255] OF INTEGER;
    rlen : ARRAY [0..NSLOT-1] OF INTEGER;      (* words, header included *)
    head, tail, count: INTEGER;                (* count: written with interrupts off *)
    rxoff: BOOLEAN;                            (* the ring was full: IE_RX is off *)
    rdy  : os.signal_rec;                      (* one send per queued message *)
    lastseq: ARRAY [0..15] OF INTEGER;         (* duplicate filter, per source *)
    txseq  : ARRAY [0..15] OF INTEGER;         (* next SEQ, per destination *)
    txn, txretry, txfail, rxn, rxdup, rxfull: INTEGER;   (* the CONTROL 1 order *)
    abt: ARRAY [0..4] OF INTEGER;     (* aborted tries by TXABT: 0 no word from the CPU,
                                         1 receiver held RDY#, 2 grant withdrawn,
                                         3 cancelled; 4 of them before the first word *)
    hasabt: BOOLEAN;                  (* the bitstream has TXABT *)
    why: ARRAY [0..4] OF INTEGER;     (* failed tries: 0 no TX_DONE, 1 refused,
                                         2 not acknowledged, 3 aborted, 4 TX_BUSY stuck *)
    tbuf : ARRAY [0..255] OF INTEGER;          (* a payload, word-aligned *)
    driver, ipted: ADDRESS;                    (* the interrupt coroutine *)
    wsp  : ARRAY [0..255] OF INTEGER;
    oldv0, oldv1: SYSTEM.WORD;                 (* the vector we replaced *)
    park : os.signal_rec;
    nodi : BOOLEAN;                            (* -n: leave interrupts on during the move *)
    cold : BOOLEAN;                            (* -c: do NOT warm the move up (for comparison) *)
    scratch: INTEGER;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;
PROCEDURE di(): BITSET;  CODE cod.getm cod.copt 3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;
PROCEDURE transfer(VAR f,t: ADDRESS); CODE cod.tra END transfer;

PROCEDURE bit(x,i: INTEGER): BOOLEAN;
BEGIN RETURN i IN BITSET(x) END bit;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF    width = 4 THEN s := s * {0..3}
  ELSE                 s := s * {0..7}
  END;
  RETURN INTEGER(s)
END field;

(* ---------------------------------------------------------------- receive *)

PROCEDURE interrupt;
  VAR st,h,n,src,seq: INTEGER;
BEGIN
  LOOP
    st := inp(STAT);
    IF bit(st,4) THEN                                   (* RX_PKT *)
      IF count < NSLOT THEN
        h := inp(RXHDR); n := field(h,16,8);
        src := field(h,0,4); seq := field(h,24,4);
        IF lastseq[src] = seq THEN
          INC(rxdup)                                    (* a retry we already have *)
        ELSE
          lastseq[src] := seq;
          ring[tail][0] := h;
          IF n > 0 THEN low.move(SYSTEM.ADR(ring[tail][1]), win, n) END;
          rlen[tail] := n + 1;
          tail := (tail + 1) MOD NSLOT; INC(count); INC(rxn);
          os.send(rdy)
        END;
        out(ACK, 2)                                     (* free the node: irq drops *)
      ELSE
        out(CTL, ARM); rxoff := TRUE; INC(rxfull)      (* full: refuse until read *)
      END
    END;
    transfer(driver, ipted)
  END
END interrupt;

PROCEDURE take(VAR r: req.REQUEST);
  VAR m: BITSET; w,n: INTEGER;
BEGIN
  IF (r.pos MOD 4 # 0) OR (r.len < 4) THEN r.res := err.bad_parm; RETURN END;
  IF os.wait_del(-1, rdy) # 0 THEN r.res := err.ipted_op; RETURN END;
  w := rlen[head]; n := r.len DIV 4;
  IF n > w THEN n := w END;
  low.move(r.buf + r.pos DIV 4, SYSTEM.ADR(ring[head]), n);
  r.len := n * 4;
  m := di();
    head := (head + 1) MOD NSLOT; DEC(count);
    IF rxoff THEN rxoff := FALSE; out(CTL, IE_RX + ARM) END;
  ei(m)
END take;

PROCEDURE in_doio(VAR r: req.REQUEST);
BEGIN
  r.res := err.ok;
  CASE r.op MOD 256 OF
  |req.NOP:
  |req.READ:  take(r)
  |req.READY: IF count > 0 THEN r.len := rlen[head] * 4 ELSE r.len := 0 END
  |req.WAIT:  IF os.wait_del(-1, rdy) = 0 THEN os.send(rdy) ELSE r.res := err.ipted_op END
  ELSE        r.res := err.inv_op
  END
END in_doio;

(* ---------------------------------------------------------------- transmit *)

(* one packet of n words from tbuf; TRUE when acknowledged *)
PROCEDURE packet(hdr,n: INTEGER): BOOLEAN;
  VAR try,busy,st,ab,guard,res: INTEGER; m: BITSET;
BEGIN
  try := 1; busy := 0;
  WHILE try <= TRIES DO
    guard := 0;
    WHILE bit(inp(STAT),0) & (guard < 100000) DO INC(guard) END;   (* TX_BUSY *)
    IF guard >= 100000 THEN INC(why[4]) END;
    (* Warm the move up. The bus starts sending the moment the header is written
       and then waits only 64 BCLK (~128 CPU cycles) for the first payload word;
       a send reached through BIO and the file system finds lowLevel.move's code
       out of the caches, and fetching it took longer than that: 106 of 1000
       packets aborted. Moving one word to a scratch variable first brings the
       code (and tbuf's first line) in: 2 of 1000. Measured on the board
       2026-10-25. *)
    IF NOT cold THEN low.move(SYSTEM.ADR(scratch), SYSTEM.ADR(tbuf), 1) END;
    IF nodi THEN
      out(TXHDR, hdr);
      IF n > 0 THEN low.move(win, SYSTEM.ADR(tbuf), n) END
    ELSE
      m := di();
        out(TXHDR, hdr);
        IF n > 0 THEN low.move(win, SYSTEM.ADR(tbuf), n) END;
      ei(m)
    END;
    guard := 0;
    LOOP
      st := inp(STAT);
      IF bit(st,1) OR (guard >= 100000) THEN EXIT END;           (* TX_DONE *)
      INC(guard)
    END;
    res := field(st,2,4) MOD 4;
    out(ACK, 1);
    IF bit(st,1) & (res = 0) THEN INC(txn); RETURN TRUE END;
    IF NOT bit(st,1) THEN INC(why[0]) ELSE INC(why[res]) END;
    IF bit(st,1) & (res = 3) & hasabt THEN       (* ABORTED: ask the node why *)
      ab := inp(TXABT);
      FOR guard := 0 TO 3 DO IF bit(ab,guard) THEN INC(abt[guard]) END END;
      IF field(ab,8,8) = n THEN INC(abt[4]) END
    END;
    INC(txretry);
    IF bit(st,1) & (res = 1) & (busy < BUSY) THEN
      (* refused: the receiver's ring is full -- wait for its reader *)
      INC(busy); guard := 0; WHILE guard < 2000 DO INC(guard) END
    ELSE
      guard := 0; WHILE guard < 200 * try DO INC(guard) END;     (* back off *)
      INC(try)
    END
  END;
  INC(txfail);
  RETURN FALSE
END packet;

PROCEDURE send(VAR r: req.REQUEST);
  VAR a: ADDRESS; adr,dst,chan,seq,left,n,hdr,done: INTEGER; own: BOOLEAN;
BEGIN
  IF (r.pos MOD 4 # 0) OR (r.len MOD 4 # 0) OR (r.len < 4) THEN
    r.res := err.bad_parm; RETURN
  END;
  a := r.buf + r.pos DIV 4;
  adr := INTEGER(a^); a := a + 1;
  left := r.len DIV 4 - 1;
  dst := field(adr,0,4); chan := field(adr,8,8);
  own := bit(adr,31); seq := field(adr,24,4);
  done := 4;
  LOOP
    n := left; IF n > 255 THEN n := 255 END;
    IF NOT own THEN seq := txseq[dst]; txseq[dst] := (seq + 1) MOD 16 END;
    hdr := INTEGER( ((BITSET(seq)<<24) * {24..27}) + ((BITSET(n)<<16) * {16..23})
                  + ((BITSET(chan)<<8) * {8..15}) + ((BITSET(dst)<<4) * {4..7})
                  + (BITSET(me) * {0..3}) );
    IF n > 0 THEN low.move(SYSTEM.ADR(tbuf), a, n) END;
    IF NOT packet(hdr, n) THEN r.len := done; r.res := err.time_out; RETURN END;
    INC(done, n * 4); a := a + n; DEC(left, n);
    IF own THEN seq := (seq + 1) MOD 16 END;
    IF left <= 0 THEN EXIT END
  END;
  r.len := done
END send;

PROCEDURE counters(VAR r: req.REQUEST);
  VAR a: ADDRESS;
BEGIN
  IF (r.len < 24) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  a^ := txn; a := a + 1; a^ := txretry; a := a + 1; a^ := txfail; a := a + 1;
  a^ := rxn; a := a + 1; a^ := rxdup;   a := a + 1; a^ := rxfull;
  r.len := 24
END counters;

PROCEDURE aborts(VAR r: req.REQUEST);          (* CONTROL 3: the 5 abt[] counters *)
  VAR a: ADDRESS; i: INTEGER;
BEGIN
  IF (r.len < 20) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  FOR i := 0 TO 4 DO a^ := abt[i]; a := a + 1 END;
  r.len := 20
END aborts;

PROCEDURE reasons(VAR r: req.REQUEST);         (* CONTROL 2: the 5 why[] counters *)
  VAR a: ADDRESS; i: INTEGER;
BEGIN
  IF (r.len < 20) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  FOR i := 0 TO 4 DO a^ := why[i]; a := a + 1 END;
  r.len := 20
END reasons;

PROCEDURE out_doio(VAR r: req.REQUEST);
BEGIN
  r.res := err.ok;
  CASE r.op MOD 256 OF
  |req.NOP:
  |req.WRITE: send(r)
  |req.CONTROL: IF    r.op DIV 256 = 1 THEN counters(r)
                ELSIF r.op DIV 256 = 2 THEN reasons(r)
                ELSIF r.op DIV 256 = 3 THEN aborts(r)
                ELSE  r.res := err.inv_op END
  ELSE        r.res := err.inv_op
  END
END out_doio;

(* ---------------------------------------------------------------- life *)

PROCEDURE stop;                                 (* when the task ends *)
  VAR m: BITSET; a: ADDRESS;
BEGIN
  m := di();
    out(CTL, 0);
    a := VECTOR; a^ := oldv0; a := a + 1; a^ := oldv1;
  ei(m)
END stop;

PROCEDURE stat;
  VAR f: bio.FILE; r: req.REQUEST; c: ARRAY [0..5] OF INTEGER;
BEGIN
  std.print('kbusd: id %$4h  stat %$8h  errcnt %$8h\n',
            inp(ID) MOD 10000h, inp(STAT), inp(ERRCNT));
  IF HIGH(arg.words) >= 1 THEN bio.open(f, arg.words[1], "w") ELSE bio.open(f, "/dev/kbo0", "w") END;
  IF NOT bio.done THEN std.print('kbusd: no driver to ask (%s)\n', bio.ename); RETURN END;
  r.op := req.CONTROL + 256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 24;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: sent %d (retries %d, given up %d); received %d (duplicates %d, ring full %d)\n',
              c[0], c[1], c[2], c[3], c[4], c[5])
  ELSE std.print('kbusd: CONTROL failed: %h\n', r.res)
  END;
  r.op := req.CONTROL + 2*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 20;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: failed tries -- no TX_DONE %d, refused %d, not acked %d, aborted %d, busy stuck %d\n',
              c[0], c[1], c[2], c[3], c[4])
  END;
  IF field(inp(ID),8,8) < 2 THEN
    std.print('kbusd: (this bitstream cannot say why a send aborted: no TXABT)\n')
  ELSE
    r.op := req.CONTROL + 3*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 20;
    bio.doio(f, r);
    IF r.res = err.ok THEN
      std.print('kbusd: aborted because -- no word from the CPU %d, receiver busy %d, grant withdrawn %d, cancelled %d; before the first word %d\n',
                c[0], c[1], c[2], c[3], c[4])
    END
  END;
  bio.close(f)
END stat;

PROCEDURE node(path,dev: ARRAY OF CHAR);       (* make the device node if missing *)
BEGIN
  bio.check_io(FALSE);
  bio.mknode(path, dev);
  IF NOT bio.done & (bio.error # err.duplicate) THEN
    std.print('kbusd: cannot make %s (error %h) -- mknode %s %s as the superuser\n',
              path, bio.error, path, dev)
  END
END node;

VAR i: INTEGER; m: BITSET; a: ADDRESS;

BEGIN
  win := SYSTEM.ADDRESS(7F4000h);
  IF (HIGH(arg.words) >= 0) & (arg.words[0] = "stat") THEN stat; HALT END;
  IF inp(ID) MOD 10000h = 0 THEN
    std.print('kbusd: no bus node (ID reads 0) -- is the WITH_KBUS bitstream flashed?\n');
    HALT(1)
  END;
  me := field(inp(ID),0,4);
  nodi := arg.flag('-','n');
  cold := arg.flag('-','c');
  FOR i := 0 TO 15 DO lastseq[i] := -1; txseq[i] := 0 END;
  head := 0; tail := 0; count := 0; rxoff := FALSE;
  txn := 0; txretry := 0; txfail := 0; rxn := 0; rxdup := 0; rxfull := 0;
  FOR i := 0 TO 4 DO why[i] := 0; abt[i] := 0 END;
  hasabt := field(inp(ID),8,8) >= 2;
  os.ini_signal(rdy, os.break + os.sendup, 0);

  (* register first, then take the interrupt (NETslip's rule) *)
  i := fs.define_driver("kbo0", "", 0, fs.spec, out_doio);
  IF i # err.ok THEN std.print('kbusd: kbo0: error %h (already running?)\n', i); HALT(i) END;
  i := fs.define_driver("kbi0", "", 0, fs.spec, in_doio);
  IF i # err.ok THEN std.print('kbusd: kbi0: error %h\n', i); HALT(i) END;
  node("/dev/kbo0", "kbo0"); node("/dev/kbi0", "kbi0");

  m := di();
    os.new_process(interrupt, SYSTEM.ADR(wsp), SIZE(wsp), driver);
    a := VECTOR; oldv0 := a^; a^ := driver;
    a := a + 1;  oldv1 := a^; a^ := SYSTEM.ADR(ipted);
    out(CHMASK, 0FFFFh);
    out(ACK, 0Fh);
    out(CTL, IE_RX + ARM);
  ei(m);
  env.final(stop);
  std.print('kbusd: node %d, kbo0 (send) and kbi0 (receive) up', me);
  IF nodi THEN std.print(' (-n: interrupts stay on during a send)') END;
  IF cold THEN std.print(' (-c: the move NOT warmed up)') END;
  std.print('\n');
  env.become_ipr;
  os.ini_signal(park, {}, 0);
  LOOP os.wait(park) END
END kbusd.
