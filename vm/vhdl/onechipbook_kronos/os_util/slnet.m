MODULE slnet; (* bind the IP layer to the SLIP link  --  2026-09-12 *)

(* The kernel's ip module (netKernel + netdrv + ip are in SYSTEM.BOOT since
   runbook step 2) knows nothing until told: its own address, which link
   driver serves which hosts, and where the other networks are.  This does
   the three calls for the OneChipBook's SLIP link:

     host      192.168.240.2            (the ESP, or the emulator's peer, is .1)
     sl0       serves hosts 1..254 of that class-C network
     path      every other network (0..7FFFFFFFh) goes to host 1 through sl0

   ip.m is classful: 192.168.240.x is net 0C0A8F0h with an 8-bit host part
   (unpackadr).  A driver is EITHER a same-net driver OR a gateway (the name
   may not appear twice), so the point-to-point link is registered for the
   local hosts and a definepath sends everything else to the peer, which the
   link ignores anyway -- SLIP has no destination.

   Run once per boot, after `NETslip csr=... trap=... &` has said `sl0 up`:

     slnet                     -- defaults above
     slnet 10.0.0.2            -- another host address (net and path follow)
     slnet --help                                                        *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  arg: tskArgs;
IMPORT  ip : ip;
IMPORT  tty: Terminal;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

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
  tty.print('slnet [<ip>]   -- bind the IP layer to the SLIP link (once per boot)\n');
  tty.print('  <ip>  this host address, dotted (default 192.168.240.2)\n');
  tty.print('Run after `NETslip ... &`; `net` does both plus ntp.\n')
END usage;

VAR me,n,h,pport: INTEGER;
    r      : INTEGER;
    hosts  : ARRAY [0..0] OF ip.range;
    nets   : ARRAY [0..0] OF ip.range;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  me:=adr(192,168,240,2);
  IF HIGH(arg.words)>=0 THEN
    IF NOT parseaddr(arg.words[0],me,pport) THEN
      tty.print('slnet: "%s" is not a dotted IP address (try --help)\n',arg.words[0]); HALT(1)
    END
  END;
  IF NOT ip.unpackadr(me,n,h) THEN
    tty.print('slnet: %d.%d.%d.%d is not a class A/B/C address\n',
              ipbyte(me,3),ipbyte(me,2),ipbyte(me,1),ipbyte(me,0)); HALT(1)
  END;
  r:=ip.sethost(me);
  IF r=err.duplicate THEN
    tty.print('slnet: the host address is already set (run once per boot)\n'); HALT(r)
  ELSIF r#err.ok THEN
    tty.print('slnet: sethost: %d\n',r); HALT(r)
  END;
  hosts[0].from:=1; hosts[0].to:=254;
  r:=ip.definedriver("sl0",hosts,FALSE);
  IF r#err.ok THEN tty.print('slnet: definedriver sl0: %d (is NETslip up?)\n',r); HALT(r) END;
  nets[0].from:=0; nets[0].to:=7FFFFFFFh;
  r:=ip.definepath(n,1,nets);
  IF r#err.ok THEN tty.print('slnet: definepath: %d\n',r); HALT(r) END;
  tty.print('slnet: host %d.%d.%d.%d (net %Xh host %d), sl0 = hosts 1..254, all other nets via host 1\n',
            ipbyte(me,3),ipbyte(me,2),ipbyte(me,1),ipbyte(me,0),n,h)
END slnet.
