MODULE slregs; (* peek at the ESP link UART's registers  --  2026-09-14 *)

(* When the SLIP link is dead this says which side died. The second DL11 is
   at I/O 0F0h..0F3h (RCSR, RBUF, XCSR, XBUF):
     RCSR bit7 = a byte is waiting, bit6 = receive interrupt enabled.
   0C0h with a dead link = bytes ARE arriving but NETslip's interrupt is not
   consuming them (Kronos-side fault); 040h = nothing arrives (the module or
   the wire); bit6 clear = someone disarmed the receiver.

     slregs          -- print RCSR and XCSR, twice, half a second apart
     slregs -r       -- ...then read RBUF up to 20 times and dump what comes
                        (this CONSUMES bytes NETslip would otherwise see)   *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;

CONST RCSR = 0F0h;  RBUF = 0F1h;  XCSR = 0F2h;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  std.print('slregs [-r]   -- peek the ESP UART registers (RCSR/XCSR)\n');
  std.print('  40h = armed, nothing pending; C0h = a byte waits unread\n');
  std.print('  -r   also drain RBUF (STEALS bytes from NETslip)\n')
END usage;

VAR i,n,b: INTEGER;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  std.print('RCSR=%$2h XCSR=%$2h', inp(RCSR) MOD 256, inp(XCSR) MOD 256);
  FOR i:=0 TO 300000 DO END;
  std.print('   after a pause: RCSR=%$2h XCSR=%$2h\n', inp(RCSR) MOD 256, inp(XCSR) MOD 256);
  IF arg.flag('-','r') THEN
    n:=0; i:=0;
    WHILE (i<2000000) & (n<20) DO
      IF inp(RCSR) MOD 256 >= 80h THEN
        b:=inp(RBUF) MOD 256; std.print(' %$2h', b); INC(n)
      END;
      INC(i)
    END;
    std.print('\n%d bytes read from RBUF\n', n)
  END
END slregs.
