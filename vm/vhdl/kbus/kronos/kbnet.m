MODULE kbnet; (* bind the IP layer to the bus link kb0  --  2026-10-25 *)

(* kbusd registers the bus as the netdrv link "kb0" (IP on channel 1, bus node
   N = 10.0.0.(N+1)). The kernel's ip learns of it from here, once per boot,
   after `kbusd &`:

   * a machine whose ip has no address yet -- a card -- takes 10.0.0.(N+1);
     kb0 serves the hosts of net 10, and every other network goes to host 1
     (the OneChipBook, node 0) through kb0;
   * a machine that already has an address -- the host, after `net`/`slnet`
     made it 192.168.240.2 -- keeps it, and kb0 becomes its gateway to net 10.

   ip.m is classful and keeps ONE address per machine, so the host is reached
   from a card as 192.168.240.2 and a card from the host as 10.0.0.(N+1).

   ip cannot unbind a link: after `kill` of kbusd the binding points at a dead
   kb0 (kbusd's stop makes it answer err.undef), and a new kbusd + kbnet gets
   "already bound". IP over the bus then needs a reboot. The same goes for an
   ICMP owner that dies without ip.remove: ip calls freed code from kbusd's
   input process and kills it (pingd now removes itself, 2026-10-25).      *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  ip : ip;
IMPORT  tty: Terminal;

CONST ID = 0E0h;

PROCEDURE inp(reg: INTEGER): INTEGER; CODE 90h END inp;

PROCEDURE adr(a,b,c,d: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( (BITSET(a)<<24) + (BITSET(b)<<16) + (BITSET(c)<<8) + BITSET(d) )
END adr;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

VAR me,my,n,h,r: INTEGER;
    rng: ARRAY [0..0] OF ip.range;

BEGIN
  IF inp(ID) MOD 10000h = 0 THEN tty.print('kbnet: no bus node\n'); HALT(1) END;
  me := inp(ID) MOD 16;
  my := adr(10,0,0,me+1);
  IF NOT ip.unpackadr(my,n,h) THEN tty.print('kbnet: bad address\n'); HALT(1) END;
  r := ip.sethost(my);
  IF r = err.ok THEN
    rng[0].from := 1; rng[0].to := 254;
    r := ip.definedriver("kb0",rng,FALSE);
    IF r # err.ok THEN tty.print('kbnet: definedriver kb0: %d (is kbusd up?)\n',r); HALT(r) END;
    IF me # 0 THEN
      rng[0].from := 0; rng[0].to := 7FFFFFFFh;
      r := ip.definepath(n,1,rng);
      IF r # err.ok THEN tty.print('kbnet: definepath: %d\n',r); HALT(r) END;
      tty.print('kbnet: host 10.0.0.%d on kb0; every other net via 10.0.0.1 (node 0)\n',me+1)
    ELSE
      tty.print('kbnet: host 10.0.0.1 on kb0\n')
    END
  ELSIF r = err.duplicate THEN
    rng[0].from := n; rng[0].to := n;
    r := ip.definedriver("kb0",rng,TRUE);
    IF r = err.duplicate THEN tty.print('kbnet: kb0 is already bound (once per boot)\n'); HALT(r)
    ELSIF r # err.ok THEN tty.print('kbnet: definedriver kb0: %d (is kbusd up?)\n',r); HALT(r)
    END;
    tty.print('kbnet: this host stays %d.%d.%d.%d; kb0 is its gateway to net 10\n',
              ipbyte(ip.hostadr,3),ipbyte(ip.hostadr,2),ipbyte(ip.hostadr,1),ipbyte(ip.hostadr,0))
  ELSE
    tty.print('kbnet: sethost: %d\n',r); HALT(r)
  END
END kbnet.
