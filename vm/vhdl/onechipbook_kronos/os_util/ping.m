MODULE ping; (* ICMP echo with DNS names, round-trip time and a summary  --  2026-09-19 *)

(* A real ping: resolves a name (DNS, like wget), sends ICMP echo requests
   through the IP layer (like ipping), times each round trip, and prints a
   min/avg/max/loss summary.

     ping google.com
     ping 8.8.8.8 n=5
     ping                      -- 4 echoes to the ESP (192.168.240.1)
     ping --help

   ICMP goes down ip.transmit and comes back up ip.install's handler
   (protocol 1) -- it does NOT use tcp, so it is simple and robust.  The name
   is resolved once (DNS over udp to 8.8.8.8) before the echoes start.  RTT is
   measured in os.timer ticks and printed in ms (os.tick ms per tick, ~20 ms,
   so a fast LAN reply may read 0 ms).  Run `net` first (NETslip + slnet).    *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  udp: udp;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST ICMP = 1;
      PLEN = 16;              (* 8 ICMP header + 8 data *)
      ID   = 4B52h;           (* "KR" *)

TYPE WORD  = SYSTEM.WORD;
     BYTES = POINTER TO ARRAY [0..0FFFFh] OF CHAR;

VAR pkt  : ARRAY [0..PLEN-1] OF CHAR;
    req  : ip.request;
    sg   : os.signal_rec;      (* a reply arrived  *)
    dsg  : os.signal_rec;      (* the request left *)
    got  : BOOLEAN;
    rsrc, rlen, rtype, rseq: INTEGER;
    stick, rtick: INTEGER;     (* os.timer at send / at reply, for RTT *)

    (* DNS *)
    dq   : ARRAY [0..299] OF CHAR;   (* query  *)
    dr   : ARRAY [0..511] OF CHAR;   (* reply  *)
    ur   : udp.request;
    usg,udsg: os.signal_rec;
    ugot : BOOLEAN;
    urlen: INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;   (* byte i (3 = most significant) *)
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

(* parse "1.2.3.4" (a bare dotted IP; no port needed for a ping) *)
PROCEDURE parseaddr(VAL w: ARRAY OF CHAR; VAR addr: INTEGER): BOOLEAN;
  VAR i,oct,val,nd: INTEGER; bb: ARRAY [0..3] OF INTEGER;
BEGIN
  i:=0;
  FOR oct:=0 TO 3 DO
    val:=0; nd:=0;
    WHILE (ORD(w[i])>=30h) & (ORD(w[i])<=39h) DO
      val:=val*10+(ORD(w[i])-30h); INC(nd); INC(i);
      IF val>255 THEN RETURN FALSE END
    END;
    IF nd=0 THEN RETURN FALSE END;
    bb[oct]:=val;
    IF oct<3 THEN IF ORD(w[i])#2Eh THEN RETURN FALSE END; INC(i) END
  END;
  IF ORD(w[i])#0 THEN RETURN FALSE END;
  addr:=INTEGER((BITSET(bb[0])<<24)+(BITSET(bb[1])<<16)+(BITSET(bb[2])<<8)+BITSET(bb[3]));
  RETURN TRUE
END parseaddr;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  tty.print('ping [<host>] [n=COUNT]   -- ICMP echo, names + RTT\n');
  tty.print('  <host>  a name (DNS via 8.8.8.8) or a dotted IP\n');
  tty.print('          default 192.168.240.1 (the ESP)\n');
  tty.print('  n=      how many echoes (default 4)\n');
  tty.print('Run `net` first (NETslip + slnet).\n')
END usage;

(* ---------------------------------------------------------------- DNS ----- *)
PROCEDURE usent(o: WORD); BEGIN os.send(udsg) END usent;

PROCEDURE uinput(d: ip.DATA; o: WORD; src,sport,len: INTEGER);
  VAR b: drv.BUFFER; n: INTEGER;
BEGIN
  b:=d^.cque; IF b=NIL THEN RETURN END;
  n:=len; IF n>512 THEN n:=512 END;
  nos.move(SYSTEM.ADR(dr),0,b^.buf,b^.pos,n);
  urlen:=n; ugot:=TRUE; os.send(usg)
END uinput;

PROCEDURE buildquery(VAL h: ARRAY OF CHAR): INTEGER;
  VAR pos,i,ls,count: INTEGER;
BEGIN
  dq[0]:=CHAR(4Bh); dq[1]:=CHAR(52h);           (* transaction id "KR" *)
  dq[2]:=CHAR(01h); dq[3]:=0c;                   (* recursion desired *)
  dq[4]:=0c; dq[5]:=CHAR(1);                     (* QDCOUNT = 1 *)
  dq[6]:=0c; dq[7]:=0c; dq[8]:=0c; dq[9]:=0c; dq[10]:=0c; dq[11]:=0c;
  pos:=12; i:=0;
  LOOP
    IF h[i]=0c THEN EXIT END;
    ls:=pos; INC(pos); count:=0;
    WHILE (h[i]#0c) & (h[i]#'.') DO
      IF (count>=63) OR (pos>=290) THEN RETURN -1 END;
      dq[pos]:=h[i]; INC(pos); INC(i); INC(count)
    END;
    IF count=0 THEN RETURN -1 END;
    dq[ls]:=CHAR(count);
    IF h[i]='.' THEN INC(i) END
  END;
  dq[pos]:=0c; INC(pos);                         (* root label *)
  dq[pos]:=0c; dq[pos+1]:=CHAR(1);               (* QTYPE  = A  *)
  dq[pos+2]:=0c; dq[pos+3]:=CHAR(1);             (* QCLASS = IN *)
  RETURN pos+4
END buildquery;

PROCEDURE skipname(off: INTEGER): INTEGER;
  VAR len: INTEGER;
BEGIN
  LOOP
    IF off>=urlen THEN RETURN urlen END;
    len:=ORD(dr[off]);
    IF len=0 THEN RETURN off+1 END;
    IF len>=0C0h THEN RETURN off+2 END;          (* compression pointer *)
    off:=off+1+len
  END
END skipname;

PROCEDURE resolve(VAL h: ARRAY OF CHAR; VAR a: INTEGER): BOOLEAN;
  VAR qlen,res,anc,off,typ,rdlen,rdata,k,dport: INTEGER; ok: BOOLEAN;
BEGIN
  dport:=20000 + os.timer MOD 10000;             (* fresh DNS source port *)
  qlen:=buildquery(h);
  IF qlen<0 THEN tty.print('ping: "%s" is not a valid hostname\n',h); RETURN FALSE END;
  os.ini_signal(usg ,{},0);
  os.ini_signal(udsg,{},0);
  res:=udp.install(dport,uinput,NIL);
  IF res#err.ok THEN tty.print('ping: udp.install: %d\n',res); RETURN FALSE END;
  WITH ur DO
    dst:=INTEGER((BITSET(8)<<24)+(BITSET(8)<<16)+(BITSET(8)<<8)+BITSET(8));
    dprt:=53; sprt:=dport;
    buf.buf:=SYSTEM.ADR(dq); buf.pos:=0; buf.len:=qlen; buf.next:=NIL;
    len:=qlen; tout:=3000; done:=usent; obj:=NIL
  END;
  ugot:=FALSE; k:=0;
  WHILE (NOT ugot) & (k<8) DO                    (* retry: lossy link + 2 s NAPT timeout *)
    INC(k);
    res:=udp.transmit(ur);
    IF res#err.ok THEN tty.print('ping: dns transmit: %d\n',res); res:=udp.remove(dport); RETURN FALSE END;
    res:=os.wait_del(50,udsg);
    res:=os.wait_del(60,usg)
  END;
  res:=udp.remove(dport);
  IF NOT ugot THEN tty.print('ping: no DNS reply for "%s"\n',h); RETURN FALSE END;
  IF urlen<12 THEN tty.print('ping: short DNS reply\n'); RETURN FALSE END;
  anc:=ORD(dr[6])*256+ORD(dr[7]);
  off:=skipname(12)+4;
  ok:=FALSE;
  FOR k:=1 TO anc DO
    IF (off+10<=urlen) & NOT ok THEN
      off:=skipname(off);
      typ  :=ORD(dr[off])*256+ORD(dr[off+1]);
      rdlen:=ORD(dr[off+8])*256+ORD(dr[off+9]);
      rdata:=off+10;
      IF (typ=1) & (rdlen=4) & (rdata+4<=urlen) THEN
        a:=INTEGER((BITSET(ORD(dr[rdata]))<<24)+(BITSET(ORD(dr[rdata+1]))<<16)
                  +(BITSET(ORD(dr[rdata+2]))<<8)+BITSET(ORD(dr[rdata+3])));
        ok:=TRUE
      END;
      off:=rdata+rdlen
    END
  END;
  IF NOT ok THEN tty.print('ping: no A record for "%s"\n',h) END;
  RETURN ok
END resolve;

(* --------------------------------------------------------------- ICMP ----- *)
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
  pkt[0]:=10c; pkt[1]:=0c;                        (* type 8 = echo request, code 0 *)
  pkt[2]:=0c;  pkt[3]:=0c;
  pkt[4]:=CHAR(ID DIV 256);  pkt[5]:=CHAR(ID MOD 256);
  pkt[6]:=CHAR(seq DIV 256); pkt[7]:=CHAR(seq MOD 256);
  FOR i:=0 TO 7 DO pkt[8+i]:=CHAR(ORD("K")+i) END;
  c:=csum(pkt,0,PLEN-1);
  pkt[2]:=CHAR(c DIV 256); pkt[3]:=CHAR(c MOD 256)
END build;

PROCEDURE sent(o: SYSTEM.WORD);   (* not `done`: inside WITH that name is the field *)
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
  IF rtype=0 THEN rtick:=os.timer; got:=TRUE; os.send(sg) END   (* echo reply *)
END input;

VAR n,seq,r,ok,target,rtt: INTEGER;
    minrtt,maxrtt,sumrtt: INTEGER;
    host: ARRAY [0..255] OF CHAR;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  IF NOT arg.number("n",n) THEN n:=4 END;

  (* ---- target: a name (resolve), a dotted IP, or the default ESP ---- *)
  IF HIGH(arg.words)<0 THEN
    target:=adr(192,168,240,1); host:="192.168.240.1"
  ELSE
    r:=0;
    WHILE (arg.words[0][r]#0c) & (r<HIGH(host)-1) DO host[r]:=arg.words[0][r]; INC(r) END;
    host[r]:=0c;
    IF parseaddr(arg.words[0],target) THEN
      (* already a dotted IP *)
    ELSE
      tty.print('ping: resolving %s ...\n',host);
      IF NOT resolve(host,target) THEN HALT(1) END
    END
  END;

  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  r:=ip.install(ICMP,input);
  IF r#err.ok THEN tty.print('ping: ip.install: %d\n',r); HALT(r) END;

  tty.print('ping %s (%d.%d.%d.%d)  %d-byte ICMP\n',host,
            ipbyte(target,3),ipbyte(target,2),ipbyte(target,1),ipbyte(target,0),PLEN);

  ok:=0; sumrtt:=0; minrtt:=1000000; maxrtt:=0;
  FOR seq:=1 TO n DO
    build(seq);
    WITH req DO
      prot:=ICMP; dst:=target;
      buf.buf:=SYSTEM.ADR(pkt); buf.pos:=0; buf.len:=PLEN; buf.next:=NIL;
      len:=PLEN; dntf:=FALSE; ttl:=64; tout:=3000;
      done:=sent; obj:=NIL
    END;
    got:=FALSE; stick:=os.timer;
    r:=ip.transmit(req);
    IF r#err.ok THEN
      tty.print('  seq %d: ip.transmit: %d\n',seq,r)
    ELSE
      r:=os.wait_del(50,dsg);                     (* the driver has taken it *)
      r:=os.wait_del(150,sg);                     (* up to ~3 s for the reply *)
      IF got THEN
        rtt:=(rtick-stick)*os.tick;               (* ticks -> ms *)
        IF rtt<0 THEN rtt:=0 END;
        tty.print('  seq %d: reply from %d.%d.%d.%d  %d bytes  time=%d ms\n',seq,
                  ipbyte(rsrc,3),ipbyte(rsrc,2),ipbyte(rsrc,1),ipbyte(rsrc,0),rlen,rtt);
        INC(ok); INC(sumrtt,rtt);
        IF rtt<minrtt THEN minrtt:=rtt END;
        IF rtt>maxrtt THEN maxrtt:=rtt END
      ELSE
        tty.print('  seq %d: no reply\n',seq)
      END
    END;
    IF seq<n THEN r:=os.wait_del(40,sg) END       (* ~0.8 s gap between echoes *)
  END;
  r:=ip.remove(ICMP);

  tty.print('--- %s ---\n',host);
  tty.print('%d sent, %d received, %d%% loss\n',n,ok,(n-ok)*100 DIV n);
  IF ok>0 THEN
    tty.print('rtt min/avg/max = %d/%d/%d ms\n',minrtt,sumrtt DIV ok,maxrtt)
  END
END ping.
