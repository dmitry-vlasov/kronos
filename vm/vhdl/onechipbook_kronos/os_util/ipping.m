MODULE ipping; (* ICMP echo through the IP layer  --  2026-09-12 *)

(* slsend proves the LINK: it drives netdrv itself.  This one proves the IP
   MODULE: the echo request goes down ip.transmit (routing, header, checksum,
   the driver chosen by slnet), the reply comes up ip.install's handler.

     ipping                       -- 3 echoes to 192.168.240.1
     ipping n=5 a=8 b=8 c=8 d=8   -- through the ESP's NAT to the internet   *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST ICMP  = 1;
      PLEN  = 16;              (* 8 header + 8 data *)
      ID    = 4B52h;           (* "KR" *)

TYPE BYTES = POINTER TO ARRAY [0..0FFFFh] OF CHAR;

VAR pkt  : ARRAY [0..PLEN-1] OF CHAR;
    req  : ip.request;
    sg   : os.signal_rec;      (* a reply arrived  *)
    dsg  : os.signal_rec;      (* the request left *)
    got  : BOOLEAN;
    rsrc : INTEGER;
    rlen : INTEGER;
    rtype: INTEGER;
    rseq : INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE byte(x,i: INTEGER): INTEGER;   (* byte i (3 = most significant) of an address *)
BEGIN
  RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} )
END byte;

PROCEDURE csum(VAR a: ARRAY OF CHAR; from,to: INTEGER): INTEGER;
  VAR s,i: INTEGER;
BEGIN
  s:=0; i:=from;
  WHILE i<to DO s:=s+ORD(a[i])*256+ORD(a[i+1]); INC(i,2) END;
  IF i=to THEN s:=s+ORD(a[i])*256 END;
  WHILE s>0FFFFh DO s:=(s MOD 10000h)+(s DIV 10000h) END;
  RETURN INTEGER(BITSET(s)/{0..15})
END csum;

PROCEDURE build(seq: INTEGER);
  VAR i,c: INTEGER;
BEGIN
  pkt[0]:=10c; pkt[1]:=0c;                  (* type 8 = echo request, code 0 *)
  pkt[2]:=0c;  pkt[3]:=0c;
  pkt[4]:=CHAR(ID DIV 256);  pkt[5]:=CHAR(ID MOD 256);
  pkt[6]:=CHAR(seq DIV 256); pkt[7]:=CHAR(seq MOD 256);
  FOR i:=0 TO 7 DO pkt[8+i]:=CHAR(ORD("K")+i) END;
  c:=csum(pkt,0,PLEN-1);
  pkt[2]:=CHAR(c DIV 256); pkt[3]:=CHAR(c MOD 256)
END build;

PROCEDURE sent(o: SYSTEM.WORD);   (* not `done`: inside WITH that name is the request's field *)
BEGIN os.send(dsg) END sent;

PROCEDURE input(d: ip.DATA);
  VAR b: drv.BUFFER; p: BYTES;
BEGIN
  b:=d^.cque;
  IF b=NIL THEN RETURN END;
  p:=BYTES(b^.buf);
  rtype:=ORD(p^[b^.pos]);
  IF b^.len>=8 THEN rseq:=ORD(p^[b^.pos+6])*256+ORD(p^[b^.pos+7]) ELSE rseq:=-1 END;
  rsrc:=d^.src; rlen:=d^.tlen;
  IF rtype=0 THEN got:=TRUE; os.send(sg) END
END input;

VAR a,b,c,d,n,seq,r,ok,target: INTEGER;

BEGIN
  IF NOT arg.number("a",a) THEN a:=192 END;
  IF NOT arg.number("b",b) THEN b:=168 END;
  IF NOT arg.number("c",c) THEN c:=240 END;
  IF NOT arg.number("d",d) THEN d:=1   END;
  IF NOT arg.number("n",n) THEN n:=3   END;
  target:=adr(a,b,c,d);           (* not inside the WITH: ip.request has fields f and b *)
  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  r:=ip.install(ICMP,input);
  IF r#err.ok THEN tty.print('ipping: ip.install: %d\n',r); HALT(r) END;
  tty.print('ipping: %d.%d.%d.%d through the IP layer\n',a,b,c,d);
  ok:=0;
  FOR seq:=1 TO n DO
    build(seq);
    WITH req DO
      prot:=ICMP; dst:=target;
      buf.buf:=SYSTEM.ADR(pkt); buf.pos:=0; buf.len:=PLEN; buf.next:=NIL;
      len:=PLEN; dntf:=FALSE; ttl:=64; tout:=3000;
      done:=sent; obj:=NIL
    END;
    got:=FALSE;
    r:=ip.transmit(req);
    IF r#err.ok THEN
      tty.print('  seq %d: ip.transmit: %d\n',seq,r)
    ELSE
      r:=os.wait_del(50,dsg);                     (* the driver has taken it *)
      r:=os.wait_del(150,sg);                     (* ~3 s for the reply     *)
      IF got THEN
        tty.print('  seq %d: reply from %d.%d.%d.%d, %d bytes, seq %d\n',seq,
                  byte(rsrc,3),byte(rsrc,2),byte(rsrc,1),byte(rsrc,0),rlen,rseq);
        INC(ok)
      ELSE
        tty.print('  seq %d: no reply\n',seq)
      END
    END
  END;
  r:=ip.remove(ICMP);
  tty.print('ipping: %d/%d replies\n',ok,n)
END ipping.
