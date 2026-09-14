MODULE tget; (* the first TCP client: connect, say a line, print the answer  --  2026-09-14 *)

(* tget [a=192 b=168 c=240 d=1] [p=7777] [t=ticks] [words of a line to send]

   Opens a TCP session to a.b.c.d:p through the kernel's ip and the tcp
   module (instantiated in THIS task, as udp is for ntp), sends the words
   joined by spaces plus CR LF if any are given, prints everything the server
   sends until it closes or `t` ticks (50 Hz; default 500 = 10 s) pass with
   nothing new, then closes.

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
    a,b,c,d: INTEGER;
    port,t : INTEGER;
    line   : ARRAY [0..255] OF CHAR;
    n,i,k  : INTEGER;
    rcall,rsend,rrecv,rclose: tcp.request;
    buf    : ARRAY [0..BUFSZ-1] OF CHAR;
    closed : BOOLEAN;
    total  : INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE ondone(w: WORD);
BEGIN os.send(sig) END ondone;

PROCEDURE onevent(sid: SYSTEM.ADDRESS; obj: WORD; ev: INTEGER);
BEGIN
  IF    ev=tcp._close   THEN tty.print('[server closed]\n'); closed:=TRUE
  ELSIF ev=tcp._reset   THEN tty.print('[connection reset]\n'); closed:=TRUE
  ELSIF ev=tcp._removed THEN tty.print('[session removed]\n'); closed:=TRUE
  ELSIF ev=tcp._timeout THEN tty.print('[timeout]\n'); closed:=TRUE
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

PROCEDURE closeit;
BEGIN
  rclose.op:=tcp._closeses; rclose.sid:=rcall.sid; rclose.done:=ondone;
  rclose.obj:=0; rclose.tout:=0; rclose.len:=0; rclose.mode:={};
  tcp.doio(rclose);
  IF rclose.res=err.ok THEN IF waitsig(150) THEN END END
END closeit;

BEGIN
  IF NOT arg.number("a",a) THEN a:=192 END;
  IF NOT arg.number("b",b) THEN b:=168 END;
  IF NOT arg.number("c",c) THEN c:=240 END;
  IF NOT arg.number("d",d) THEN d:=1   END;
  IF NOT arg.number("p",port) THEN port:=7777 END;
  IF NOT arg.number("t",t) THEN t:=500 END;

  (* the line to send = the positional words, space-separated *)
  n:=0;
  FOR k:=0 TO HIGH(arg.words) DO
    IF (k>0) & (n<HIGH(line)-2) THEN line[n]:=' '; INC(n) END;
    i:=0;
    WHILE (arg.words[k][i]#0c) & (n<HIGH(line)-4) DO line[n]:=arg.words[k][i]; INC(n); INC(i) END
  END;
  IF (n>0) & (line[n-1]='|') THEN                    (* "...|" = blank line follows *)
    line[n-1]:=15c; line[n]:=12c; line[n+1]:=15c; line[n+2]:=12c; INC(n,3)
  ELSIF n>0 THEN
    line[n]:=15c; line[n+1]:=12c; INC(n,2)
  END;

  os.ini_signal(sig,{},0);
  closed:=FALSE; total:=0;

  (* ---- connect *)
  rcall.op   :=tcp._callses;
  rcall.lnid :=20000 + os.timer MOD 10000;     (* a fresh local port each run *)
  rcall.rnid :=port;
  rcall.radr :=adr(a,b,c,d);
  rcall.ibsz :=4096;                           (* receive window *)
  rcall.ipbsz:=16;                             (* pushes remembered *)
  rcall.event:=onevent; rcall.eobj:=0;
  rcall.tout :=0;                              (* no per-request timer: it would kill the session *)
  rcall.done :=ondone; rcall.obj:=0;
  rcall.len  :=0; rcall.mode:={};
  tty.print('tget: %d.%d.%d.%d:%d from port %d\n',a,b,c,d,port,rcall.lnid);
  tcp.doio(rcall);
  IF rcall.res#err.ok THEN tty.print('tget: call: %d\n',rcall.res); HALT(rcall.res) END;
  IF NOT waitsig(t) THEN
    tty.print('tget: no answer to SYN in %d ticks\n',t); closeit; HALT(1)
  END;
  IF closed THEN HALT(1) END;
  IF rcall.res#err.ok THEN tty.print('tget: connect failed: %d\n',rcall.res); HALT(rcall.res) END;
  tty.print('tget: connected\n');

  (* ---- say the line *)
  IF n>0 THEN
    rsend.op:=tcp._send; rsend.sid:=rcall.sid; rsend.len:=n; rsend.mode:=tcp._pushm; rsend.tout:=0;
    rsend.done:=ondone; rsend.obj:=0;
    rsend.obuf.buf:=SYSTEM.ADR(line); rsend.obuf.pos:=0; rsend.obuf.len:=n; rsend.obuf.next:=NIL;
    tcp.doio(rsend);
    IF rsend.res#err.ok THEN tty.print('tget: send: %d\n',rsend.res) END;
    IF NOT waitsig(t) THEN tty.print('tget: send not acknowledged in %d ticks\n',t) END
  END;

  (* ---- print what comes until the server closes or `t` ticks of silence *)
  WHILE NOT closed DO
    rrecv.op:=tcp._receive; rrecv.sid:=rcall.sid; rrecv.len:=BUFSZ; rrecv.tout:=0; rrecv.mode:={};
    rrecv.done:=ondone; rrecv.obj:=0;
    rrecv.ibuf:=SYSTEM.ADR(buf); rrecv.ipos:=0; rrecv.ilen:=0;
    tcp.doio(rrecv);
    IF rrecv.res#err.ok THEN tty.print('tget: receive: %d\n',rrecv.res); closed:=TRUE
    ELSIF NOT waitsig(t) THEN
      tty.print('\n[%d ticks of silence]\n',t); closed:=TRUE
    ELSE
      IF rrecv.ilen>0 THEN show(buf,rrecv.ilen); INC(total,rrecv.ilen) END
    END
  END;

  closeit;
  tty.print('tget: %d bytes received, closed\n',total)
END tget.
