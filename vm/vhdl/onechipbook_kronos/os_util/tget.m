MODULE tget; (* the first TCP client: connect, say a line, print the answer  --  2026-09-14 *)

(* tget [<ip>[:port]] [t=ticks] [g=ticks] [words of a line to send]
   Address defaults to 192.168.240.1:7777 (the ESP router's console).

   Opens a TCP session to a.b.c.d:p through the kernel's ip and the tcp
   module (instantiated in THIS task, as udp is for ntp), sends the words
   joined by spaces plus CR LF if any are given, prints everything the server
   sends until it closes or `t` ticks (50 Hz; default 500 = 10 s) pass with
   nothing new, then closes. Before sending it waits `g` ticks (default 50
   = 1 s) for the server's greeting and prints it -- see the note in the code
   on why the ESP needs that.

   Built to talk to the ESP-01S router's own console at 192.168.240.1:7777
   (`show`, `show stats`, `scan`, `set ssid ...`): the WiFi module gets
   configured from the Kronos with no other computer involved. It is also a
   plain HTTP client: `tget a=.. p=80 GET / HTTP/1.0 |` -- a trailing "|"
   sends the empty line an HTTP server wants after the request.

   tcp's API is asynchronous: each request has a `done` procedure and the
   session an `event` procedure; here `ondone` sends a signal the main body
   waits on with a timeout, and events are printed. A receive request is
   given NO timeout of its own: tcp's per-request timer tears the whole
   session down when it fires, so the wait is done here instead.

   No WITH statements on purpose: tcp.request has fields named b, done,
   event, len -- a WITH would silently capture those instead of the globals
   and procedures of the same name (the roadmap's "WITH-field shadowing"). *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  tcp: tcp;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

TYPE WORD = SYSTEM.WORD;

CONST BUFSZ = 1024;

VAR sig    : os.signal_rec;
    addr,port,pport,first: INTEGER;
    t      : INTEGER;
    line   : ARRAY [0..255] OF CHAR;
    n,i,k  : INTEGER;
    rcall,rsend,rrecv,rclose: tcp.request;
    buf    : ARRAY [0..BUFSZ-1] OF CHAR;
    closed : BOOLEAN;
    dead   : BOOLEAN;   (* tcp already freed the session (reset/removed/timeout) *)
    pending: BOOLEAN;
    sendok : BOOLEAN;
    gt     : INTEGER;
    total  : INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

(* ---- standard dotted address parser, added 2026-09-14 ---------------------
   parseaddr("1.2.3.4" or "1.2.3.4:port") gives the 32-bit address and, when
   present, the port (else port=-1). Replaces the old a= b= c= d= p= form.    *)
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
  IF ORD(w[i])=3Ah THEN                            (* ':' port *)
    INC(i); val:=0; nd:=0;
    WHILE (ORD(w[i])>=30h) & (ORD(w[i])<=39h) DO
      val:=val*10+(ORD(w[i])-30h); INC(nd); INC(i);
      IF val>0FFFFh THEN RETURN FALSE END
    END;
    IF nd=0 THEN RETURN FALSE END;
    port:=val
  END;
  IF ORD(w[i])#0 THEN RETURN FALSE END;
  addr:=INTEGER((BITSET(bb[0])<<24)+(BITSET(bb[1])<<16)+(BITSET(bb[2])<<8)+BITSET(bb[3]));
  RETURN TRUE
END parseaddr;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

PROCEDURE usage;
BEGIN
  tty.print('tget [<ip>[:port]] [t=TICKS] [g=TICKS] [words...]   -- TCP client\n');
  tty.print('  <ip>[:port]  server, dotted (default 192.168.240.1:7777, the ESP)\n');
  tty.print('  words...     a line to send after connecting; end with | for a\n');
  tty.print('               trailing blank line (HTTP: GET / HTTP/1.0 |)\n');
  tty.print('  t=TICKS      give up after this many ticks (50/s) of silence (def 500)\n');
  tty.print('  g=TICKS      wait this long for the greeting first (def 50)\n');
  tty.print('Examples:  tget show stats            (the ESP console)\n');
  tty.print('           tget 8.8.8.8:53            (connect only)\n');
  tty.print('           tget t=400 scan           (the ESP WiFi scan is slow)\n');
  tty.print('`net` must have run first. Note: a bare `help` argument is sent to the\n');
  tty.print('server as a command; use --help for this message.\n')
END usage;

PROCEDURE ondone(w: WORD);
BEGIN os.send(sig) END ondone;

PROCEDURE onevent(sid: SYSTEM.ADDRESS; obj: WORD; ev: INTEGER);
BEGIN
  IF    ev=tcp._close   THEN tty.print('[server closed]\n'); closed:=TRUE
  ELSIF ev=tcp._reset   THEN tty.print('[connection reset]\n'); closed:=TRUE; dead:=TRUE
  ELSIF ev=tcp._removed THEN tty.print('[session removed]\n'); closed:=TRUE; dead:=TRUE
  ELSIF ev=tcp._timeout THEN tty.print('[timeout]\n'); closed:=TRUE; dead:=TRUE
  ELSIF ev=tcp._urgent  THEN tty.print('[urgent]\n')
  ELSE                       tty.print('[event %d]\n',ev)
  END;
  IF closed THEN os.send(sig) END
END onevent;

(* wait for `ondone`/`onevent`; FALSE = nothing within `ticks` *)
PROCEDURE waitsig(ticks: INTEGER): BOOLEAN;
BEGIN
  RETURN os.wait_del(ticks,sig)=0
END waitsig;

PROCEDURE show(VAR s: ARRAY OF CHAR; n: INTEGER);
  VAR i: INTEGER;
BEGIN
  FOR i:=0 TO n-1 DO
    IF s[i]#15c THEN tty.Write(s[i]) END       (* drop CR, the console adds it *)
  END
END show;

(* post a receive request; `took` consumes a completed one *)
PROCEDURE post;
BEGIN
  rrecv.op:=tcp._receive; rrecv.sid:=rcall.sid; rrecv.len:=BUFSZ; rrecv.tout:=0; rrecv.mode:={};
  rrecv.done:=ondone; rrecv.obj:=0;
  rrecv.ibuf:=SYSTEM.ADR(buf); rrecv.ipos:=0; rrecv.ilen:=-1;
  tcp.doio(rrecv);
  IF rrecv.res#err.ok THEN tty.print('tget: receive: %d\n',rrecv.res); closed:=TRUE
  ELSE pending:=TRUE END
END post;

PROCEDURE took;
BEGIN
  IF rrecv.ilen>0 THEN show(buf,rrecv.ilen); INC(total,rrecv.ilen) END;
  pending:=FALSE
END took;

PROCEDURE closeit;
BEGIN
  (* do NOT close a session tcp already tore down (reset/removed/timeout): its
     memory is freed and closesession would double-free it, corrupting the
     net-kernel heap (which showed up as boot strings printed from memory). *)
  IF dead THEN RETURN END;
  rclose.op:=tcp._closeses; rclose.sid:=rcall.sid; rclose.done:=ondone;
  rclose.obj:=0; rclose.tout:=0; rclose.len:=0; rclose.mode:={};
  tcp.doio(rclose);
  IF rclose.res=err.ok THEN IF waitsig(150) THEN END END
END closeit;

BEGIN
  IF arg.flag('-','-') THEN usage; HALT END;    (* --help; bare `help` is sent on *)
  IF NOT arg.number("t",t) THEN t:=500 END;
  IF NOT arg.number("g",gt) THEN gt:=50 END;    (* greeting wait, ticks *)

  (* first word, if it is a dotted address, is the server; the rest is the line *)
  addr:=adr(192,168,240,1); port:=7777; first:=0;
  IF HIGH(arg.words)>=0 THEN
    IF parseaddr(arg.words[0],addr,pport) THEN
      IF pport>0 THEN port:=pport END;
      first:=1
    END
  END;
  n:=0;
  FOR k:=first TO HIGH(arg.words) DO
    IF (k>first) & (n<HIGH(line)-2) THEN line[n]:=' '; INC(n) END;
    i:=0;
    WHILE (arg.words[k][i]#0c) & (n<HIGH(line)-4) DO line[n]:=arg.words[k][i]; INC(n); INC(i) END
  END;
  IF (n>0) & (line[n-1]='|') THEN                    (* "...|" = blank line follows *)
    line[n-1]:=15c; line[n]:=12c; line[n+1]:=15c; line[n+2]:=12c; INC(n,3)
  ELSIF n>0 THEN
    line[n]:=15c; line[n+1]:=12c; INC(n,2)
  END;

  os.ini_signal(sig,{},0);
  closed:=FALSE; dead:=FALSE; total:=0;

  (* ---- connect *)
  rcall.op   :=tcp._callses;
  rcall.lnid :=20000 + os.timer MOD 10000;     (* a fresh local port each run *)
  rcall.rnid :=port;
  rcall.radr :=addr;
  rcall.ibsz :=4096;                           (* receive window *)
  rcall.ipbsz:=16;                             (* pushes remembered *)
  rcall.event:=onevent; rcall.eobj:=0;
  rcall.tout :=0;                              (* no per-request timer: it would kill the session *)
  rcall.done :=ondone; rcall.obj:=0;
  rcall.len  :=0; rcall.mode:={};
  tty.print('tget: %d.%d.%d.%d:%d from port %d\n',
            ipbyte(addr,3),ipbyte(addr,2),ipbyte(addr,1),ipbyte(addr,0),port,rcall.lnid);
  tcp.doio(rcall);
  IF rcall.res#err.ok THEN tty.print('tget: call: %d\n',rcall.res); HALT(rcall.res) END;
  IF NOT waitsig(t) THEN
    tty.print('tget: no answer to SYN in %d ticks\n',t); closeit; HALT(1)
  END;
  IF closed THEN HALT(1) END;
  IF rcall.res#err.ok THEN tty.print('tget: connect failed: %d\n',rcall.res); HALT(rcall.res) END;
  tty.print('tget: connected\n');

  (* ---- one receive request at a time. A request that has not completed
     stays queued inside tcp (its API cannot cancel one), so it is NEVER
     re-posted: `pending` says whether the record is tcp's or ours. *)
  pending:=FALSE;

  (* First take (and thereby ACK) whatever greeting the server sends. The
     ESP8266's espconn_send fails silently while its previous send is still
     unacknowledged, so a command arriving before the module's "CMD>" prompt
     has been ACKed gets its reply dropped on the module. If nothing comes in
     `g` ticks the request simply stays pending and collects the reply. *)
  post; IF waitsig(gt) THEN took END;

  (* ---- say the line *)
  IF (n>0) & NOT closed THEN
    rsend.op:=tcp._send; rsend.sid:=rcall.sid; rsend.len:=n; rsend.mode:=tcp._pushm; rsend.tout:=0;
    rsend.done:=ondone; rsend.obj:=0;
    rsend.obuf.buf:=SYSTEM.ADR(line); rsend.obuf.pos:=0; rsend.obuf.len:=n; rsend.obuf.next:=NIL;
    tcp.doio(rsend);
    IF rsend.res#err.ok THEN tty.print('tget: send: %d\n',rsend.res) END;
    sendok:=FALSE;
    WHILE NOT sendok & NOT closed & waitsig(t) DO
      (* the signal may be the pending receive completing instead *)
      IF pending & (rrecv.ilen>0) OR (rsend.res#err.ok) THEN took END;
      sendok:=TRUE                      (* a done arrived: either way carry on *)
    END
  END;

  (* ---- print what comes until the server closes or `t` ticks of silence *)
  WHILE NOT closed DO
    IF NOT pending THEN post END;
    IF waitsig(t) THEN took
    ELSE tty.print('\n[%d ticks of silence]\n',t); closed:=TRUE
    END
  END;

  closeit;
  tty.print('tget: %d bytes received, closed\n',total)
END tget.
