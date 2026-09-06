MODULE NETslip; (* SLIP link driver for the Excelsior IP stack *)

(* Registers as "sl0" through netdrv.definedriver, so confignet/ip can bind to
   it exactly as they bind to NETwsARC's "arc0". SLIP is RFC 1055: frames are
   END-terminated and only two bytes are escaped, and because the link is
   point-to-point there is no address and no ARP -- every frame is IP, so `prot`
   is always drv.IP.

   The structure is NETwsARC's, because that is the pattern this OS is known to
   work with:
     - an INTERRUPT COROUTINE (os.new_process + the trap vector) that does
       nothing but un-escape bytes into a ring of frame buffers; it must be
       cheap, since at 115200 a byte lands every 87 us,
     - a REALTIME process woken from the interrupt with nos.switch, which turns
       a completed frame into a drv.BUFFER via the stack's alloc callback,
     - a normal process woken by a signal, which calls input. alloc and input
       cannot run at interrupt level.

   WHERE IT RUNS. The csr/trap pair is the only thing that differs between the
   two machines, which is why they are arguments (as in SIOqqBUS.init):
     OneChipBook  csr=740b    (I/O word 0F0h, the second dl11_console)  trap=110b
     reference VM csr=177610b (sio3 / the KRONOS_SLIP_PTY line)         trap=110b
   Both raise Ipt 12h -- on the board that is cpu_ireq(2) -> int2 in Kronos.mkas.
   The vector WORD is trap DIV 4 * 2 = Ipt*2, the same arithmetic SIOqqBUS uses.

   Start it with:  NETslip [csr=740b] [trap=110b]                              *)

IMPORT  SYSTEM;
IMPORT  cod: defCodes;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;

TYPE ADDRESS = SYSTEM.ADDRESS;
     WORD    = SYSTEM.WORD;

CONST
  ENDCH   = 0C0h;      (* RFC 1055 *)
  ESCCH   = 0DBh;
  ESC_END = 0DCh;
  ESC_ESC = 0DDh;

  MTU     = 600;       (* one datagram per frame; SLIP's classic 1006 is more
                          than this stack asks for and costs 4 buffers of it *)
  NBUF    = 4;         (* frames in flight between the interrupt and input *)

  RXRDY   = {7};       (* RCSR bit 7: a byte is waiting  *)
  RXIEN   = {6};       (* RCSR bit 6: receive interrupt enable *)
  TXRDY   = {7};       (* XCSR bit 7: transmitter ready *)

TYPE PROTOCOL = POINTER TO protocol;
     protocol = RECORD
                  alloc  : drv.allocproc;
                  input  : drv.inputproc;
                  move   : drv.moveproc;
                  next   : drv.nextproc;
                  ready  : drv.readyproc;
                  channel: WORD
                END;

VAR
  prots : ARRAY [0..255] OF PROTOCOL;
  refdrv: drv.REFDOIO;

  RCSR, RBUF, XCSR, XBUF: INTEGER;      (* I/O register numbers *)
  TRAP  : INTEGER;                      (* interrupt vector number *)

  (* ---- receive ring: written by the interrupt, read by `rxwork` ---- *)
  ring  : ARRAY [0..NBUF-1] OF ARRAY [0..MTU-1] OF CHAR;
  rlen  : ARRAY [0..NBUF-1] OF INTEGER; (* -1 = free *)
  rin   : INTEGER;                      (* frame being filled *)
  rout  : INTEGER;                      (* next frame to hand up *)
  rpos  : INTEGER;                      (* bytes in the current frame *)
  resc  : BOOLEAN;                      (* an ESC was seen *)
  lost  : INTEGER;                      (* frames dropped: ring full *)
  toobig: INTEGER;                      (* frames dropped: over MTU *)

  driver, ipted: ADDRESS;               (* the interrupt coroutine *)
  wsp0  : ARRAY [0..127] OF INTEGER;

  im    : nos.process;                  (* realtime: frame -> drv.BUFFER *)
  park  : os.signal_rec;                (* never sent: keeps the task alive *)
  idsg  : os.signal_rec;                (* wakes `indone` *)
  ind   : os.process;
  alist : drv.BUFFER;                   (* buffers waiting for input() *)

  txbuf : ARRAY [0..MTU-1] OF CHAR;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;
PROCEDURE di(): BITSET;  CODE cod.getm cod.copt 3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;

----------------------------- RECEIVE -----------------------------
                             ---------

PROCEDURE transfer(VAR f,t: ADDRESS); CODE cod.tra END transfer;

(* The interrupt coroutine. Reading RBUF is what clears the request, so it
   happens first and unconditionally. Everything here is O(1): un-escape one
   byte, and on END close the frame and wake the realtime process. *)
PROCEDURE interrupt;
  VAR b: INTEGER;
BEGIN
  LOOP
    b:=inp(RBUF) MOD 256;
    IF b=ENDCH THEN
      IF rpos>0 THEN
        IF rlen[rin]<0 THEN
          rlen[rin]:=rpos;
          rin:=(rin+1) MOD NBUF;
          rpos:=0; resc:=FALSE;
          nos.switch(im,ipted)
        ELSE
          INC(lost); rpos:=0; resc:=FALSE     (* ring full: drop the frame *)
        END
      END
    ELSIF resc THEN
      IF    b=ESC_END THEN b:=ENDCH
      ELSIF b=ESC_ESC THEN b:=ESCCH
      END;
      IF rpos<MTU THEN ring[rin][rpos]:=CHAR(b); INC(rpos)
      ELSE INC(toobig) END;
      resc:=FALSE
    ELSIF b=ESCCH THEN
      resc:=TRUE
    ELSE
      IF rpos<MTU THEN ring[rin][rpos]:=CHAR(b); INC(rpos)
      ELSE INC(toobig) END
    END;
    transfer(driver,ipted)
  END
END interrupt;

(* Woken from the interrupt. Turns each completed frame into a drv.BUFFER with
   the stack's own allocator and queues it; input() is called by `indone`,
   which is an ordinary process. *)
PROCEDURE startproc;
BEGIN
  nos.switch(im,nos.self())
END startproc;

PROCEDURE rxwork;
  VAR n: drv.BUFFER;
      p: PROTOCOL;
      m: BITSET;
BEGIN
  LOOP
    m:=di();
      WHILE rlen[rout]<0 DO nos.wait END;
    ei(m);
    p:=prots[drv.IP];                   (* SLIP carries nothing else *)
    n:=NIL;
    IF p#NIL THEN
      p^.alloc(p^.channel,n,startproc,SYSTEM.ADR(ring[rout]),0,rlen[rout])
    END;
    m:=di();
      rlen[rout]:=-1;                   (* alloc has taken a copy *)
      rout:=(rout+1) MOD NBUF;
      IF n#NIL THEN
        n^.pro:=drv.IP;
        n^.f  :=NIL;
        IF alist=NIL THEN
          alist:=n; alist^.b:=n;
          IF idsg.queue#os.null THEN os.send(idsg) END
        ELSE
          alist^.b^.f:=n; alist^.b:=n
        END
      END;
    ei(m)
  END
END rxwork;

PROCEDURE indone;
  VAR m: BITSET;
      n: drv.BUFFER;
      p: PROTOCOL;
BEGIN
  LOOP
    m:=di();
      WHILE alist=NIL DO os.wait(idsg) END;
      n:=alist; alist:=alist^.f;
      IF alist#NIL THEN alist^.b:=n^.b END;
    ei(m);
    p:=prots[n^.pro];
    IF p=NIL THEN RETURN END;
    p^.input(p^.channel,n)
  END
END indone;

----------------------------- TRANSMIT ----------------------------
                             ----------

PROCEDURE putb(b: INTEGER);
  VAR guard: INTEGER;
BEGIN
  guard:=0;
  WHILE (BITSET(inp(XCSR))*TXRDY={}) & (guard<400000) DO INC(guard) END;
  out(XBUF,b MOD 256)
END putb;

PROCEDURE putesc(b: INTEGER);
BEGIN
  IF    b=ENDCH THEN putb(ESCCH); putb(ESC_END)
  ELSIF b=ESCCH THEN putb(ESCCH); putb(ESC_ESC)
  ELSE               putb(b)
  END
END putesc;

(* Sent inline, in the caller's context, polling XCSR. A 600-byte frame at
   115200 is ~50 ms of spinning, which is why the RECEIVE side is the one that
   gets the interrupt: nothing forces us to accept bytes late, but the wire
   will not wait for us. *)
PROCEDURE transmit(n: drv.NODE): INTEGER;
  VAR p   : PROTOCOL;
      l,i : INTEGER;
      last: BOOLEAN;
BEGIN
  p:=prots[n^.prot];
  IF p=NIL THEN RETURN err.no_entry END;
  REPEAT
    l:=MTU;
    p^.next(p^.channel,n,last,l);
    IF (l<=0) OR (l>MTU) THEN RETURN err.bad_parm END;
    p^.move(p^.channel,SYSTEM.ADR(txbuf),0);
    putb(ENDCH);                        (* a leading END flushes line noise *)
    FOR i:=0 TO l-1 DO putesc(ORD(txbuf[i])) END;
    putb(ENDCH)
  UNTIL last;
  RETURN err.ok
END transmit;

------------------------------ DRIVER -----------------------------
                              --------

PROCEDURE install(VAR r: drv.request);
  VAR p: PROTOCOL;
BEGIN
  IF prots[r.prot]#NIL THEN r.res:=err.duplicate; RETURN END;
  nos.allocate(p,SIZE(p^));
  IF p=NIL THEN r.res:=err.no_memory; RETURN END;
  p^.alloc  :=r.alloc;
  p^.input  :=r.input;
  p^.move   :=r.move;
  p^.next   :=r.next;
  p^.ready  :=r.ready;
  p^.channel:=r.channel;
  prots[r.prot]:=p
END install;

PROCEDURE doio(VAR r: drv.request): INTEGER;
  VAR n: drv.NODE;
      p: PROTOCOL;
BEGIN
  IF (r.prot>255) OR (r.prot<0) THEN r.res:=err.bad_parm; RETURN r.res END;
  r.res:=err.ok;
  IF r.op=drv._transmit THEN
    n:=r.node;
    n^.stat:=0;
    r.res:=transmit(n);
    p:=prots[n^.prot];
    IF p#NIL THEN p^.ready(p^.channel,n,r.res) END;
    RETURN r.res
  END;
  CASE r.op OF
  |drv._install: install(r)
  ELSE           r.res:=err.inv_op
  END;
  RETURN r.res
END doio;

------------------------------- INIT ------------------------------
                               ------

VAR i: INTEGER;
    a: ADDRESS;                         (* the trap vector, as in NETwsARC *)
    m: BITSET;

BEGIN
  IF NOT arg.number("csr" ,i)    THEN i:=740b    END;  (* board default *)
  RCSR:=i DIV 2; RBUF:=RCSR+1; XCSR:=RCSR+2; XBUF:=RCSR+3;
  IF NOT arg.number("trap",TRAP) THEN TRAP:=110b END;

  FOR i:=0 TO 255 DO prots[i]:=NIL END;
  FOR i:=0 TO NBUF-1 DO rlen[i]:=-1 END;
  rin:=0; rout:=0; rpos:=0; resc:=FALSE; lost:=0; toobig:=0;
  alist:=NIL; refdrv:=NIL;

  IF NOT nos.new(im,rxwork,256,31) THEN
    std.print('NETslip: cannot create the receive process\n'); HALT(1)
  END;
  os.ini_signal(idsg,{},0);
  IF os.make_process(ind,indone,512)#err.ok THEN
    std.print('NETslip: cannot create the input process\n'); HALT(1)
  END;

  m:=di();
    os.new_process(interrupt,SYSTEM.ADR(wsp0),SIZE(wsp0),driver);
    a:=TRAP DIV 4 * 2;                  (* vector WORD = Ipt*2 *)
    a^:=driver; a:=a+1; a^:=SYSTEM.ADR(ipted);
    out(RCSR,INTEGER(RXIEN));           (* arm the receiver *)
  ei(m);
  os.start(ind);

  i:=drv.definedriver("sl0",refdrv,doio);
  IF i#err.ok THEN
    std.print('NETslip: definedriver: %d\n',i); HALT(i)
  END;

  std.print('NETslip: sl0 up on csr=%$4h trap=%$4h\n',RCSR*2,TRAP);
  env.become_ipr;
  (* PARK FOREVER. `os.suspend(os.active(),-1)` -- what NETwsARC does -- returns
     immediately for a task started from the shell, and the task then EXITS:
     netdrv drops the registration with it, and a client gets
     `open sl0: 143` (no such entry) while the driver looks like it started
     fine. Waiting on a signal nobody sends is unambiguous. The driver itself
     lives in its interrupt coroutine and helper processes, not here. *)
  os.ini_signal(park,{},0);
  LOOP os.wait(park) END
END NETslip.
