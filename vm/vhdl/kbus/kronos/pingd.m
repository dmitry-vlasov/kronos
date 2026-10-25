MODULE pingd; (* answer ICMP echo requests  --  2026-10-25 *)

(* The kernel's ip has no ICMP of its own, so a Kronos does not answer pings.
   `pingd &` installs the ICMP protocol and turns every echo request (type 8)
   into an echo reply (type 0) to its source. One ICMP owner per machine: stop
   pingd before running ipping on the same machine.  pingd -q: no log line.
   ICMP is handed back to ip when pingd ends (env.final), or ip would call
   freed code. `pingd -f` first clears an owner left behind by a pingd that
   died without that (before 2026-10-25 night).                             *)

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
      NQ   = 4;      (* requests queued: a request that arrives while the last
                        reply is still being printed must not be dropped *)

TYPE BYTES = POINTER TO ARRAY [0..0FFFFh] OF CHAR;

VAR q    : ARRAY [0..NQ-1] OF RECORD
             buf: ARRAY [0..MAXL-1] OF CHAR;
             len, src: INTEGER
           END;
    qin, qout, qn, nans, ndrop: INTEGER;  (* qn: written with interrupts in mind -- *)
                                          (* input runs in ip's process, so a signal *)
                                          (* count keeps the two sides honest      *)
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

PROCEDURE bye;                          (* when the task ends *)
  VAR r: INTEGER;
BEGIN r := ip.remove(ICMP) END bye;

(* ip's input process: copy an echo request and wake the main loop; replying
   from in here would re-enter ip *)
PROCEDURE input(d: ip.DATA);
  VAR b: drv.BUFFER; p: BYTES; i: INTEGER;
BEGIN
  b := d^.cque;
  IF b = NIL THEN RETURN END;
  p := BYTES(b^.buf);
  IF (b^.len < 8) OR (b^.len > MAXL) OR (ORD(p^[b^.pos]) # 8) THEN RETURN END;
  IF qn = NQ THEN INC(ndrop); RETURN END;
  WITH q[qin] DO
    FOR i := 0 TO b^.len - 1 DO buf[i] := p^[b^.pos + i] END;
    len := b^.len; src := d^.src
  END;
  qin := (qin + 1) MOD NQ; INC(qn);
  os.send(sg)                           (* one send per queued request *)
END input;

VAR r,c,rsrc,rlen: INTEGER;   (* not src/len: inside WITH q[..] those are the fields *)

BEGIN
  quiet := arg.flag('-','q');
  qin := 0; qout := 0; qn := 0; nans := 0; ndrop := 0;
  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  IF arg.flag('-','f') THEN r := ip.remove(ICMP) END;
  r := ip.install(ICMP,input);
  IF r # err.ok THEN tty.print('pingd: ip.install: %d (ICMP taken? pingd -f takes it over)\n',r); HALT(r) END;
  env.final(bye);
  tty.print('pingd: answering ICMP echo\n');
  env.become_ipr;
  LOOP
    os.wait(sg);
    rsrc := q[qout].src; rlen := q[qout].len;
    WITH q[qout] DO
      buf[0] := 0c; buf[1] := 0c; buf[2] := 0c; buf[3] := 0c;   (* type 0 = echo reply *)
      c := csum(buf,0,len-1);
      buf[2] := CHAR(c DIV 256); buf[3] := CHAR(c MOD 256);
      req.prot:=ICMP; req.dst:=rsrc;
      req.buf.buf:=SYSTEM.ADR(buf); req.buf.pos:=0; req.buf.len:=rlen; req.buf.next:=NIL;
      req.len:=rlen; req.dntf:=FALSE; req.ttl:=64; req.tout:=3000;
      req.done:=sent; req.obj:=NIL
    END;
    r := ip.transmit(req);
    IF r = err.ok THEN r := os.wait_del(100,dsg); INC(nans) END;
    qout := (qout + 1) MOD NQ; DEC(qn);   (* the slot is free before we print *)
    IF NOT quiet THEN
      tty.print('pingd: echo from %d.%d.%d.%d, %d bytes (%d answered, %d dropped)\n',
                byte(rsrc,3),byte(rsrc,2),byte(rsrc,1),byte(rsrc,0),rlen,nans,ndrop)
    END
  END
END pingd.
