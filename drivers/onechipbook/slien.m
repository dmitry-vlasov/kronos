MODULE slien; (* arm / disarm the ESP link UART's receive interrupt  --  2026-09-14 *)

(* RCSR bit 6 of the second DL11 (I/O 0F0h). NETslip sets it when it starts;
   nothing else touches it. Two uses:

     slien 0     -- DISARM. Every byte then waits in the UART's FIFO for a
                    polled reader: `slping` sees whole frames, and an orphaned
                    NETslip interrupt coroutine (several NETslip starts in one
                    boot, before the 2026-09-14 register-first fix) can no
                    longer eat them. NETslip itself is deaf until `slien 1`.
     slien 1     -- ARM again.

   Diagnostic only: with the interrupt off the IP layer receives nothing.   *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;
IMPORT str: Strings;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST RCSR = 0F0h;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  std.print('slien 0|1   -- disarm/arm the ESP UART receive interrupt\n');
  std.print('  0  disarm: NETslip stops receiving; polled tools (slping) can read\n');
  std.print('  1  arm again (NETslip does this at start)\n')
END usage;

VAR v,pos: INTEGER; ok: BOOLEAN;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  IF HIGH(arg.words)#0 THEN
    std.print('usage: slien 0|1      (RCSR now %$2h)\n', inp(RCSR) MOD 256); HALT
  END;
  pos:=0; str.iscan(v,arg.words[0],pos,ok);
  IF NOT ok OR (v<0) OR (v>1) THEN std.print('slien: 0 or 1\n'); HALT(1) END;
  out(RCSR, v*40h);
  std.print('slien: RCSR=%$2h (%s)\n', inp(RCSR) MOD 256, arg.words[0])
END slien.
