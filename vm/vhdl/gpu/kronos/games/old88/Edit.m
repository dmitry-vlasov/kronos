IMPLEMENTATION MODULE Edit; (* 2026-11-25 *)
IMPORT tty: Terminal;
IMPORT key: Keyboard;
PROCEDURE ReadString(prompt: ARRAY OF CHAR; VAR s: ARRAY OF CHAR);
  VAR n: INTEGER; ch: CHAR;
BEGIN
  tty.print('%s', prompt); n:=0;
  LOOP
    key.read(ch);
    IF (ch=15c) OR (ch=12c) THEN EXIT END;
    IF (ch=10c) OR (ch=177c) THEN
      IF n>0 THEN DEC(n); tty.print('%c %c', 10c, 10c) END
    ELSIF (ch>=' ') & (n<HIGH(s)) THEN
      s[n]:=ch; INC(n); tty.print('%c', ch)
    END
  END;
  IF n<=HIGH(s) THEN s[n]:=0c END;
  tty.print('\n')
END ReadString;
END Edit.
