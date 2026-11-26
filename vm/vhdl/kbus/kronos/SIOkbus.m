IMPLEMENTATION MODULE SIOkbus; (* SIOqqBUS's interface over the interprocessor bus -- 2026-11-24 *)

(*$T-*)

(* TT2ANSI's serial line, served by kbusd's devices instead of a DL11 (BUS.md 8,
   GPU.md): bytes arrive as packets on channel CONCH, read from /dev/kbi1; bytes
   leave as packets written to /dev/kbo0 for the peer node (init's `csr` is the
   node, 0 = the host; `trap` is unused). One byte per payload word, up to PKT
   bytes a packet. Output nobody receives is dropped by the peer's kbusd (its
   console ring drops when full) and a failed send is ignored here, so a shell
   on this terminal never hangs on a silent peer.
   A driver's doio runs in the CLIENT's process, where only the resident kernel
   modules may be called (a library such as BIO is another task's instance
   there; a call does nothing -- 2026-11-24, found on silicon). So read and
   write only move bytes between rings and signals; the bus I/O is done by this
   task's own processes: get() in TT2ANSI's monitor (blocking in kbusd's kbi1
   read) and `sender`, a process made at init that drains the output ring into
   kbo0 packets.
   2026-11-26: MOUSE WORDS. A payload word is a byte (0..255) or, with 4Dh ('M') in its
   top byte, a mouse event from the host's USB mouse (kterm reads it there):
   bits 23:16 buttons (0 left, 1 right, 2 middle), 15:8 dy, 7:0 dx, both signed bytes,
   +dy = UP (CPD's sense). get() hands it to busmouse (/dev/mou0, CONTROL 10h inject,
   as TT2KB's keyboard mouse mode does; since 2026-11-26 as an unlocked READY with r.len =
   'MOUS', see busmouse.m) instead of the key stream; no mou0 = dropped.
   2026-11-26: SCREEN WORDS from kterm. 54h ('T') in the top byte = kterm is leaving: note
   the GPU's video mode (VMODE, I/O 100h) and show the text console (mode 0), so the host's
   prompt is visible even when a program here holds a graphics screen. 47h ('G') = kterm is
   back: restore the noted mode, if any (a program left in graphics shows again).  *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT   os: osKernel;
IMPORT   fs: osFiles;
IMPORT  bio: BIO;
IMPORT  std: Terminal;                       (* this task's console: the first failures *)

CONST CONCH = 5;                             (* the console channel = kbusd's kbi1 *)
      PKT   = 255;                           (* bytes a packet carries *)

VAR   NL, NULL: CHAR;
      kbuf: ARRAY [0..1023] OF CHAR;         (* received, not yet decoded: get() *)
      ibuf: ARRAY [0..1023] OF CHAR;         (* decoded keys: put() -> read() *)
      kbeg,kend, ibeg,iend: INTEGER;
      iready: os.signal_rec;
      fi, fo: bio.FILE;                      (* /dev/kbi1, /dev/kbo0 *)
      adr   : INTEGER;                       (* the address word: peer node, channel *)
      pkt   : ARRAY [0..255] OF INTEGER;     (* a received packet: header, bytes *)
      obuf  : ARRAY [0..255] OF INTEGER;     (* address word, bytes to send *)
      oring : ARRAY [0..4095] OF CHAR;       (* output: write() -> sender *)
      obeg, oend: INTEGER;
      osig  : os.signal_rec;                 (* bytes in the ring *)
      sp    : os.process;                    (* the sender *)
      up    : BOOLEAN;
      nsent, nfail, rfail: INTEGER;          (* packets sent, sends failed, reads failed *)
      mfile : fs.FILE;                       (* /dev/mou0, opened at the first mouse word *)
      mopen : BOOLEAN;

TYPE str_ptr = POINTER TO ARRAY [0..0] OF CHAR;

PROCEDURE read(VAR r: req.REQUEST);
  VAR l,n: INTEGER;
    str: str_ptr;
BEGIN
  WITH r DO
    str:=buf; l:=len; len:=0;
    WHILE l>0 DO
      n:=os.wait_del(0,iready);
      ASSERT(n IN {0,1},n+100h);
      IF n=1 THEN res:=err.ipted_op; RETURN END;
      str^[pos]:=coder[ibuf[ibeg]];
      DEC(l); INC(len); INC(pos);
      ibeg:=(ibeg+1) MOD BYTES(ibuf)
    END
  END
END read;

PROCEDURE oput(ch: CHAR);                    (* into the output ring; waits for room *)
  VAR i: INTEGER;
BEGIN
  i:=(oend+1) MOD BYTES(oring);
  WHILE i=obeg DO os.delay(1) END;
  oring[oend]:=ch; oend:=i
END oput;

PROCEDURE write(VAR r: req.REQUEST);         (* the client's process: ring and signal only *)
  VAR s: str_ptr;  ch: CHAR;
  p,l: INTEGER;
BEGIN
  l:=r.len; p:=r.pos; s:=r.buf;
  IF l<=0 THEN RETURN END;
  WHILE l>0 DO
    ch:=s^[p]; INC(p); DEC(l);
    IF ch=NL THEN oput(15c); ch:=12c END;
    oput(ch)
  END;
  os.send(osig);
  r.pos:=p
END write;

PROCEDURE sender;                            (* this task's process: ring -> kbo0 packets *)
  VAR n: INTEGER;
BEGIN
  std.print('SIOkbus: sender running\n');
  LOOP
    WHILE obeg=oend DO os.wait(osig) END;
    n:=0;
    WHILE (obeg#oend) & (n<PKT) DO
      INC(n); obuf[n]:=ORD(oring[obeg]); obeg:=(obeg+1) MOD BYTES(oring)
    END;
    obuf[0]:=adr;
    bio.write(fo,SYSTEM.ADR(obuf),(n+1)*4);  (* a failure: nobody listens *)
    IF bio.done THEN INC(nsent)
    ELSE
      INC(nfail);
      IF nfail<=3 THEN std.print('SIOkbus: send %d failed %h after %d bytes\n', nfail, bio.error, bio.iolen) END
    END
  END
END sender;

PROCEDURE wait(VAR r: req.REQUEST);
  VAR i: INTEGER;
BEGIN
  i:=(r.len+19) DIV 20;
  i:=os.wait_del(i,iready);
  IF    i=1 THEN r.res:=err.ipted_op
  ELSIF i<0 THEN r.res:=err.time_out
  ELSE  os.send(iready)
  END
END wait;

PROCEDURE get_spec(VAR r: req.REQUEST);
BEGIN
  r.smode :=req.parNO+req.stops1;
  r.baud  :=19200;
  r.xon   :=21c;
  r.xoff  :=23c;
  r.trtin :=NIL;
  r.trtout:=NIL
END get_spec;

PROCEDURE ready_no(VAR r: req.REQUEST);
BEGIN
  IF ibeg<=iend THEN r.len:=iend-ibeg ELSE r.len:=BYTES(ibuf)-(ibeg-iend) END
END ready_no;

PROCEDURE doio(VAR r: req.REQUEST);
BEGIN
  r.res:=err.ok;
  CASE r.op OF
  |req.NOP      :
  |req.READ     : read (r)
  |req.WAIT     : wait (r)
  |req.READY    : ready_no(r)
  |req.WRITE    : write(r)
  |req.POWER_OFF:
  |req.GET_SPEC : get_spec(r)
  ELSE
    r.res:=err.inv_op
  END
END doio;

PROCEDURE put(ch: CHAR);
  VAR i: INTEGER;
BEGIN
  i:=(iend+1) MOD BYTES(ibuf);
  IF i#ibeg THEN ibuf[iend]:=ch; iend:=i; os.send(iready) END
END put;

CONST MOUSE = 4Dh;                           (* the top byte of a mouse word *)
      TEXT  = 54h;  GRAPH = 47h;             (* the top byte of a screen word *)
      VMODE = 100h;                          (* the GPU's video mode register *)

VAR   saved: INTEGER;                        (* the mode noted at TEXT, 0 = none *)

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

PROCEDURE screen(w: INTEGER);
BEGIN
  IF w DIV 1000000h = TEXT THEN
    saved:=inp(VMODE) MOD 4;
    IF saved#0 THEN out(VMODE,0) END
  ELSIF saved#0 THEN
    out(VMODE,saved); saved:=0
  END
END screen;

PROCEDURE mouse(w: INTEGER);                 (* a mouse word -> busmouse's queue *)
  VAR r: req.REQUEST; a: ARRAY [0..2] OF INTEGER; res: INTEGER; dev: fs.FILE;
BEGIN
  IF NOT mopen THEN
    IF fs.open(fs.root(),dev,"dev",{})#err.ok THEN RETURN END;
    IF fs.open(dev,mfile,"mou0",{})#err.ok THEN RETURN END;
    mopen:=TRUE
  END;
  a[0]:=w MOD 256;           IF a[0]>=128 THEN a[0]:=a[0]-256 END;
  a[1]:=w DIV 256 MOD 256;   IF a[1]>=128 THEN a[1]:=a[1]-256 END;
  a[2]:=w DIV 10000h MOD 8;
  (* READY with r.len = 'MOUS': busmouse queues it WITHOUT the device lock, which a
     reader blocked in READ holds (a CONTROL here deadlocked against ped, 2026-11-26) *)
  r.op:=req.READY; r.buf:=SYSTEM.ADR(a); r.len:=4D4F5553h; r.pos:=0; r.ofs:=0;
  res:=fs.doio(mfile,r)
END mouse;

PROCEDURE get(): CHAR;
  VAR ch: CHAR; n,i: INTEGER;
BEGIN
  WHILE kbeg=kend DO                         (* nothing left: the next packet *)
    (* fread, not read: a packet is shorter than the buffer, and bio.read
       calls a short read an error (no_data) -- the trap of 2026-11-24 *)
    bio.fread(fi,SYSTEM.ADR(pkt),0,BYTES(pkt));
    IF bio.done THEN
      n:=bio.iolen DIV 4 - 1;                (* payload words = bytes *)
      FOR i:=1 TO n DO
        IF pkt[i] DIV 1000000h = MOUSE THEN mouse(pkt[i])
        ELSIF (pkt[i] DIV 1000000h = TEXT) OR (pkt[i] DIV 1000000h = GRAPH) THEN screen(pkt[i])
        ELSIF (kend+1) MOD BYTES(kbuf) # kbeg THEN
          kbuf[kend]:=CHAR(pkt[i] MOD 256); kend:=(kend+1) MOD BYTES(kbuf)
        END
      END
    ELSE
      INC(rfail);
      IF rfail<=3 THEN std.print('SIOkbus: kbi1 read failed %h\n', bio.error) END;
      os.delay(5)                            (* kbusd gone: do not spin *)
    END
  END;
  ch:=kbuf[kbeg]; kbeg:=(kbeg+1) MOD BYTES(kbuf);
  RETURN ch
END get;

PROCEDURE init(csr: INTEGER; trap: SYSTEM.ADDRESS): INTEGER;
BEGIN
  bio.check_io(FALSE);
  bio.open(fi,"/dev/kbi1","r");
  IF NOT bio.done THEN RETURN err.not_ready END;
  bio.open(fo,"/dev/kbo0","w");
  IF NOT bio.done THEN bio.close(fi); RETURN err.not_ready END;
  adr:=csr MOD 16 + CONCH*256;
  os.ini_signal(iready,os.break+os.sendup,0);
  os.ini_signal(osig,os.sendup,0);           (* counting: a send before the wait is kept *)
  IF os.make_process(sp,sender,1024)#err.ok THEN
    bio.close(fi); bio.close(fo); RETURN err.not_ready
  END;
  os.start(sp);
  up:=TRUE;
  std.print('SIOkbus: up -- peer node %d, channel %d\n', csr MOD 16, CONCH);
  RETURN err.ok
END init;

PROCEDURE stop;
BEGIN
  IF up THEN up:=FALSE; bio.close(fi); bio.close(fo) END
END stop;

PROCEDURE raw_out(on: BOOLEAN);
BEGIN
  IF on THEN NL:=NULL ELSE NL:=36c END
END raw_out;

PROCEDURE x_inp(on: BOOLEAN);
END x_inp;

PROCEDURE monitor(m: PROC);
BEGIN
  std.print('SIOkbus: monitor running\n');
  LOOP m END
END monitor;

VAR ch: CHAR;

BEGIN
  NULL:=377c; NL:=36c;
  kbeg:=0; kend:=0; ibeg:=0; iend:=0; obeg:=0; oend:=0; up:=FALSE;
  nsent:=0; nfail:=0; rfail:=0; mopen:=FALSE; saved:=0;
  FOR ch:=MIN(CHAR) TO MAX(CHAR) DO coder[ch]:=ch END
END SIOkbus.
