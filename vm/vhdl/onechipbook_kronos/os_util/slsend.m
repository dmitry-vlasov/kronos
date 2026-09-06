MODULE slsend; (* send an ICMP echo THROUGH NETslip and report the reply *)

(* Proves the driver, not the wire: slping drives the UART registers directly,
   this one goes through netdrv -- drv.open("sl0"), install five callbacks, hand
   a node to _transmit, and get the answer back through alloc/input. So it
   exercises exactly the path the IP stack will use.

   NB the transmit completion: NETslip sends inline and calls ready() before
   DOIO^ returns, so there is nothing to wait for afterwards -- unlike NETwsARC,
   which queues and completes later. Waiting on a signal that was already sent
   would hang. *)

IMPORT  SYSTEM;
IMPORT  drv: netdrv;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  err: defErrors;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST
  PROT = 0F0h;                 (* drv.IP -- SLIP has no protocol byte *)
  TOUT = 100;
  SRC0=192; SRC1=168; SRC2=240; SRC3=2;
  DST0=192; DST1=168; DST2=240; DST3=1;

VAR
  DOIO : drv.REFDOIO;
  odsg : os.signal_rec;
  idsg : os.signal_rec;
  free : drv.BUFFER;
  todo : drv.BUFFER;
  tbuf : drv.BUFFER;
  pkt  : ARRAY [0..63] OF CHAR;
  plen : INTEGER;

PROCEDURE ready(c: SYSTEM.WORD; n: drv.NODE; res: INTEGER);
BEGIN
  IF n=NIL THEN RETURN END;
  os.send(odsg)
END ready;

PROCEDURE next(c: SYSTEM.WORD; n: drv.NODE; VAR last: BOOLEAN; VAR len: INTEGER);
BEGIN
  len:=tbuf^.len; last:=TRUE
END next;

PROCEDURE omove(c: SYSTEM.WORD; a: SYSTEM.ADDRESS; do: INTEGER);
BEGIN
  nos.move(a,do,tbuf^.buf,tbuf^.pos,tbuf^.len)
END omove;

PROCEDURE alloc(cc: INTEGER; VAR buf: drv.BUFFER; is: drv.startproc;
                adr: SYSTEM.ADDRESS; p,l: INTEGER);
  VAR b: drv.BUFFER;
BEGIN
  buf:=NIL;
  IF free=NIL THEN RETURN END;
  b:=free; nos.untie(free);
  b^.pos:=0; b^.len:=l; b^.ofs:=0;
  nos.move(b^.buf,0,adr,p,l);
  buf:=b
END alloc;

PROCEDURE input(c: INTEGER; VAR b: drv.BUFFER);
BEGIN
  nos.tie(todo,b); os.send(idsg)
END input;

PROCEDURE definedriver(VAL nm: ARRAY OF CHAR): INTEGER;
  VAR d: drv.request; r: INTEGER;
BEGIN
  DOIO:=NIL;
  r:=drv.open(nm,DOIO); IF r#err.ok THEN RETURN r END;
  d.op:=drv._install; d.prot:=PROT;
  d.alloc:=alloc; d.input:=input; d.move:=omove;
  d.next :=next;  d.ready:=ready; d.channel:=NIL;
  d.res:=DOIO^(d);
  RETURN d.res
END definedriver;

PROCEDURE csum(from,to: INTEGER): INTEGER;
  VAR i,s: INTEGER;
BEGIN
  s:=0; i:=from;
  WHILE i<to DO
    s:=s + ORD(pkt[i])*256 + ORD(pkt[i+1]); INC(i,2)
  END;
  IF i=to THEN s:=s + ORD(pkt[i])*256 END;
  WHILE s>0FFFFh DO s:=(s MOD 10000h) + s DIV 10000h END;
  RETURN INTEGER(BITSET(-s-1)*{0..15})
END csum;

PROCEDURE build(seq: INTEGER);
  VAR i,c: INTEGER;
BEGIN
  pkt[0]:=CHAR(45h); pkt[1]:=CHAR(0);
  pkt[2]:=CHAR(0);   pkt[3]:=CHAR(0);
  pkt[4]:=CHAR(0ABh);pkt[5]:=CHAR(0CDh);
  pkt[6]:=CHAR(0);   pkt[7]:=CHAR(0);
  pkt[8]:=CHAR(64);  pkt[9]:=CHAR(1);
  pkt[10]:=CHAR(0);  pkt[11]:=CHAR(0);
  pkt[12]:=CHAR(SRC0); pkt[13]:=CHAR(SRC1); pkt[14]:=CHAR(SRC2); pkt[15]:=CHAR(SRC3);
  pkt[16]:=CHAR(DST0); pkt[17]:=CHAR(DST1); pkt[18]:=CHAR(DST2); pkt[19]:=CHAR(DST3);
  pkt[20]:=CHAR(8);  pkt[21]:=CHAR(0);
  pkt[22]:=CHAR(0);  pkt[23]:=CHAR(0);
  pkt[24]:=CHAR(12h);pkt[25]:=CHAR(34h);
  pkt[26]:=CHAR(seq DIV 256); pkt[27]:=CHAR(seq MOD 256);
  FOR i:=0 TO 7 DO pkt[28+i]:=CHAR(ORD("K")+i) END;
  plen:=36;
  pkt[2]:=CHAR(plen DIV 256); pkt[3]:=CHAR(plen MOD 256);
  c:=csum(0,19);      pkt[10]:=CHAR(c DIV 256); pkt[11]:=CHAR(c MOD 256);
  c:=csum(20,plen-1); pkt[22]:=CHAR(c DIV 256); pkt[23]:=CHAR(c MOD 256)
END build;

PROCEDURE transmit(bu: drv.BUFFER): INTEGER;
  VAR dr: drv.request; nd: drv.node; res: INTEGER;
BEGIN
  tbuf:=bu;
  WITH nd DO
    dest:=0; try:=64; stat:=0; prot:=PROT; tout:=TOUT; obj:=NIL
  END;
  dr.prot:=PROT; dr.op:=drv._transmit; dr.node:=SYSTEM.ADR(nd);
  res:=DOIO^(dr);
  RETURN res
END transmit;

(* Buffers are STATIC. NEW/DISPOSE are "inaccessable RTS procedures" here
   unless the module drags in what ipecho drags in, and a fixed pool is all a
   ping needs anyway. *)
CONST NB = 8;
VAR bufs: ARRAY [0..NB-1] OF drv.buffer;
    bufd: ARRAY [0..NB-1] OF ARRAY [0..127] OF CHAR;

VAR r,i,n,seq,got: INTEGER;
    tb: drv.BUFFER;
    rb: drv.BUFFER;
    p : POINTER TO ARRAY [0..63] OF CHAR;
BEGIN
  free:=NIL; todo:=NIL; tbuf:=NIL;
  FOR i:=0 TO NB-1 DO
    tb:=drv.BUFFER(SYSTEM.ADR(bufs[i]));
    tb^.buf:=SYSTEM.ADR(bufd[i]);
    tb^.pos:=0; tb^.len:=0; tb^.ofs:=0;
    nos.tie(free,tb)
  END;
  os.ini_signal(odsg,{},0);
  os.ini_signal(idsg,{},0);

  r:=definedriver("sl0");
  IF r#err.ok THEN tty.print('slsend: open sl0: %d\n',r); HALT(r) END;

  IF NOT arg.number("n",n) THEN n:=3 END;
  tty.print('slsend: %d.%d.%d.%d -> %d.%d.%d.%d through sl0\n',
            SRC0,SRC1,SRC2,SRC3,DST0,DST1,DST2,DST3);
  got:=0;
  FOR seq:=1 TO n DO
    build(seq);
    IF free=NIL THEN tty.print('  no free buffers\n')
    ELSE
      tb:=free; nos.untie(free);
      nos.move(tb^.buf,0,SYSTEM.ADR(pkt),0,plen);
      tb^.pos:=0; tb^.len:=plen;
      r:=transmit(tb);
      nos.tie(free,tb);
      IF r#err.ok THEN
        tty.print('  seq %d: transmit: %d\n',seq,r)
      ELSE
        r:=os.wait_del(150,idsg);          (* ~3 s at the 20 ms tick *)
        IF todo=NIL THEN
          tty.print('  seq %d: no reply\n',seq)
        ELSE
          rb:=todo; nos.untie(todo);
          p:=rb^.buf;
          tty.print('  seq %d: %d bytes, icmp_type=%02X, from %d.%d.%d.%d\n',
                    seq,rb^.len,ORD(p^[20]),
                    ORD(p^[12]),ORD(p^[13]),ORD(p^[14]),ORD(p^[15]));
          INC(got);
          nos.tie(free,rb)
        END
      END
    END
  END;
  tty.print('slsend: %d/%d replies through the driver\n',got,n)
END slsend.
