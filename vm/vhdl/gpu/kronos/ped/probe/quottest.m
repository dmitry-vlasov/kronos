MODULE quottest; (* 2026-11-25: QUOT E3h sub-operations 0..3 on the card (VM: 0 SHRQ a>>b, 1 QUOT a/b, 2 ANDQ a AND (2^b-1), 3 REM a REM b) *)
IMPORT tty: Terminal;
PROCEDURE q0(a,b: INTEGER): INTEGER; CODE 0E3h 00h END q0;
PROCEDURE q1(a,b: INTEGER): INTEGER; CODE 0E3h 01h END q1;
PROCEDURE q2(a,b: INTEGER): INTEGER; CODE 0E3h 02h END q2;
PROCEDURE q3(a,b: INTEGER): INTEGER; CODE 0E3h 03h END q3;
PROCEDURE t(a,b: INTEGER);
BEGIN tty.print('a=%d b=%d: q0 %d  q1 %d  q2 %d  q3 %d\n', a, b, q0(a,b), q1(a,b), q2(a,b), q3(a,b)) END t;
BEGIN
  t(450,1); t(450,2); t(450,3); t(-7,1); t(-7,2); t(100,7)
END quottest.
