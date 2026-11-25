MODULE divtest; (* 2026-11-25: integer "/" and DIV by constants and variables on the card *)
IMPORT tty: Terminal;
VAR a,b,two,four: INTEGER;
BEGIN
  a := 450; b := -7; two := 2; four := 4;
  tty.print('450/2=%d 450/two=%d 450 DIV 2=%d 450/4=%d 450/four=%d\n', a/2, a/two, a DIV 2, a/4, a/four);
  tty.print('-7/2=%d -7/two=%d -7 DIV 2=%d -7 DIV two=%d\n', b/2, b/two, b DIV 2, b DIV two);
  tty.print('(480-30)/2*48=%d\n', ((480-(15+15)) / 2) * 48)
END divtest.
