MODULE wget; (* fetch one URL over HTTP/1.0: resolve, GET with a Host header  --  2026-09-14 *)

(* wget [http://]<host>[:port][/path] [-H]

   Resolves <host> with a DNS A query (unless it is already a dotted IP),
   opens TCP to it, sends

       GET <path> HTTP/1.0
       Host: <host>
       Connection: close

   and prints the reply.  The Host header is why this exists and `tget` is not
   enough: public servers behind a CDN or virtual hosting need it, and `tget`
   sends only one line.  -H prints just the body (drops the status line and
   headers).  No TLS, so http only (no https / port 443).

     wget checkip.amazonaws.com          -- prints your public IP (tiny)
     wget google.com                     -- a 301 redirect (small)
     wget example.com/index.html
     wget 192.168.1.96:8090 -H           -- an IP, body only

   DNS uses 8.8.8.8; udp and tcp are both instantiated in this task, ip and the
   kernel modules are resident.  Run `net` first.                              *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  udp: udp;
IMPORT  tcp: tcp;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

TYPE WORD = SYSTEM.WORD;

CONST BUFSZ = 1024;
      RTOUT = 500;    (* receive-stall timeout (~5 s at ~92 ticks/s): a stalled
                         read RESETS the session (tcp's usertimeout) instead of
                         being abandoned with rrecv still queued -- see the
                         fetch loop.  This is why every request had tout:=0 and
                         the retry then re-used a queued record = corruption. *)
      GMAX  = 12;     (* inner-loop ceiling: consecutive waits with no progress
                         before we give up (RTOUT fires well before this). *)
      CONNTOUT = 300; (* connect deadline (~3 s): a SYN_SENT session that gets
                         no SYN-ACK is torn down by tcp's OWN timer (_timeout),
                         so we never race a late SYN-ACK by closesing it here.
                         tcp deletes this timer the moment the connection is
                         established (tcp.m established: delutimer s^.tran). *)

VAR host   : ARRAY [0..255] OF CHAR;   (* the name (or dotted ip) as given *)
    path   : ARRAY [0..255] OF CHAR;
    line   : ARRAY [0..511] OF CHAR;   (* the request *)
    lpos   : INTEGER;
    port,addr: INTEGER;
    bodyonly, inhdr: BOOLEAN;
    hdrmatch: INTEGER;                  (* progress through CR LF CR LF *)

    (* DNS *)
    req  : ARRAY [0..299] OF CHAR;
    rep  : ARRAY [0..511] OF CHAR;
    ur   : udp.request;
    usg,udsg: os.signal_rec;
    ugot : BOOLEAN;
    urlen: INTEGER;

    (* TCP *)
    sig  : os.signal_rec;
    rcall,rsend,rrecv,rclose: tcp.request;
    buf  : ARRAY [0..BUFSZ-1] OF CHAR;
    closed, pending, dead, connected: BOOLEAN;  (* dead = tcp already freed the session *)
    total: INTEGER;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

PROCEDURE parseaddr(VAL w: ARRAY OF CHAR; VAR a,p: INTEGER): BOOLEAN;
  VAR i,oct,val,nd: INTEGER; bb: ARRAY [0..3] OF INTEGER;
BEGIN
  p:=-1; i:=0;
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
  a:=INTEGER((BITSET(bb[0])<<24)+(BITSET(bb[1])<<16)+(BITSET(bb[2])<<8)+BITSET(bb[3]));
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
  tty.print('wget [http://]<host>[:port][/path] [-H]   -- HTTP/1.0 GET\n');
  tty.print('  <host>  a name (resolved via DNS 8.8.8.8) or a dotted IP\n');
  tty.print('  :port   default 80    /path  default /\n');
  tty.print('  -H      print only the body (drop the status line and headers)\n');
  tty.print('Run `net` first.  Example: wget checkip.amazonaws.com\n')
END usage;

(* append a null-terminated string to the request buffer *)
PROCEDURE puts(VAL s: ARRAY OF CHAR);
  VAR i: INTEGER;
BEGIN
  i:=0;
  WHILE (i<=HIGH(s)) & (s[i]#0c) DO
    IF lpos<HIGH(line)-1 THEN line[lpos]:=s[i]; INC(lpos) END;
    INC(i)
  END
END puts;

PROCEDURE crlf;
BEGIN line[lpos]:=15c; line[lpos+1]:=12c; INC(lpos,2) END crlf;

(* ---------------------------------------------------------------- DNS ----- *)
PROCEDURE usent(o: WORD); BEGIN os.send(udsg) END usent;

PROCEDURE uinput(d: ip.DATA; o: WORD; src,sport,len: INTEGER);
  VAR b: drv.BUFFER; n: INTEGER;
BEGIN
  b:=d^.cque; IF b=NIL THEN RETURN END;
  n:=len; IF n>512 THEN n:=512 END;
  nos.move(SYSTEM.ADR(rep),0,b^.buf,b^.pos,n);
  urlen:=n; ugot:=TRUE; os.send(usg)
END uinput;

PROCEDURE buildquery(VAL h: ARRAY OF CHAR): INTEGER;
  VAR pos,i,ls,count: INTEGER;
BEGIN
  req[0]:=CHAR(4Bh); req[1]:=CHAR(52h);
  req[2]:=CHAR(01h); req[3]:=0c;
  req[4]:=0c; req[5]:=CHAR(1);
  req[6]:=0c; req[7]:=0c; req[8]:=0c; req[9]:=0c; req[10]:=0c; req[11]:=0c;
  pos:=12; i:=0;
  LOOP
    IF h[i]=0c THEN EXIT END;
    ls:=pos; INC(pos); count:=0;
    WHILE (h[i]#0c) & (h[i]#'.') DO
      IF (count>=63) OR (pos>=290) THEN RETURN -1 END;
      req[pos]:=h[i]; INC(pos); INC(i); INC(count)
    END;
    IF count=0 THEN RETURN -1 END;
    req[ls]:=CHAR(count);
    IF h[i]='.' THEN INC(i) END
  END;
  req[pos]:=0c; INC(pos);
  req[pos]:=0c; req[pos+1]:=CHAR(1);
  req[pos+2]:=0c; req[pos+3]:=CHAR(1);
  RETURN pos+4
END buildquery;

PROCEDURE skipname(off: INTEGER): INTEGER;
  VAR len: INTEGER;
BEGIN
  LOOP
    IF off>=urlen THEN RETURN urlen END;
    len:=ORD(rep[off]);
    IF len=0 THEN RETURN off+1 END;
    IF len>=0C0h THEN RETURN off+2 END;
    off:=off+1+len
  END
END skipname;

PROCEDURE resolve(VAL h: ARRAY OF CHAR; VAR a: INTEGER): BOOLEAN;
  VAR qlen,res,anc,off,typ,rdlen,rdata,k,dport: INTEGER; ok: BOOLEAN;
BEGIN
  dport:=20000 + os.timer MOD 10000;       (* fresh DNS source port *)
  qlen:=buildquery(h);
  IF qlen<0 THEN tty.print('wget: "%s" is not a valid hostname\n',h); RETURN FALSE END;
  os.ini_signal(usg ,{},0);
  os.ini_signal(udsg,{},0);
  res:=udp.install(dport,uinput,NIL);
  IF res#err.ok THEN tty.print('wget: udp.install: %d\n',res); RETURN FALSE END;
  WITH ur DO
    dst:=INTEGER((BITSET(8)<<24)+(BITSET(8)<<16)+(BITSET(8)<<8)+BITSET(8));
    dprt:=53; sprt:=dport;
    buf.buf:=SYSTEM.ADR(req); buf.pos:=0; buf.len:=qlen; buf.next:=NIL;
    len:=qlen; tout:=3000; done:=usent; obj:=NIL
  END;
  ugot:=FALSE; k:=0;
  WHILE (NOT ugot) & (k<8) DO                  (* retry: 2 s NAPT timeout, lossy link *)
    INC(k);
    res:=udp.transmit(ur);
    IF res#err.ok THEN tty.print('wget: dns transmit: %d\n',res); res:=udp.remove(dport); RETURN FALSE END;
    res:=os.wait_del(50,udsg);
    res:=os.wait_del(60,usg)
  END;
  res:=udp.remove(dport);
  IF NOT ugot THEN tty.print('wget: no DNS reply for "%s"\n',h); RETURN FALSE END;
  IF urlen<12 THEN tty.print('wget: short DNS reply\n'); RETURN FALSE END;
  anc:=ORD(rep[6])*256+ORD(rep[7]);
  off:=skipname(12)+4;
  ok:=FALSE;
  FOR k:=1 TO anc DO
    IF (off+10<=urlen) & NOT ok THEN
      off:=skipname(off);
      typ  :=ORD(rep[off])*256+ORD(rep[off+1]);
      rdlen:=ORD(rep[off+8])*256+ORD(rep[off+9]);
      rdata:=off+10;
      IF (typ=1) & (rdlen=4) & (rdata+4<=urlen) THEN
        a:=INTEGER((BITSET(ORD(rep[rdata]))<<24)+(BITSET(ORD(rep[rdata+1]))<<16)
                  +(BITSET(ORD(rep[rdata+2]))<<8)+BITSET(ORD(rep[rdata+3])));
        ok:=TRUE
      END;
      off:=rdata+rdlen
    END
  END;
  IF NOT ok THEN tty.print('wget: no A record for "%s"\n',h) END;
  RETURN ok
END resolve;

(* ---------------------------------------------------------------- TCP ----- *)
PROCEDURE ondone(w: WORD); BEGIN os.send(sig) END ondone;

(* the connect request's own done: marks the connection up so we can tell a
   real SYN-ACK from a terminal event without a fixed guess-the-timeout wait *)
PROCEDURE conndone(w: WORD); BEGIN connected:=TRUE; os.send(sig) END conndone;

PROCEDURE onevent(sid: SYSTEM.ADDRESS; obj: WORD; ev: INTEGER);
BEGIN
  (* _reset/_removed/_timeout: tcp has torn the session down and FREED it, so
     rcall.sid is now dangling -- we must NOT call closesession on it (that
     dereferences and double-frees, corrupting the net-kernel heap). *)
  IF    ev=tcp._close   THEN closed:=TRUE
  ELSIF ev=tcp._reset   THEN tty.print('\n[connection reset]\n'); closed:=TRUE; dead:=TRUE
  ELSIF ev=tcp._removed THEN closed:=TRUE; dead:=TRUE
  ELSIF ev=tcp._timeout THEN tty.print('\n[timeout]\n'); closed:=TRUE; dead:=TRUE
  END;
  IF closed THEN os.send(sig) END
END onevent;

PROCEDURE waitsig(ticks: INTEGER): BOOLEAN;
BEGIN RETURN os.wait_del(ticks,sig)=0 END waitsig;

(* print received bytes; with -H, suppress everything up to and including the
   blank line (CR LF CR LF) that separates headers from the body, and drop CRs *)
PROCEDURE show(VAR s: ARRAY OF CHAR; n: INTEGER);
  VAR i,ch: INTEGER;
BEGIN
  FOR i:=0 TO n-1 DO
    ch:=ORD(s[i]);
    IF inhdr THEN
      IF    (hdrmatch=0) & (ch=13) THEN hdrmatch:=1
      ELSIF (hdrmatch=1) & (ch=10) THEN hdrmatch:=2
      ELSIF (hdrmatch=2) & (ch=13) THEN hdrmatch:=3
      ELSIF (hdrmatch=3) & (ch=10) THEN hdrmatch:=4; inhdr:=FALSE
      ELSE  hdrmatch:=0
      END
    ELSE
      IF ch#13 THEN tty.Write(s[i]) END
    END
  END
END show;

PROCEDURE post;
BEGIN
  rrecv.op:=tcp._receive; rrecv.sid:=rcall.sid; rrecv.len:=BUFSZ; rrecv.tout:=RTOUT; rrecv.mode:={};
  rrecv.done:=ondone; rrecv.obj:=0;
  rrecv.ibuf:=SYSTEM.ADR(buf); rrecv.ipos:=0; rrecv.ilen:=-1;
  tcp.doio(rrecv);
  IF rrecv.res#err.ok THEN tty.print('wget: receive: %d\n',rrecv.res); closed:=TRUE ELSE pending:=TRUE END
END post;

PROCEDURE took;
BEGIN
  (* clamp: ilen must be within the buffer -- a stale/garbled record must not
     drive show() past buf and trap out of range *)
  IF (rrecv.ilen>0) & (rrecv.ilen<=BUFSZ) THEN show(buf,rrecv.ilen); INC(total,rrecv.ilen) END;
  pending:=FALSE
END took;

VAR pport,i,attempt,guard: INTEGER;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  IF HIGH(arg.words)<0 THEN tty.print('wget: give a URL (wget --help)\n'); HALT(1) END;
  bodyonly:=arg.flag('-','H');

  (* ---- split [http://]host[:port][/path] ---- *)
  i:=0;
  IF (HIGH(arg.words[0])>=6)
   & (arg.words[0][0]='h') & (arg.words[0][1]='t') & (arg.words[0][2]='t')
   & (arg.words[0][3]='p') & (arg.words[0][4]=':') & (arg.words[0][5]='/')
   & (arg.words[0][6]='/') THEN i:=7 END;
  lpos:=0;                                       (* reuse lpos as host index *)
  WHILE (arg.words[0][i]#0c) & (arg.words[0][i]#':') & (arg.words[0][i]#'/') & (lpos<HIGH(host)-1) DO
    host[lpos]:=arg.words[0][i]; INC(lpos); INC(i)
  END;
  host[lpos]:=0c;
  IF lpos=0 THEN tty.print('wget: empty host\n'); HALT(1) END;
  port:=80;
  IF arg.words[0][i]=':' THEN
    INC(i); port:=0;
    WHILE (ORD(arg.words[0][i])>=30h) & (ORD(arg.words[0][i])<=39h) DO
      port:=port*10+(ORD(arg.words[0][i])-30h); INC(i)
    END
  END;
  lpos:=0;                                       (* reuse lpos as path index *)
  IF arg.words[0][i]='/' THEN
    WHILE (arg.words[0][i]#0c) & (lpos<HIGH(path)-1) DO path[lpos]:=arg.words[0][i]; INC(lpos); INC(i) END
  ELSE path[0]:='/'; lpos:=1
  END;
  path[lpos]:=0c;

  (* ---- resolve ---- *)
  IF parseaddr(host,addr,pport) THEN
    (* already a dotted IP *)
  ELSE
    tty.print('wget: resolving %s ...\n',host);
    IF NOT resolve(host,addr) THEN HALT(1) END
  END;
  tty.print('wget: %s -> %d.%d.%d.%d:%d%s\n',host,
            ipbyte(addr,3),ipbyte(addr,2),ipbyte(addr,1),ipbyte(addr,0),port,path);

  (* ---- build the request ---- *)
  lpos:=0;
  puts("GET "); puts(path); puts(" HTTP/1.0"); crlf;
  puts("Host: "); puts(host); crlf;
  puts("Connection: close"); crlf;
  crlf;

  (* ---- fetch, retrying the WHOLE exchange up to 4 times ----
     The ESP link drops packets in multi-second bursts (see the DNS finding),
     so a single connect/request/response often loses a piece -- a lost SYN-ACK
     ("no answer"), or a lost response ("no data").  Each attempt uses a fresh
     local port and session; we stop as soon as any bytes come back. *)
  os.ini_signal(sig,{},0);
  total:=0; attempt:=0;
  LOOP
    INC(attempt);
    os.ini_signal(sig,{},0);        (* a clean signal per attempt: the previous
                                       session's teardown left extra os.sends *)
    closed:=FALSE; pending:=FALSE; dead:=FALSE; connected:=FALSE; inhdr:=bodyonly; hdrmatch:=0;
    rcall.op:=tcp._callses; rcall.lnid:=20000 + (os.timer+attempt*7) MOD 10000;
    rcall.rnid:=port; rcall.radr:=addr; rcall.ibsz:=4096; rcall.ipbsz:=16;
    rcall.event:=onevent; rcall.eobj:=0; rcall.tout:=CONNTOUT; rcall.done:=conndone; rcall.obj:=0;
    rcall.len:=0; rcall.mode:={};
    tcp.doio(rcall);
    IF rcall.res=err.ok THEN
      (* Wait for a DEFINITE outcome -- connected (conndone) or a terminal event
         (closed) -- not a fixed lull.  rcall.tout guarantees one of them, so a
         SYN_SENT that never answers is torn down by tcp's locked timer, never
         by us racing a late SYN-ACK with closeses. *)
      guard:=0;
      WHILE (NOT connected) & (NOT closed) & (guard<GMAX) DO
        IF NOT waitsig(200) THEN INC(guard) END
      END;
      IF connected & (NOT closed) THEN                  (* connected *)
        rsend.op:=tcp._send; rsend.sid:=rcall.sid; rsend.len:=lpos;
        rsend.mode:=tcp._pushm; rsend.tout:=0; rsend.done:=ondone; rsend.obj:=0;
        rsend.obuf.buf:=SYSTEM.ADR(line); rsend.obuf.pos:=0; rsend.obuf.len:=lpos; rsend.obuf.next:=NIL;
        tcp.doio(rsend);
        IF waitsig(200) THEN IF pending THEN took END END;
        (* Read until the peer closes (FIN -> _close) or THIS session's own
           receive timeout resets it (_timeout -> dead).  Do NOT fake a close
           on a waitsig lull: that leaves rrecv QUEUED inside tcp, and the next
           retry would re-tie the same static record into a second session's
           queue = arena corruption (the "KB memory" boot-string garbage).
           rrecv.tout bounds a stalled read; `guard` is only a last resort. *)
        guard:=0;
        WHILE (NOT closed) & (guard<GMAX) DO
          IF NOT pending THEN post END;
          IF waitsig(200) THEN
            IF pending THEN took END; guard:=0
          ELSE INC(guard) END
        END
      END
    END;
    (* close this attempt's session -- but ONLY if tcp has not already freed it
       (a reset/removed/timeout event did that; closing it again double-frees). *)
    IF NOT dead THEN
      rclose.op:=tcp._closeses; rclose.sid:=rcall.sid; rclose.done:=ondone; rclose.obj:=0;
      rclose.tout:=0; rclose.len:=0; rclose.mode:={};
      tcp.doio(rclose);
      IF rclose.res=err.ok THEN IF waitsig(80) THEN END END
    END;
    IF (total>0) OR (attempt>=4) THEN EXIT END;
    (* Retry ONLY when the session is fully gone (dead = a terminal event
       drained every queued request).  A failed attempt normally ends dead
       (rrecv.tout -> _timeout, or closeses removed a SYN_SENT).  If it somehow
       did not, stop rather than reuse records tcp still owns. *)
    IF NOT dead THEN
      tty.print('wget: session did not tear down; stopping\n'); EXIT
    END;
    tty.print('wget: no data, retry %d ...\n',attempt)
  END;
  IF total=0 THEN
    tty.print('wget: no response after %d tries -- the ESP/hotspot dropped it\n',attempt)
  END;
  tty.print('\nwget: %d bytes\n',total)
END wget.
