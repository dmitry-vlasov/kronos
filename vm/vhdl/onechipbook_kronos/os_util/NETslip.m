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

   Start it with:  NETslip [csr=740b] [trap=110b]

   COUNTERS (2026-09-14). The link on the board dies after heavy console
   traffic, and the first question is WHERE the frames go. So the driver
   counts: frames and bytes in, frames out, frames that failed the IP header
   checksum (a byte lost or garbled on the wire -- the OS keeps interrupts off
   for whole disk transfers), frames too short to be IP (the module's boot
   chatter), frames dropped because the ring was full or over the MTU. A
   client reads them with the private request op `_stats` (see slstat.m):
   netdrv hands out our `doio`, which then runs in the client's task, exactly
   as it does for the kernel's ip -- no shared memory tricks needed.         *)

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

  MTU     = 576;       (* = the size of ip's receive buffers ((512+64) bytes,
                          ip.m init). alloc copies a frame into one of them
                          WITHOUT a length check, so a longer frame would
                          overrun the stack's arena -- 600 (the old value) was
                          a latent memory corruption. 576 is also RFC 791's
                          minimum reassembly size, hence TCP's default MSS of
                          536. Raise it together with ip's buffer size.      *)
  NBUF    = 4;         (* frames in flight between the interrupt and input *)

  RXRDY   = {7};       (* RCSR bit 7: a byte is waiting  *)
  RXIEN   = {6};       (* RCSR bit 6: receive interrupt enable *)
  TXRDY   = {7};       (* XCSR bit 7: transmitter ready *)

  _stats  = 2;         (* our private doio op: copy the counters (r.node ->
                          a `stats` record in the caller); r.res=1 on entry
                          = clear them afterwards. drv._transmit=0, _install=1 *)

TYPE PROTOCOL = POINTER TO protocol;
     protocol = RECORD
                  alloc  : drv.allocproc;
                  input  : drv.inputproc;
                  move   : drv.moveproc;
                  next   : drv.nextproc;
                  ready  : drv.readyproc;
                  channel: WORD
                END;

     (* MUST match slstat.m field for field *)
     STATS = POINTER TO stats;
     stats = RECORD
               rxfr  : INTEGER;   (* frames completed by the interrupt      *)
               rxby  : INTEGER;   (* raw bytes received                     *)
               txfr  : INTEGER;   (* frames transmitted                     *)
               badsum: INTEGER;   (* frames with a bad IP header checksum   *)
               short : INTEGER;   (* frames shorter than an IP header       *)
               lost  : INTEGER;   (* frames dropped: ring full              *)
               toobig: INTEGER;   (* frames dropped: longer than MTU        *)
               maxlen: INTEGER;   (* longest frame accepted                 *)
               mtu   : INTEGER;
               nbuf  : INTEGER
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
  over  : BOOLEAN;                      (* the current frame ran past MTU *)
  st    : stats;                        (* the counters *)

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
   happens first and unconditionally. Everything here is O(1) per byte:
   un-escape it, and on END close the frame and wake the realtime process.
   The inner REPEAT drains every byte the UART holds before returning: the
   2026-09-14 bitstream puts a FIFO behind RBUF, and one interrupt per byte
   would waste the coroutine switch. On the single-register UART the loop
   simply runs once. *)
PROCEDURE interrupt;
  VAR b: INTEGER;
BEGIN
  LOOP
    REPEAT
      b:=inp(RBUF) MOD 256;
      INC(st.rxby);
      IF b=ENDCH THEN
        IF rpos>0 THEN
          INC(st.rxfr);
          IF over THEN
            INC(st.toobig)                    (* truncated frame: drop it whole *)
          ELSIF rlen[rin]<0 THEN
            IF rpos>st.maxlen THEN st.maxlen:=rpos END;
            rlen[rin]:=rpos;
            rin:=(rin+1) MOD NBUF;
            rpos:=0; resc:=FALSE;
            nos.switch(im,ipted)
          ELSE
            INC(st.lost)                      (* ring full: drop the frame *)
          END;
          rpos:=0; resc:=FALSE; over:=FALSE
        END
      ELSIF resc THEN
        IF    b=ESC_END THEN b:=ENDCH
        ELSIF b=ESC_ESC THEN b:=ESCCH
        END;
        IF rpos<MTU THEN ring[rin][rpos]:=CHAR(b); INC(rpos)
        ELSE over:=TRUE END;
        resc:=FALSE
      ELSIF b=ESCCH THEN
        resc:=TRUE
      ELSE
        IF rpos<MTU THEN ring[rin][rpos]:=CHAR(b); INC(rpos)
        ELSE over:=TRUE END
      END
    UNTIL BITSET(inp(RCSR))*RXRDY={};
    transfer(driver,ipted)
  END
END interrupt;

(* Is this a well-formed IPv4 header? Version 4, IHL >= 5 and within the
   frame, and the one's-complement sum over the header = FFFFh. ip.input
   checks the sum too and silently drops; doing it here FIRST is what lets
   the loss be counted. *)
PROCEDURE ipok(VAR f: ARRAY OF CHAR; l: INTEGER): BOOLEAN;
  VAR s,i,h: INTEGER;
BEGIN
  IF ORD(f[0]) DIV 16 # 4 THEN RETURN FALSE END;
  h:=(ORD(f[0]) MOD 16)*4;
  IF (h<20) OR (h>l) THEN RETURN FALSE END;
  s:=0; i:=0;
  WHILE i<h DO s:=s+ORD(f[i])*256+ORD(f[i+1]); INC(i,2) END;
  WHILE s>0FFFFh DO s:=(s MOD 10000h)+(s DIV 10000h) END;
  RETURN s=0FFFFh
END ipok;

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
      l: INTEGER;
      ok: BOOLEAN;
BEGIN
  LOOP
    m:=di();
      WHILE rlen[rout]<0 DO nos.wait END;
    ei(m);
    l:=rlen[rout];
    IF l<20 THEN INC(st.short); ok:=FALSE
    ELSIF NOT ipok(ring[rout],l) THEN INC(st.badsum); ok:=FALSE
    ELSE ok:=TRUE
    END;
    p:=prots[drv.IP];                   (* SLIP carries nothing else *)
    n:=NIL;
    IF ok & (p#NIL) THEN
      p^.alloc(p^.channel,n,startproc,SYSTEM.ADR(ring[rout]),0,l)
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

(* Sent inline, in the caller's context, polling XCSR. A 576-byte frame at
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
    putb(ENDCH);
    INC(st.txfr)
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

PROCEDURE clearstats;
  VAR m: BITSET;
BEGIN
  m:=di();
    st.rxfr:=0; st.rxby:=0; st.txfr:=0; st.badsum:=0; st.short:=0;
    st.lost:=0; st.toobig:=0; st.maxlen:=0;
    st.mtu:=MTU; st.nbuf:=NBUF;
  ei(m)
END clearstats;

PROCEDURE doio(VAR r: drv.request): INTEGER;
  VAR n: drv.NODE;
      p: PROTOCOL;
      s: STATS;
BEGIN
  IF (r.prot>255) OR (r.prot<0) THEN r.res:=err.bad_parm; RETURN r.res END;
  IF r.op=_stats THEN                   (* slstat: copy, optionally clear *)
    s:=STATS(r.node);
    IF s=NIL THEN r.res:=err.bad_parm; RETURN r.res END;
    s^:=st;
    IF r.res=1 THEN clearstats END;
    r.res:=err.ok;
    RETURN r.res
  END;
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
  rin:=0; rout:=0; rpos:=0; resc:=FALSE; over:=FALSE;
  clearstats;
  alist:=NIL; refdrv:=NIL;

  IF NOT nos.new(im,rxwork,256,31) THEN
    std.print('NETslip: cannot create the receive process\n'); HALT(1)
  END;
  os.ini_signal(idsg,{},0);
  IF os.make_process(ind,indone,512)#err.ok THEN
    std.print('NETslip: cannot create the input process\n'); HALT(1)
  END;

  (* REGISTER FIRST, then take the interrupt. Until 2026-09-14 the vector and
     the receiver were armed BEFORE definedriver, so a second `NETslip` (or a
     second `net`) in the same boot hijacked the vector, then halted on
     err.duplicate -- and its orphaned coroutine kept servicing the interrupt,
     eating every byte the registered instance should have seen. That looked
     exactly like "WiFi is down" (tx counted, rx frozen, FIFO drained by
     nobody). Only a power cycle cleared it. *)
  i:=drv.definedriver("sl0",refdrv,doio);
  IF i=err.duplicate THEN
    std.print('NETslip: sl0 is already up (one NETslip per boot)\n'); HALT(i)
  ELSIF i#err.ok THEN
    std.print('NETslip: definedriver: %d\n',i); HALT(i)
  END;

  m:=di();
    os.new_process(interrupt,SYSTEM.ADR(wsp0),SIZE(wsp0),driver);
    a:=TRAP DIV 4 * 2;                  (* vector WORD = Ipt*2 *)
    a^:=driver; a:=a+1; a^:=SYSTEM.ADR(ipted);
    out(RCSR,INTEGER(RXIEN));           (* arm the receiver *)
  ei(m);
  os.start(ind);

  std.print('NETslip: sl0 up on csr=%$4h trap=%$4h mtu=%d\n',RCSR*2,TRAP,MTU);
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
