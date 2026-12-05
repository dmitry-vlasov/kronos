MODULE ntp; (* the first request from a Kronos to a server: SNTP over UDP  --  2026-09-12 *)

(* Sends a 48-byte NTP request (LI 0, version 3, client mode) and prints the
   server's transmit timestamp as a date.  The udp module is instantiated in
   this task (it registers with the kernel's ip on init and unregisters on
   exit); ip, netdrv and netKernel are the kernel's.  Needs `NETslip ... &`
   and `slnet` first.

     ntp                          -- time.google.com (216.239.35.0)
     ntp 132.163.97.1             -- another NTP server (dotted)
     ntp -s                       -- also set the OS clock (emulator; on the
                                     board XD re-plants it from the RTC)
     ntp -r tz=2                  -- board: write the DS3231 through the FPGA's
                                     I/O 30h..36h (as rtcset does) with the
                                     NTP time shifted by tz hours; the OS
                                     clock follows on the next disk access   *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  os : osKernel;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  ip : ip;
IMPORT  udp: udp;
IMPORT  tim: Time;
IMPORT  arg: tskArgs;
IMPORT  tty: Terminal;

CONST PORT    = 12345;         (* our port; the reply comes back to it *)
      NTPPORT = 123;
      NLEN    = 48;

VAR req  : ARRAY [0..NLEN-1] OF CHAR;
    rep  : ARRAY [0..NLEN-1] OF CHAR;
    r    : udp.request;
    sg   : os.signal_rec;
    dsg  : os.signal_rec;
    got  : BOOLEAN;
    rlen : INTEGER;
    rsrc : INTEGER;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE byte(x,i: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} )
END byte;

PROCEDURE out(reg,val: INTEGER); CODE 91h END out;   (* io1, as rtcset/sleeptime *)

PROCEDURE bcd(n: INTEGER): INTEGER;
BEGIN RETURN (n DIV 10) * 16 + n MOD 10 END bcd;

(* ---- standard dotted address + --help, added 2026-09-14 -------------------
   parseaddr("1.2.3.4" or "1.2.3.4:port") gives the 32-bit address and, when
   present, the port (else port=-1). It replaces the old a= b= c= d= p= form. *)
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

PROCEDURE helpwanted(): BOOLEAN;   (* --help (any --x), or a bare `help` word *)
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO
    IF arg.words[i]="help" THEN RETURN TRUE END
  END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  tty.print('ntp [<ip>] [tz=HOURS] [-s] [-r]   -- SNTP, print the time\n');
  tty.print('  <ip>  NTP server, dotted (default 216.239.35.0, time.google.com)\n');
  tty.print('  tz=   hours east of UTC to add (default 0)\n');
  tty.print('  -s    also set the OS clock (emulator)\n');
  tty.print('  -r    also set the board RTC (survives across a disk access)\n');
  tty.print('Run `net` first.\n')
END usage;

PROCEDURE sent(o: SYSTEM.WORD);   (* not `done`: inside WITH that name is the request's field *)
BEGIN os.send(dsg) END sent;

PROCEDURE input(d: ip.DATA; o: SYSTEM.WORD; src,sport,len: INTEGER);
  VAR b: drv.BUFFER; n: INTEGER;
BEGIN
  b:=d^.cque;
  IF b=NIL THEN RETURN END;
  n:=len; IF n>NLEN THEN n:=NLEN END;
  nos.move(SYSTEM.ADR(rep),0,b^.buf,b^.pos,n);
  rlen:=n; rsrc:=src; got:=TRUE;
  os.send(sg)
END input;

(* NTP seconds since 1900 -> civil date (UTC).  The 32-bit NTP value has bit
   31 set for 1968..2036, so it is handled as a BITSET: clearing bit 31 and
   subtracting the rest of the 1900..1970 offset (2208988800 = 2^31 +
   61505152) gives Unix seconds, which fit an INTEGER until 2038. *)
PROCEDURE civil(unix: INTEGER; VAR y,m,d,hh,mm,ss: INTEGER);
  VAR days,z,era,doe,yoe,doy,mp,t: INTEGER;
BEGIN
  days:=unix DIV 86400; t:=unix MOD 86400;
  hh:=t DIV 3600; mm:=(t MOD 3600) DIV 60; ss:=t MOD 60;
  z:=days+719468;
  era:=z DIV 146097; doe:=z MOD 146097;
  yoe:=(doe - doe DIV 1460 + doe DIV 36524 - doe DIV 146096) DIV 365;
  y:=yoe+era*400;
  doy:=doe-(365*yoe + yoe DIV 4 - yoe DIV 100);
  mp:=(5*doy+2) DIV 153;
  d:=doy-(153*mp+2) DIV 5 + 1;
  IF mp<10 THEN m:=mp+3 ELSE m:=mp-9 END;
  IF m<=2 THEN INC(y) END
END civil;

VAR i,res,unix,y,mo,dd,hh,mm,ss,tz,server,pport: INTEGER;
    s: BITSET;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  IF NOT arg.number("tz",tz) THEN tz:=0 END;
  server:=adr(216,239,35,0);
  IF HIGH(arg.words)>=0 THEN
    IF NOT parseaddr(arg.words[0],server,pport) THEN
      tty.print('ntp: "%s" is not a dotted IP address (try --help)\n',arg.words[0]); HALT(1)
    END
  END;
  os.ini_signal(sg ,{},0);
  os.ini_signal(dsg,{},0);
  res:=udp.install(PORT,input,NIL);
  IF res#err.ok THEN tty.print('ntp: udp.install: %d\n',res); HALT(res) END;
  FOR i:=0 TO NLEN-1 DO req[i]:=0c END;
  req[0]:=CHAR(1Bh);                         (* LI 0, VN 3, mode 3 (client) *)
  WITH r DO
    dst:=server; dprt:=NTPPORT; sprt:=PORT;
    buf.buf:=SYSTEM.ADR(req); buf.pos:=0; buf.len:=NLEN; buf.next:=NIL;
    len:=NLEN; tout:=3000; done:=sent; obj:=NIL
  END;
  got:=FALSE;
  tty.print('ntp: asking %d.%d.%d.%d:%d from port %d\n',
            ipbyte(server,3),ipbyte(server,2),ipbyte(server,1),ipbyte(server,0),NTPPORT,PORT);
  res:=udp.transmit(r);
  IF res#err.ok THEN tty.print('ntp: udp.transmit: %d\n',res); res:=udp.remove(PORT); HALT(res) END;
  res:=os.wait_del(50,dsg);
  res:=os.wait_del(250,sg);                  (* ~5 s *)
  IF NOT got THEN
    tty.print('ntp: no reply\n')
  ELSIF rlen<NLEN THEN
    tty.print('ntp: short reply, %d bytes\n',rlen)
  ELSE
    s:=(BITSET(ORD(rep[40]))<<24)+(BITSET(ORD(rep[41]))<<16)+(BITSET(ORD(rep[42]))<<8)+BITSET(ORD(rep[43]));
    unix:=INTEGER(s-{31})-61505152+tz*3600;
    civil(unix,y,mo,dd,hh,mm,ss);
    tty.print('ntp: %d-%02d-%02d %02d:%02d:%02d (UTC%d)  stratum %d, from %d.%d.%d.%d\n',
              y,mo,dd,hh,mm,ss,tz,ORD(rep[1]),byte(rsrc,3),byte(rsrc,2),byte(rsrc,1),byte(rsrc,0));
    IF arg.flag('-','s') THEN
      tim.set_time(tim.pack(y,mo,dd,hh,mm,ss));
      tty.print('ntp: OS clock set\n')
    END;
    IF arg.flag('-','r') THEN                (* the board's RTC registers *)
      out(30h,bcd(y-2000)); out(31h,bcd(mo)); out(32h,bcd(dd));
      out(33h,bcd(hh));     out(34h,bcd(mm)); out(35h,bcd(ss));
      out(36h,1);
      tty.print('ntp: RTC set; the OS clock re-reads it on the next disk access\n')
    END
  END;
  res:=udp.remove(PORT)
END ntp.
