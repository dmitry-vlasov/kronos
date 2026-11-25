MODULE remtest;
IMPORT tty: Terminal;
VAR a: INTEGER;
BEGIN
  a := -7;
  tty.print('%d %d %d\n', a REM 4, a MOD 4, a / 8)
END remtest.
