MODULE vsync; (* $N+ *)
(* The host's vblank interrupt from the video card -- GPU.md 9, VIRQ (I/O 043h),
   CPU interrupt line 4 = vector 14h (2026-11-24, step 2d).

     vsync [n=300]      count the interrupts over n card frames (VSTATUS's frame
                        counter is the reference), then report

   The handler is an interrupt coroutine on vector 14h, installed the way kbusd
   installs its own on 13h: it acknowledges VIRQ, counts, notes whether the card
   is still inside its vertical sync pulse (VSTATUS bit 1 -- the pulse lasts
   ~125 us, so that is a latency bound), and transfers back. The vector and the
   register are restored on the way out, also when the program is interrupted. *)
IMPORT  SYSTEM;
IMPORT  cod: defCodes;
IMPORT  os : osKernel;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;

TYPE  ADDRESS = SYSTEM.ADDRESS;

CONST VSTATUS = 042h; VIRQ = 043h;
      VECTOR = 14h * 2;                          (* interrupt line 4 -> Ipt 14h *)
      IE = 1; ACK = 2; CLR = 4;                  (* VIRQ write bits *)

VAR   driver, ipted: ADDRESS;                    (* the interrupt coroutine *)
      wsp  : ARRAY [0..255] OF INTEGER;
      oldv0, oldv1: SYSTEM.WORD;                 (* the vector we replaced *)
      nirq, insync, late: INTEGER;               (* counted by the handler *)
      installed: BOOLEAN;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;
PROCEDURE di(): BITSET;  CODE cod.getm cod.copt 3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;
PROCEDURE transfer(VAR f,t: ADDRESS); CODE cod.tra END transfer;

PROCEDURE interrupt;
BEGIN
  LOOP
    out(VIRQ, IE + ACK);                         (* acknowledge, stay enabled *)
    INC(nirq);
    IF 1 IN BITSET(inp(VSTATUS)) THEN INC(insync) ELSE INC(late) END;
    transfer(driver, ipted)
  END
END interrupt;

PROCEDURE remove;
  VAR m: BITSET; a: ADDRESS;
BEGIN
  IF NOT installed THEN RETURN END;
  installed := FALSE;
  m := di();
    out(VIRQ, 0);
    a := VECTOR; a^ := oldv0; a := a + 1; a^ := oldv1;
  ei(m)
END remove;

PROCEDURE install;
  VAR m: BITSET; a: ADDRESS;
BEGIN
  m := di();
    os.new_process(interrupt, SYSTEM.ADR(wsp), SIZE(wsp), driver);
    a := VECTOR; oldv0 := a^; a^ := driver;
    a := a + 1;  oldv1 := a^; a^ := SYSTEM.ADR(ipted);
    installed := TRUE;
    out(VIRQ, IE + ACK + CLR);
  ei(m)
END install;

PROCEDURE frames(): INTEGER;
BEGIN RETURN INTEGER((BITSET(inp(VSTATUS))>>8) * {0..7}) END frames;

VAR n, f0, f, passed, guard, v: INTEGER;

BEGIN
  IF arg.flag('-','-') OR arg.flag('-','h') THEN
    std.print('vsync [n=300]   -- count the video card''s vblank interrupts (VIRQ, vector 14h) over n frames\n'); HALT
  END;
  IF NOT arg.number("n", n) THEN n := 300 END;
  v := inp(VSTATUS);
  IF NOT (16 IN BITSET(v)) THEN std.print('vsync: no video block at 040h (VSTATUS %$8h)\n', v); HALT(1) END;
  IF NOT (0 IN BITSET(v)) THEN std.print('vsync: no card present (VSTATUS %$8h)\n', v); HALT(1) END;
  nirq := 0; insync := 0; late := 0; installed := FALSE;
  env.final(remove);
  install;
  f0 := frames(); passed := 0; guard := 0;
  WHILE (passed < n) & (guard < 50000000) DO
    f := frames();
    IF f # f0 THEN passed := passed + ((f - f0) MOD 256); f0 := f END;
    INC(guard)
  END;
  v := inp(VIRQ);
  remove;
  std.print('vsync: %d frames, %d interrupts (%d inside the sync pulse, %d after it); VIRQ counted %d, pending %d\n',
            passed, nirq, insync, late, INTEGER((BITSET(v)>>16) * {0..15}), INTEGER((BITSET(v)>>1) * {0}));
  IF guard >= 50000000 THEN std.print('vsync: the frame counter stopped (card gone?)\n') END
END vsync.
