MODULE dns; (* a minimal DNS resolver over UDP  --  2026-09-14 *)

(* Sends one A-record query and prints the IPv4 address(es) in the answer.
   Same UDP shape as ntp: udp is instantiated in this task, ip/netdrv/netKernel
   are the kernel's.  Needs `net` (NETslip + slnet) first.

     dns google.com                 -- ask 8.8.8.8
     dns google.com 1.1.1.1         -- ask another resolver
     dns --help

   The query has one question (QNAME labels, QTYPE=1 A, QCLASS=1 IN) with the
   recursion-desired bit set, so a public resolver does the work.  The answer
   is parsed for TYPE=1 RDLENGTH=4 records; DNS name compression (a leading
   byte >= C0h is a 2-byte pointer) is handled when skipping names.          *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  udp: udp;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST DNSPORT = 53;
      QMAX = 300;
      RMAX = 512;

VAR req  : ARRAY [0..QMAX-1] OF CHAR;
    rep  : ARRAY [0..RMAX-1] OF CHAR;
    r    : udp.request;
    sg   : os.signal_rec;
    dsg  : os.signal_rec;
    got  : BOOLEAN;
    rlen : INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

(* parse "1.2.3.4[:port]" -> address; used only for the optional server arg *)
PROCEDURE parseaddr(VAL w: ARRAY OF CHAR; VAR addr,port: INTEGER): BOOLEAN;
  VAR i,oct,val,nd: INTEGER; bb: ARRAY [0..3] OF INTEGER;
BEGIN
  port:=-1; i:=0;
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
  tty.print('dns <hostname> [<server-ip>]   -- resolve a name to an IPv4 address\n');
  tty.print('  <server-ip>  the resolver, dotted (default 8.8.8.8)\n');
  tty.print('Run `net` first.  Example: dns google.com\n')
END usage;

PROCEDURE sent(o: SYSTEM.WORD);   (* not `done`: inside WITH that name is the request field *)
BEGIN os.send(dsg) END sent;

PROCEDURE input(d: ip.DATA; o: SYSTEM.WORD; src,sport,len: INTEGER);
  VAR b: drv.BUFFER; n: INTEGER;
BEGIN
  b:=d^.cque;
  IF b=NIL THEN RETURN END;
  n:=len; IF n>RMAX THEN n:=RMAX END;
  nos.move(SYSTEM.ADR(rep),0,b^.buf,b^.pos,n);
  rlen:=n; got:=TRUE;
  os.send(sg)
END input;

(* build the query for `host`; returns its length, or -1 on a malformed name *)
PROCEDURE buildquery(VAL host: ARRAY OF CHAR): INTEGER;
  VAR pos,i,ls,count: INTEGER;
BEGIN
  req[0]:=CHAR(4Bh); req[1]:=CHAR(52h);      (* transaction id "KR" *)
  req[2]:=CHAR(01h); req[3]:=0c;             (* flags: recursion desired *)
  req[4]:=0c; req[5]:=CHAR(1);               (* QDCOUNT = 1 *)
  req[6]:=0c; req[7]:=0c;                     (* ANCOUNT *)
  req[8]:=0c; req[9]:=0c;                     (* NSCOUNT *)
  req[10]:=0c; req[11]:=0c;                   (* ARCOUNT *)
  pos:=12; i:=0;
  LOOP
    IF host[i]=0c THEN EXIT END;
    ls:=pos; INC(pos); count:=0;              (* reserve the label-length byte *)
    WHILE (host[i]#0c) & (host[i]#'.') DO
      IF (count>=63) OR (pos>=QMAX-6) THEN RETURN -1 END;
      req[pos]:=host[i]; INC(pos); INC(i); INC(count)
    END;
    IF count=0 THEN RETURN -1 END;            (* empty label = malformed *)
    req[ls]:=CHAR(count);
    IF host[i]='.' THEN INC(i) END
  END;
  req[pos]:=0c; INC(pos);                     (* root label *)
  req[pos]:=0c; req[pos+1]:=CHAR(1);          (* QTYPE  = A  *)
  req[pos+2]:=0c; req[pos+3]:=CHAR(1);        (* QCLASS = IN *)
  RETURN pos+4
END buildquery;

(* offset just past the (possibly compressed) name at `off` *)
PROCEDURE skipname(off: INTEGER): INTEGER;
  VAR len: INTEGER;
BEGIN
  LOOP
    IF off>=rlen THEN RETURN rlen END;
    len:=ORD(rep[off]);
    IF len=0 THEN RETURN off+1 END;
    IF len>=0C0h THEN RETURN off+2 END;       (* compression pointer *)
    off:=off+1+len
  END
END skipname;

VAR qlen,res,i,server,pport,myport: INTEGER;
    ancount,off,typ,rdlen,rdata,k,found: INTEGER;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  myport:=20000 + os.timer MOD 10000;      (* a fresh source port each run *)
  IF HIGH(arg.words)<0 THEN
    tty.print('dns: give a hostname (dns --help)\n'); HALT(1)
  END;
  server:=adr(8,8,8,8);
  IF HIGH(arg.words)>=1 THEN
    IF NOT parseaddr(arg.words[1],server,pport) THEN
      tty.print('dns: server "%s" is not a dotted IP address\n',arg.words[1]); HALT(1)
    END
  END;
  qlen:=buildquery(arg.words[0]);
  IF qlen<0 THEN tty.print('dns: "%s" is not a valid hostname\n',arg.words[0]); HALT(1) END;

  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  res:=udp.install(myport,input,NIL);
  IF res#err.ok THEN tty.print('dns: udp.install: %d\n',res); HALT(res) END;
  WITH r DO
    dst:=server; dprt:=DNSPORT; sprt:=myport;
    buf.buf:=SYSTEM.ADR(req); buf.pos:=0; buf.len:=qlen; buf.next:=NIL;
    len:=qlen; tout:=3000; done:=sent; obj:=NIL
  END;
  tty.print('dns: %s ? asking %d.%d.%d.%d\n',arg.words[0],
            ipbyte(server,3),ipbyte(server,2),ipbyte(server,1),ipbyte(server,0));
  (* Retry: the ESP's NAPT drops a UDP mapping after 2 s and DNS has no
     transport of its own, so a single lost query or reply = no answer.
     Resending every ~1.2 s refreshes the mapping and gives the reply
     another chance -- this is what makes it reliable on the marginal link. *)
  got:=FALSE; i:=0;
  WHILE (NOT got) & (i<8) DO
    INC(i);
    res:=udp.transmit(r);
    IF res#err.ok THEN tty.print('dns: udp.transmit: %d\n',res); res:=udp.remove(myport); HALT(res) END;
    res:=os.wait_del(50,dsg);
    res:=os.wait_del(60,sg)                    (* ~1.2 s per try *)
  END;
  IF NOT got THEN
    tty.print('dns: no reply after %d tries\n',i)
  ELSIF rlen<12 THEN
    tty.print('dns: short reply, %d bytes\n',rlen)
  ELSE
    ancount:=ORD(rep[6])*256+ORD(rep[7]);
    off:=skipname(12)+4;                       (* past QNAME + QTYPE + QCLASS *)
    found:=0;
    FOR k:=1 TO ancount DO
      IF off+10>rlen THEN
      ELSE
        off:=skipname(off);
        typ  :=ORD(rep[off])*256+ORD(rep[off+1]);
        rdlen:=ORD(rep[off+8])*256+ORD(rep[off+9]);
        rdata:=off+10;
        IF (typ=1) & (rdlen=4) & (rdata+4<=rlen) THEN
          tty.print('dns: %s has address %d.%d.%d.%d\n',arg.words[0],
                    ORD(rep[rdata]),ORD(rep[rdata+1]),ORD(rep[rdata+2]),ORD(rep[rdata+3]));
          INC(found)
        END;
        off:=rdata+rdlen
      END
    END;
    IF found=0 THEN tty.print('dns: no A record in the answer (%d records)\n',ancount) END
  END;
  res:=udp.remove(myport)
END dns.
