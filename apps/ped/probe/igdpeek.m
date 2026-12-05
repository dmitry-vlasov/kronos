MODULE igdpeek; (* 2026-11-25: what is in the IGD480 right now -- SHIFT, PALSTAT, the 16 PALET
                   words and, per plane (4 x 512x512 bits at 1F8000h), the non-zero words and
                   the first/last line that has any. Run beside a graphics program. *)

IMPORT  SYSTEM;
IMPORT  tty: Terminal;

CONST IGD = 1F0000h; PLANES = 1F8000h; WPL = 16; LINES = 512; PW = WPL*LINES;

VAR p: POINTER TO INTEGER; i,pl,l,w,n,first,last,v: INTEGER;

PROCEDURE rd(a: INTEGER): INTEGER;
BEGIN p := SYSTEM.ADDRESS(a); RETURN p^ END rd;

BEGIN
  tty.print('SHIFT %$8h  PALSTAT %$8h  pause %$8h\n', rd(IGD), rd(IGD+21h), rd(IGD+20h));
  tty.print('PALET');
  FOR i := 0 TO 15 DO tty.print(' %$3h', rd(IGD+10h+i) MOD 1000h) END;
  tty.print('\n');
  FOR pl := 0 TO 3 DO
    n := 0; first := -1; last := -1;
    FOR l := 0 TO LINES-1 DO
      v := 0;
      FOR w := 0 TO WPL-1 DO IF rd(PLANES+pl*PW+l*WPL+w) # 0 THEN INC(v) END END;
      IF v > 0 THEN INC(n,v); IF first < 0 THEN first := l END; last := l END
    END;
    tty.print('plane %d: %d non-zero words, lines %d..%d\n', pl, n, first, last)
  END
END igdpeek.
