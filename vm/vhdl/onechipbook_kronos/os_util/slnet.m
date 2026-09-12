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
     slnet a=10 b=0 c=0 d=2    -- another address (net and path follow) *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  arg: tskArgs;
IMPORT  ip : ip;
IMPORT  tty: Terminal;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

VAR a,b,c,d: INTEGER;
    me,n,h : INTEGER;
    r      : INTEGER;
    hosts  : ARRAY [0..0] OF ip.range;
    nets   : ARRAY [0..0] OF ip.range;

BEGIN
  IF NOT arg.number("a",a) THEN a:=192 END;
  IF NOT arg.number("b",b) THEN b:=168 END;
  IF NOT arg.number("c",c) THEN c:=240 END;
  IF NOT arg.number("d",d) THEN d:=2   END;
  me:=adr(a,b,c,d);
  IF NOT ip.unpackadr(me,n,h) THEN
    tty.print('slnet: %d.%d.%d.%d is not a class A/B/C address\n',a,b,c,d); HALT(1)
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
            a,b,c,d,n,h)
END slnet.
