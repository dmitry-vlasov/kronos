MODULE pingd; (* answer ICMP echo requests  --  2026-10-25 *)

(* The kernel's ip has no ICMP of its own, so a Kronos does not answer pings.
   `pingd &` installs the ICMP protocol and turns every echo request (type 8)
   into an echo reply (type 0) to its source. One ICMP owner per machine: stop
   pingd before running ipping on the same machine.  pingd -q: no log line.  *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST ICMP = 1;
      MAXL = 512;

TYPE BYTES = POINTER TO ARRAY [0..0FFFFh] OF CHAR;

VAR rbuf : ARRAY [0..MAXL-1] OF CHAR;
    rlen, rsrc, nans: INTEGER;
    full : BOOLEAN;                     (* rbuf holds a request not yet answered *)
    req  : ip.request;
    sg   : os.signal_rec;               (* a request arrived *)
    dsg  : os.signal_rec;               (* the reply left *)
    quiet: BOOLEAN;

PROCEDURE byte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END byte;

PROCEDURE csum(VAR a: ARRAY OF CHAR; from,to: INTEGER): INTEGER;
  VAR s,i: INTEGER;
BEGIN
  s:=0; i:=from;
  WHILE i<to DO s:=s+ORD(a[i])*256+ORD(a[i+1]); INC(i,2) END;
  IF i=to THEN s:=s+ORD(a[i])*256 END;
  WHILE s>0FFFFh DO s:=(s MOD 10000h)+(s DIV 10000h) END;
  RETURN INTEGER(BITSET(s)/{0..15})
END csum;

PROCEDURE sent(o: SYSTEM.WORD);
BEGIN os.send(dsg) END sent;

(* ip's input process: copy an echo request and wake the main loop; replying
   from in here would re-enter ip *)
PROCEDURE input(d: ip.DATA);
  VAR b: drv.BUFFER; p: BYTES; i: INTEGER;
BEGIN
  b := d^.cque;
  IF (b = NIL) OR full THEN RETURN END;
  p := BYTES(b^.buf);
  IF (b^.len < 8) OR (b^.len > MAXL) OR (ORD(p^[b^.pos]) # 8) THEN RETURN END;
  FOR i := 0 TO b^.len - 1 DO rbuf[i] := p^[b^.pos + i] END;
  rlen := b^.len; rsrc := d^.src; full := TRUE;
  os.send(sg)
END input;

VAR r,c: INTEGER;

BEGIN
  quiet := arg.flag('-','q');
  full := FALSE; nans := 0;
  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  r := ip.install(ICMP,input);
  IF r # err.ok THEN tty.print('pingd: ip.install: %d (is ICMP taken?)\n',r); HALT(r) END;
  tty.print('pingd: answering ICMP echo\n');
  env.become_ipr;
  LOOP
    os.wait(sg);
    rbuf[0] := 0c; rbuf[1] := 0c; rbuf[2] := 0c; rbuf[3] := 0c;   (* type 0 = echo reply *)
    c := csum(rbuf,0,rlen-1);
    rbuf[2] := CHAR(c DIV 256); rbuf[3] := CHAR(c MOD 256);
    WITH req DO
      prot:=ICMP; dst:=rsrc;
      buf.buf:=SYSTEM.ADR(rbuf); buf.pos:=0; buf.len:=rlen; buf.next:=NIL;
      len:=rlen; dntf:=FALSE; ttl:=64; tout:=3000;
      done:=sent; obj:=NIL
    END;
    r := ip.transmit(req);
    IF r = err.ok THEN r := os.wait_del(100,dsg); INC(nans) END;
    IF NOT quiet THEN
      tty.print('pingd: echo from %d.%d.%d.%d, %d bytes (%d answered)\n',
                byte(rsrc,3),byte(rsrc,2),byte(rsrc,1),byte(rsrc,0),rlen,nans)
    END;
    full := FALSE
  END
END pingd.
